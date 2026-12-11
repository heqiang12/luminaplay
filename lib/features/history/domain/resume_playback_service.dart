import '../../../core/constants/app_constants.dart';
import '../../../core/models/media_models.dart';

/// 精准续播与跨源对齐定位结果
class ResumeTarget {
  const ResumeTarget({
    required this.match,
    required this.route,
    required this.episode,
    required this.startPositionMs,
    required this.usedFallbackProvider,
    required this.advancedToNextEpisode,
  });

  final ProviderMediaMatch match;
  final PlayRoute route;
  final EpisodeItem episode;
  final int startPositionMs;

  /// 是否因原源失效而自动降级到备用源并对齐集数
  final bool usedFallbackProvider;

  /// 是否因上一集已完播 (>=95%) 而自动推进到下一集开头
  final bool advancedToNextEpisode;
}

/// 精准续播引擎：
/// 1. 下次观看优先从「当前源 + 当前线路 + 当前集 + 当前进度」继续
/// 2. 当前集已完播 (>=95%) 时自动推进至下一集 00:00
/// 3. 若原源失效或用户主动切换源，按 `episodeIndex` 跨源精准对齐目标集并继承进度
class ResumePlaybackService {
  const ResumePlaybackService();

  /// 构建或更新一条标准观看历史记录（自动判定完播状态）
  WatchHistoryEntry buildHistoryEntry({
    required MediaItem media,
    required ProviderMediaMatch match,
    required PlayRoute route,
    required EpisodeItem episode,
    required int positionMs,
    required int durationMs,
    int? nowMs,
  }) {
    final safePosition = positionMs < 0 ? 0 : positionMs;
    final safeDuration = durationMs < 0 ? 0 : durationMs;
    final completed = safeDuration > 0 &&
        (safePosition / safeDuration) >= AppConstants.completedThreshold;

    return WatchHistoryEntry(
      mediaUid: media.uid,
      mediaType: media.category,
      mediaTitle: media.title,
      posterUrl: media.posterUrl.isNotEmpty ? media.posterUrl : match.posterUrl,
      year: media.year.isNotEmpty ? media.year : match.year,
      providerId: match.providerId,
      providerName: match.providerName,
      providerItemId: match.itemId,
      routeName: route.name,
      episodeIndex: episode.index,
      episodeId: episode.id,
      episodeTitle: episode.title,
      positionMs: safePosition,
      durationMs: safeDuration,
      isCompleted: completed,
      updatedAt: nowMs ?? DateTime.now().millisecondsSinceEpoch,
    );
  }

  /// 在候选可用源列表中，根据历史记录精准解析续播目标
  ResumeTarget? resolveResumeTarget({
    required List<ProviderMediaMatch> availableMatches,
    WatchHistoryEntry? history,
    String? forceProviderId,
  }) {
    final nonEmptyMatches = availableMatches
        .where((m) => m.routes.any((r) => r.episodes.isNotEmpty))
        .toList();
    if (nonEmptyMatches.isEmpty) return null;

    // 1. 优先确定目标源：显式指定源 > 历史记录原源 > 网盘置顶/首个可用源
    ProviderMediaMatch? selectedMatch;
    var usedFallback = false;

    if (forceProviderId != null && forceProviderId.isNotEmpty) {
      selectedMatch = _findMatchByProvider(nonEmptyMatches, forceProviderId, null);
    }
    if (selectedMatch == null && history != null) {
      selectedMatch = _findMatchByProvider(
        nonEmptyMatches,
        history.providerId,
        history.providerItemId,
      );
      if (selectedMatch == null) {
        usedFallback = true;
      }
    }
    selectedMatch ??= _pickHighestPriorityMatch(nonEmptyMatches);

    // 2. 确定目标线路：同源优先匹配历史线路名，否则取集数最全的第一条有效线路
    final validRoutes = selectedMatch.routes.where((r) => r.episodes.isNotEmpty).toList();
    PlayRoute selectedRoute = validRoutes.first;
    if (history != null && history.routeName.isNotEmpty) {
      for (final r in validRoutes) {
        if (r.name == history.routeName) {
          selectedRoute = r;
          break;
        }
      }
    }

    // 3. 无历史记录：从第 1 集 00:00 开播
    if (history == null) {
      return ResumeTarget(
        match: selectedMatch,
        route: selectedRoute,
        episode: selectedRoute.episodes.first,
        startPositionMs: 0,
        usedFallbackProvider: false,
        advancedToNextEpisode: false,
      );
    }

    // 4. 有历史记录：先定位历史对应集
    final targetIndex = history.isCompleted ? history.episodeIndex + 1 : history.episodeIndex;
    final episodes = selectedRoute.episodes;

    EpisodeItem? resolvedEpisode;
    // 同源且未完播时，优先按 episodeId 精确匹配
    if (!usedFallback &&
        !history.isCompleted &&
        selectedMatch.providerId == history.providerId) {
      for (final ep in episodes) {
        if (ep.id == history.episodeId) {
          resolvedEpisode = ep;
          break;
        }
      }
    }

    // 否则按 episodeIndex 跨源精准对齐
    resolvedEpisode ??= _findEpisodeByIndex(episodes, targetIndex);

    // 若已完播且目标集超出当前最大集数（已追平最新一集），停留在最后一集从头看
    final bool advanced;
    final int startPosition;
    if (history.isCompleted) {
      if (resolvedEpisode != null) {
        advanced = true;
        startPosition = 0;
      } else {
        resolvedEpisode = episodes.last;
        advanced = false;
        startPosition = 0;
      }
    } else {
      resolvedEpisode ??= episodes.last;
      advanced = false;
      startPosition = history.positionMs;
    }

    return ResumeTarget(
      match: selectedMatch,
      route: selectedRoute,
      episode: resolvedEpisode,
      startPositionMs: startPosition,
      usedFallbackProvider: usedFallback,
      advancedToNextEpisode: advanced,
    );
  }

  /// 获取某线路中的下一集（供播完自动连播使用）
  EpisodeItem? findNextEpisode(PlayRoute route, EpisodeItem current) {
    final pos = route.episodes.indexWhere(
      (e) => e.id == current.id && e.index == current.index,
    );
    if (pos >= 0 && pos + 1 < route.episodes.length) {
      return route.episodes[pos + 1];
    }
    return _findEpisodeByIndex(route.episodes, current.index + 1);
  }

  ProviderMediaMatch? _findMatchByProvider(
    List<ProviderMediaMatch> list,
    String providerId,
    String? providerItemId,
  ) {
    if (providerItemId != null && providerItemId.isNotEmpty) {
      for (final m in list) {
        if (m.providerId == providerId && m.itemId == providerItemId) {
          return m;
        }
      }
    }
    for (final m in list) {
      if (m.providerId == providerId) return m;
    }
    return null;
  }

  ProviderMediaMatch _pickHighestPriorityMatch(List<ProviderMediaMatch> list) {
    final cloud = list.where((m) => m.providerKind == ProviderKind.cloudDrive);
    if (cloud.isNotEmpty) return cloud.first;
    return list.first;
  }

  EpisodeItem? _findEpisodeByIndex(List<EpisodeItem> episodes, int targetIndex) {
    for (final ep in episodes) {
      if (ep.index == targetIndex) return ep;
    }
    if (targetIndex >= 1 && targetIndex <= episodes.length) {
      return episodes[targetIndex - 1];
    }
    return null;
  }
}
