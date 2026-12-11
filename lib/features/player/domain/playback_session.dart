import '../../../core/models/media_models.dart';
import '../../history/domain/resume_playback_service.dart';

typedef SaveHistoryCallback = Future<void> Function(WatchHistoryEntry entry);

/// 进入播放页的完整上下文参数
class PlayerLaunchArgs {
  const PlayerLaunchArgs({
    required this.media,
    required this.allMatches,
    required this.currentMatch,
    required this.currentRoute,
    required this.currentEpisode,
    this.startPositionMs = 0,
  });

  final MediaItem media;
  final List<ProviderMediaMatch> allMatches;
  final ProviderMediaMatch currentMatch;
  final PlayRoute currentRoute;
  final EpisodeItem currentEpisode;
  final int startPositionMs;
}

/// 播放会话进度与换源/连播协调器（纯 Dart 无 UI 耦合，便于 100% 单元测试）
class PlaybackSessionCoordinator {
  PlaybackSessionCoordinator({
    required this.media,
    required List<ProviderMediaMatch> allMatches,
    required this.currentMatch,
    required this.currentRoute,
    required this.currentEpisode,
    required this.onSaveHistory,
    this.resumeService = const ResumePlaybackService(),
    this.saveThrottleMs = 5000,
    int initialPositionMs = 0,
  })  : _allMatches = List<ProviderMediaMatch>.from(allMatches),
        _positionMs = initialPositionMs;

  final MediaItem media;
  final List<ProviderMediaMatch> _allMatches;
  final SaveHistoryCallback onSaveHistory;
  final ResumePlaybackService resumeService;
  final int saveThrottleMs;

  ProviderMediaMatch currentMatch;
  PlayRoute currentRoute;
  EpisodeItem currentEpisode;

  int _positionMs;
  int _durationMs = 0;
  int _lastPersistedAtMs = 0;

  List<ProviderMediaMatch> get allMatches => List<ProviderMediaMatch>.unmodifiable(_allMatches);
  int get positionMs => _positionMs;
  int get durationMs => _durationMs;

  /// 当播放内懒加载补全了某个备用源的线路分集后，更新内存中的候选源列表
  void replaceMatch(ProviderMediaMatch updated) {
    final idx = _allMatches.indexWhere(
      (m) => m.providerId == updated.providerId && m.itemId == updated.itemId,
    );
    if (idx >= 0) {
      _allMatches[idx] = updated;
    } else {
      _allMatches.add(updated);
    }
  }

  /// 立即同步内存中的最新进度与时长（用于 seek/拖动结束前同步，防止异步缓冲期间退出写入旧值）
  void syncPosition(int positionMs, {int? durationMs}) {
    _positionMs = positionMs < 0 ? 0 : positionMs;
    if (durationMs != null && durationMs > 0) {
      _durationMs = durationMs;
    }
  }

  /// 接收播放器周期性进度回调（默认每 5 秒节流落盘一次）
  Future<bool> onProgressTick({
    required int positionMs,
    required int durationMs,
    int? nowMs,
  }) async {
    _positionMs = positionMs < 0 ? 0 : positionMs;
    if (durationMs > 0) _durationMs = durationMs;

    final currentTs = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    if (currentTs - _lastPersistedAtMs < saveThrottleMs) {
      return false;
    }
    await persistNow(nowMs: currentTs);
    return true;
  }

  /// 立即强制落盘（暂停、拖动结束、切集、换源、退出页面时调用）
  Future<WatchHistoryEntry> persistNow({int? nowMs}) async {
    final ts = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    _lastPersistedAtMs = ts;
    final entry = resumeService.buildHistoryEntry(
      media: media,
      match: currentMatch,
      route: currentRoute,
      episode: currentEpisode,
      positionMs: _positionMs,
      durationMs: _durationMs,
      nowMs: ts,
    );
    await onSaveHistory(entry);
    return entry;
  }

  /// 切换至当前源的指定线路与分集（先落盘旧集进度，再重置新集为 00:00）
  Future<void> switchEpisode(PlayRoute route, EpisodeItem episode, {int? nowMs}) async {
    await persistNow(nowMs: nowMs);
    currentRoute = route;
    currentEpisode = episode;
    _positionMs = 0;
    _durationMs = 0;
    await persistNow(nowMs: nowMs);
  }

  /// 播放中一键切换其他播放源：按当前 `episode.index` 自动对齐目标源对应集并保留播放进度
  Future<ResumeTarget?> switchSource(ProviderMediaMatch targetMatch, {int? nowMs}) async {
    final savedEntry = await persistNow(nowMs: nowMs);
    final aligned = resumeService.resolveResumeTarget(
      availableMatches: <ProviderMediaMatch>[targetMatch],
      history: savedEntry.copyWith(isCompleted: false),
      forceProviderId: targetMatch.providerId,
    );
    if (aligned == null) return null;

    replaceMatch(targetMatch);
    currentMatch = aligned.match;
    currentRoute = aligned.route;
    currentEpisode = aligned.episode;
    _positionMs = aligned.startPositionMs;
    await persistNow(nowMs: nowMs);
    return aligned;
  }

  /// 当前集播放完毕后尝试自动定位下一集
  EpisodeItem? peekNextEpisode() {
    return resumeService.findNextEpisode(currentRoute, currentEpisode);
  }
}
