import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/models/media_models.dart';
import '../../../core/network/image_headers.dart';
import '../../../core/providers/storage_providers.dart';
import '../../../core/utils/formatters.dart';
import '../../catalog/providers/catalog_providers.dart';
import '../../player/domain/playback_session.dart';
import '../../plugins/domain/media_provider.dart';
import '../../plugins/providers/plugin_providers.dart';
import '../domain/match_relevance_filter.dart';

/// 详情页路由参数（支持从「片源直览」直带已命中的 `initialMatch`，实现 0 等待直出选集）
class MediaDetailRouteArgs {
  const MediaDetailRouteArgs({
    required this.media,
    this.initialMatch,
  });

  final MediaItem media;
  final ProviderMediaMatch? initialMatch;
}

/// 统一影视详情页：
/// - 并发聚合查询所有已启用播放源与网盘挂载（单源 12s 超时保护 + 智能降噪 + 相关性分级）
/// - 支持从「片源直览」直带 `initialMatch` 秒出选集，同时后台补充其他源与网盘
/// - 按播放源单行紧凑分组展示，多源不刷屏、超长标题自动截断，线路与选集首屏直达
class MediaDetailPage extends ConsumerStatefulWidget {
  const MediaDetailPage({
    super.key,
    required this.media,
    this.initialMatch,
  });

  final MediaItem media;
  final ProviderMediaMatch? initialMatch;

  @override
  ConsumerState<MediaDetailPage> createState() => _MediaDetailPageState();
}

class _MediaDetailPageState extends ConsumerState<MediaDetailPage> {
  late MediaItem _media;
  late String _searchKeyword;

  bool _loadingSources = true;
  bool _loadingRouteDetail = false;

  List<ProviderMediaMatch> _relevantMatches = const <ProviderMediaMatch>[];
  List<ProviderMediaMatch> _weakMatches = const <ProviderMediaMatch>[];
  int _droppedNoiseCount = 0;
  bool _showWeakMatches = false;

  /// 当前激活展示与选集的扁平匹配列表（根据 `_showWeakMatches` 动态同步）
  List<ProviderMediaMatch> _matches = const <ProviderMediaMatch>[];
  int _selectedMatchIndex = 0;
  int _selectedRouteIndex = 0;

  @override
  void initState() {
    super.initState();
    _media = widget.media;
    _searchKeyword = widget.media.title;
    if (widget.initialMatch != null) {
      final init = widget.initialMatch!;
      _relevantMatches = <ProviderMediaMatch>[init];
      _matches = <ProviderMediaMatch>[init];
      _selectedMatchIndex = 0;
      _loadingSources = false;
    }
    Future<void>.microtask(() {
      unawaited(_hydrateMetadata());
      if (widget.initialMatch != null && widget.initialMatch!.routes.isEmpty) {
        unawaited(_ensureMatchDetailLoaded(0));
      }
      unawaited(_aggregateSources(silentInitial: widget.initialMatch != null));
    });
  }

  Future<void> _hydrateMetadata() async {
    try {
      final enriched = await ref.read(catalogRepositoryProvider).enrichDetail(_media);
      if (mounted &&
          (enriched.overview != _media.overview ||
              enriched.totalEpisodes != _media.totalEpisodes)) {
        setState(() => _media = enriched);
      }
    } catch (_) {
      // 忽略元数据时延异常
    }
  }

  Future<void> _aggregateSources({
    String? overrideKeyword,
    bool silentInitial = false,
  }) async {
    final keyword = (overrideKeyword ?? _searchKeyword).trim();
    if (overrideKeyword != null) {
      _searchKeyword = keyword;
    }

    if (!silentInitial) {
      setState(() {
        _loadingSources = true;
        _showWeakMatches = false;
      });
    }
    final providers = ref.read(activeMediaProvidersProvider);
    final history = await ref.read(historyRepositoryProvider).getByMediaUid(_media.uid);

    if (providers.isEmpty || keyword.isEmpty) {
      if (!mounted) return;
      if (widget.initialMatch != null && silentInitial) return;
      setState(() {
        _loadingSources = false;
        _relevantMatches = const <ProviderMediaMatch>[];
        _weakMatches = const <ProviderMediaMatch>[];
        _droppedNoiseCount = 0;
        _matches = const <ProviderMediaMatch>[];
      });
      return;
    }

    // 单源 12 秒超时隔离，防止单个失效源拖慢全部聚合结果
    final futures = providers.map((p) async {
      try {
        return await p.search(keyword).timeout(const Duration(seconds: 12));
      } catch (_) {
        return const <ProviderMediaMatch>[];
      }
    });

    final batches = await Future.wait(futures);
    final rawMerged = <ProviderMediaMatch>[];
    if (widget.initialMatch != null && overrideKeyword == null) {
      rawMerged.add(widget.initialMatch!);
    }
    for (final b in batches) {
      rawMerged.addAll(b);
    }

    // 智能降噪（剔除 CSS/JS/导航栏误抓）+ 片名相关性分级排序 + 同源去重
    final filtered = MatchRelevanceFilter.filterAndSort(
      rawMatches: rawMerged,
      query: keyword,
      originalTitle: _media.originalTitle,
      history: history,
      directProviderId: _media.directProviderId,
      directProviderItemId: _media.directProviderItemId,
    );

    final activeList = List<ProviderMediaMatch>.from(filtered.relevantMatches);

    var initialIdx = 0;
    if (history != null) {
      final exactIdx = activeList.indexWhere(
        (m) => m.providerId == history.providerId && m.itemId == history.providerItemId,
      );
      final providerIdx = activeList.indexWhere((m) => m.providerId == history.providerId);
      if (exactIdx >= 0) {
        initialIdx = exactIdx;
      } else if (providerIdx >= 0) {
        initialIdx = providerIdx;
      }
    } else if (_media.directProviderId != null) {
      final dirIdx = activeList.indexWhere(
        (m) =>
            m.providerId == _media.directProviderId &&
            (_media.directProviderItemId == null || m.itemId == _media.directProviderItemId),
      );
      if (dirIdx >= 0) initialIdx = dirIdx;
    }

    if (!mounted) return;
    setState(() {
      _relevantMatches = filtered.relevantMatches;
      _weakMatches = filtered.weakMatches;
      _droppedNoiseCount = filtered.droppedNoiseCount;
      _matches = activeList;
      _selectedMatchIndex = initialIdx;
      _selectedRouteIndex = 0;
      _loadingSources = false;
    });

    if (activeList.isNotEmpty) {
      await _ensureMatchDetailLoaded(initialIdx);
    }
  }

  void _toggleWeakMatches() {
    final current = (_selectedMatchIndex >= 0 && _selectedMatchIndex < _matches.length)
        ? _matches[_selectedMatchIndex]
        : null;
    final nextShow = !_showWeakMatches;
    final nextList = nextShow
        ? <ProviderMediaMatch>[..._relevantMatches, ..._weakMatches]
        : List<ProviderMediaMatch>.from(_relevantMatches);
    var nextIdx = 0;
    if (current != null) {
      final found = nextList.indexWhere(
        (m) => m.providerId == current.providerId && m.itemId == current.itemId,
      );
      if (found >= 0) nextIdx = found;
    }
    setState(() {
      _showWeakMatches = nextShow;
      _matches = nextList;
      _selectedMatchIndex = nextIdx;
      _selectedRouteIndex = 0;
    });
  }

  Future<void> _selectMatch(ProviderMediaMatch target) async {
    final idx = _matches.indexWhere(
      (m) => m.providerId == target.providerId && m.itemId == target.itemId,
    );
    if (idx < 0) return;
    setState(() {
      _selectedMatchIndex = idx;
      _selectedRouteIndex = 0;
    });
    await _ensureMatchDetailLoaded(idx);
  }

  Future<void> _ensureMatchDetailLoaded(int index) async {
    if (index < 0 || index >= _matches.length) return;
    final target = _matches[index];
    if (target.routes.isNotEmpty) return;

    final providers = ref.read(activeMediaProvidersProvider);
    MediaProvider? provider;
    for (final p in providers) {
      if (p.id == target.providerId) {
        provider = p;
        break;
      }
    }
    if (provider == null) return;

    if (mounted) setState(() => _loadingRouteDetail = true);
    try {
      final enriched = await provider.getDetail(target).timeout(const Duration(seconds: 12));
      if (!mounted) return;
      final copy = List<ProviderMediaMatch>.from(_matches);
      if (index < copy.length &&
          copy[index].providerId == target.providerId &&
          copy[index].itemId == target.itemId) {
        copy[index] = enriched;
      }
      // 同步回源列表，切换弱匹配开关时不丢失已加载分集
      final relIdx = _relevantMatches.indexWhere(
        (m) => m.providerId == target.providerId && m.itemId == target.itemId,
      );
      if (relIdx >= 0) {
        final nextRel = List<ProviderMediaMatch>.from(_relevantMatches);
        nextRel[relIdx] = enriched;
        _relevantMatches = nextRel;
      } else {
        final weakIdx = _weakMatches.indexWhere(
          (m) => m.providerId == target.providerId && m.itemId == target.itemId,
        );
        if (weakIdx >= 0) {
          final nextWeak = List<ProviderMediaMatch>.from(_weakMatches);
          nextWeak[weakIdx] = enriched;
          _weakMatches = nextWeak;
        }
      }
      setState(() {
        _matches = copy;
        _selectedRouteIndex = 0;
        _loadingRouteDetail = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loadingRouteDetail = false);
    }
  }

  Future<void> _showCustomKeywordDialog() async {
    final newKeyword = await showDialog<String>(
      context: context,
      builder: (_) => _CustomKeywordDialog(
        initialKeyword: _searchKeyword,
        title: _media.title,
        originalTitle: _media.originalTitle,
      ),
    );
    if (newKeyword != null && newKeyword.isNotEmpty) {
      await _aggregateSources(overrideKeyword: newKeyword);
    }
  }

  Future<void> _showAllProvidersPicker(
    List<ProviderMatchGroup> groups,
    String? currentProviderId,
  ) async {
    final picked = await showDialog<ProviderMatchGroup>(
      context: context,
      builder: (_) => _ProviderPickerDialog(
        groups: groups,
        selectedProviderId: currentProviderId,
      ),
    );
    if (picked != null && picked.matches.isNotEmpty) {
      await _selectMatch(picked.matches.first);
    }
  }

  Future<void> _launchSmartResume(WatchHistoryEntry? history) async {
    if (_matches.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('当前暂无可用播放源，请前往「插件」或「片库-网盘」添加规则/挂载')),
      );
      return;
    }

    await _ensureMatchDetailLoaded(_selectedMatchIndex);
    if (!mounted) return;
    if (_matches[_selectedMatchIndex].routes.isEmpty) {
      for (var i = 0; i < _matches.length; i++) {
        if (i == _selectedMatchIndex) continue;
        await _ensureMatchDetailLoaded(i);
        if (!mounted) return;
        if (_matches[i].routes.isNotEmpty) break;
      }
    }

    final resumeService = ref.read(resumePlaybackServiceProvider);
    final target = resumeService.resolveResumeTarget(
      availableMatches: _matches,
      history: history,
    );
    if (target == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('所选播放源暂未解析到有效分集')),
      );
      return;
    }

    if (target.usedFallbackProvider) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '上次使用的源暂不可用，已自动切换至「${target.match.providerName}」并对齐至第 ${target.episode.index} 集',
          ),
        ),
      );
    }

    context.push(
      '/player',
      extra: PlayerLaunchArgs(
        media: _media,
        allMatches: _matches,
        currentMatch: target.match,
        currentRoute: target.route,
        currentEpisode: target.episode,
        startPositionMs: target.startPositionMs,
      ),
    );
  }

  void _launchSpecificEpisode(
    ProviderMediaMatch match,
    PlayRoute route,
    EpisodeItem episode,
    WatchHistoryEntry? history,
  ) {
    final sameEpisode = history != null &&
        history.providerId == match.providerId &&
        history.episodeId == episode.id &&
        !history.isCompleted;
    context.push(
      '/player',
      extra: PlayerLaunchArgs(
        media: _media,
        allMatches: _matches,
        currentMatch: match,
        currentRoute: route,
        currentEpisode: episode,
        startPositionMs: sameEpisode ? history.positionMs : 0,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final historyList = ref.watch(watchHistoryProvider).asData?.value ?? const <WatchHistoryEntry>[];
    WatchHistoryEntry? history;
    for (final h in historyList) {
      if (h.mediaUid == _media.uid) {
        history = h;
        break;
      }
    }

    final favList = ref.watch(favoritesProvider).asData?.value ?? const <FavoriteEntry>[];
    final isFav = favList.any((f) => f.mediaUid == _media.uid);

    final selectedMatch =
        _matches.isNotEmpty && _selectedMatchIndex < _matches.length
            ? _matches[_selectedMatchIndex]
            : null;
    final selectedRoute = selectedMatch != null &&
            selectedMatch.routes.isNotEmpty &&
            _selectedRouteIndex < selectedMatch.routes.length
        ? selectedMatch.routes[_selectedRouteIndex]
        : null;

    final providerGroups = MatchRelevanceFilter.groupByProvider(
      matches: _matches,
      query: _searchKeyword,
      originalTitle: _media.originalTitle,
    );

    ProviderMatchGroup? selectedGroup;
    if (selectedMatch != null) {
      for (final g in providerGroups) {
        if (g.providerId == selectedMatch.providerId) {
          selectedGroup = g;
          break;
        }
      }
    }

    final colorScheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: Text(_media.title),
        actions: <Widget>[
          IconButton(
            tooltip: isFav ? '取消追剧收藏' : '加入追剧收藏',
            icon: Icon(
              isFav ? Icons.bookmark_rounded : Icons.bookmark_border_rounded,
              color: isFav ? const Color(0xFFF59E0B) : null,
            ),
            onPressed: () => ref.read(favoritesProvider.notifier).toggle(_media),
          ),
          IconButton(
            tooltip: '重新聚合多源',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: () => _aggregateSources(),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: <Widget>[
          // 1. 顶部影视信息卡（移动端窄屏下操作按钮自动通栏独占一行，防止超长续播文案折行拥挤）
          Builder(
            builder: (context) {
              final isNarrow = MediaQuery.sizeOf(context).width < 600;
              final actionButtons = Wrap(
                spacing: 10,
                runSpacing: 8,
                children: <Widget>[
                  FilledButton.icon(
                    key: const Key('primary_resume_play_button'),
                    onPressed: _loadingSources ? null : () => _launchSmartResume(history),
                    icon: const Icon(Icons.play_arrow_rounded),
                    label: ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: isNarrow ? MediaQuery.sizeOf(context).width - 112 : 420,
                      ),
                      child: Text(
                        history != null
                            ? '继续观看 · ${history.providerName} ${history.episodeTitle.isNotEmpty ? history.episodeTitle : '第${history.episodeIndex}集'} (${formatDurationMs(history.positionMs)})'
                            : '立即播放',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => ref.read(favoritesProvider.notifier).toggle(_media),
                    icon: Icon(isFav ? Icons.bookmark_added : Icons.bookmark_add_outlined),
                    label: Text(isFav ? '已追剧' : '加入追剧'),
                  ),
                ],
              );

              return Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          ClipRRect(
                            borderRadius: BorderRadius.circular(10),
                            child: SizedBox(
                              width: isNarrow ? 92 : 112,
                              height: isNarrow ? 132 : 162,
                              child: _media.posterUrl.isNotEmpty
                                  ? CachedNetworkImage(
                                      imageUrl: _media.posterUrl,
                                      httpHeaders: ImageHeaders.forUrl(_media.posterUrl),
                                      fit: BoxFit.cover,
                                      errorWidget: (_, _, _) => _defaultPoster(),
                                    )
                                  : _defaultPoster(),
                            ),
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[
                                Text(
                                  _media.title,
                                  style: (isNarrow
                                          ? Theme.of(context).textTheme.titleLarge
                                          : Theme.of(context).textTheme.headlineSmall)
                                      ?.copyWith(fontWeight: FontWeight.w700),
                                ),
                                const SizedBox(height: 6),
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 6,
                                  children: <Widget>[
                                    Chip(
                                      visualDensity: VisualDensity.compact,
                                      label: Text(_media.category.label),
                                    ),
                                    if (_media.year.isNotEmpty)
                                      Chip(
                                        visualDensity: VisualDensity.compact,
                                        label: Text(_media.year),
                                      ),
                                    if (_media.totalEpisodes != null && _media.totalEpisodes! > 0)
                                      Chip(
                                        visualDensity: VisualDensity.compact,
                                        label: Text('共 ${_media.totalEpisodes} 集'),
                                      ),
                                    if (_media.rating > 0)
                                      Chip(
                                        visualDensity: VisualDensity.compact,
                                        avatar: const Icon(
                                          Icons.star_rounded,
                                          size: 16,
                                          color: Colors.amber,
                                        ),
                                        label: Text(_media.rating.toStringAsFixed(1)),
                                      ),
                                    ..._media.genres.take(isNarrow ? 3 : 6).map(
                                          (g) => Chip(
                                            visualDensity: VisualDensity.compact,
                                            label: Text(g),
                                          ),
                                        ),
                                  ],
                                ),
                                if (_media.overview.isNotEmpty && !isNarrow) ...<Widget>[
                                  const SizedBox(height: 10),
                                  Text(
                                    _media.overview,
                                    maxLines: 4,
                                    overflow: TextOverflow.ellipsis,
                                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                                          color: colorScheme.onSurfaceVariant,
                                        ),
                                  ),
                                ],
                                if (!isNarrow) ...<Widget>[
                                  const SizedBox(height: 14),
                                  actionButtons,
                                ],
                              ],
                            ),
                          ),
                        ],
                      ),
                      if (_media.overview.isNotEmpty && isNarrow) ...<Widget>[
                        const SizedBox(height: 10),
                        Text(
                          _media.overview,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                                color: colorScheme.onSurfaceVariant,
                              ),
                        ),
                      ],
                      if (isNarrow) ...<Widget>[
                        const SizedBox(height: 12),
                        actionButtons,
                      ],
                    ],
                  ),
                ),
              );
            },
          ),

          const SizedBox(height: 18),

          // 2. 多源聚合标题栏 + 弱匹配开关 + 全部源弹窗 + 改词重搜
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 6,
            children: <Widget>[
              Wrap(
                spacing: 8,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  Text(
                    '聚合播放源',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                  ),
                  if (!_loadingSources && providerGroups.isNotEmpty)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(
                        color: colorScheme.surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text(
                        '${providerGroups.length} 个源 · ${_matches.length} 条',
                        style: Theme.of(context).textTheme.labelSmall?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                            ),
                      ),
                    ),
                  Text(
                    '当前搜索词：$_searchKeyword',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                  ),
                ],
              ),
              Wrap(
                spacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  if (_weakMatches.isNotEmpty)
                    FilterChip(
                      key: const Key('toggle_weak_matches_chip'),
                      visualDensity: VisualDensity.compact,
                      selected: _showWeakMatches,
                      label: Text(
                        _showWeakMatches
                            ? '已含弱匹配 (+${_weakMatches.length})'
                            : '已隐藏弱匹配 (${_weakMatches.length})',
                        style: const TextStyle(fontSize: 12),
                      ),
                      onSelected: (_) => _toggleWeakMatches(),
                    ),
                  if (providerGroups.length > 5)
                    TextButton.icon(
                      key: const Key('open_all_providers_picker_button'),
                      onPressed: () =>
                          _showAllProvidersPicker(providerGroups, selectedMatch?.providerId),
                      icon: const Icon(Icons.grid_view_rounded, size: 17),
                      label: Text('全部源 (${providerGroups.length})'),
                    ),
                  TextButton.icon(
                    key: const Key('custom_keyword_research_button'),
                    onPressed: _showCustomKeywordDialog,
                    icon: const Icon(Icons.edit_note_rounded, size: 18),
                    label: const Text('改词重搜'),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 10),

          if (_loadingSources)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 28),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (_matches.isEmpty)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  children: <Widget>[
                    const Icon(Icons.extension_off_outlined, size: 40),
                    const SizedBox(height: 8),
                    Text(
                      _droppedNoiseCount > 0
                          ? '已自动过滤 $_droppedNoiseCount 条无效噪声结果，暂未匹配到相关片源'
                          : '暂未在已启用的插件或网盘中匹配到片源',
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 10,
                      children: <Widget>[
                        FilledButton.tonal(
                          onPressed: _showCustomKeywordDialog,
                          child: const Text('换关键词重搜'),
                        ),
                        FilledButton.tonal(
                          onPressed: () => context.go('/plugins'),
                          child: const Text('去配置规则插件'),
                        ),
                        OutlinedButton(
                          onPressed: () => context.go('/library'),
                          child: const Text('配置 AList / WebDAV 网盘'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            )
          else ...<Widget>[
            // 3. 第 1 层：单行横向播放源胶囊条（按播放源分组，绝不刷屏占满高度）
            SizedBox(
              height: 44,
              child: ListView.separated(
                key: const Key('provider_groups_strip'),
                scrollDirection: Axis.horizontal,
                itemCount: providerGroups.length,
                separatorBuilder: (_, _) => const SizedBox(width: 8),
                itemBuilder: (context, gi) {
                  final group = providerGroups[gi];
                  final isCloud = group.providerKind == ProviderKind.cloudDrive;
                  final isSelected = selectedMatch?.providerId == group.providerId;
                  final labelText = isCloud
                      ? '网盘 · ${group.providerName}'
                      : group.matches.length > 1
                          ? '${group.providerName} (${group.matches.length})'
                          : group.providerName;

                  return ChoiceChip(
                    avatar: Icon(
                      isCloud ? Icons.cloud_done_rounded : Icons.dns_rounded,
                      size: 16,
                      color: isCloud ? const Color(0xFF22D3EE) : null,
                    ),
                    label: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 200),
                      child: Text(
                        labelText,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    selected: isSelected,
                    onSelected: (_) => _selectMatch(group.matches.first),
                  );
                },
              ),
            ),
            const SizedBox(height: 12),

            // 4. 第 2 层：统一圆角播放源内容卡（同源多版本切换 + 线路 + 选集网格）
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    // 同一个播放源下存在多条相关匹配（如不同季/版）时，以紧凑单行截断胶囊切换
                    if (selectedGroup != null && selectedGroup.matches.length > 1) ...<Widget>[
                      Row(
                        children: <Widget>[
                          Text(
                            '匹配版本：',
                            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                                  fontWeight: FontWeight.w600,
                                  color: colorScheme.onSurfaceVariant,
                                ),
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: SizedBox(
                              height: 36,
                              child: ListView.separated(
                                scrollDirection: Axis.horizontal,
                                itemCount: selectedGroup.matches.length,
                                separatorBuilder: (_, _) => const SizedBox(width: 8),
                                itemBuilder: (context, mi) {
                                  final m = selectedGroup!.matches[mi];
                                  final active = selectedMatch != null &&
                                      selectedMatch.providerId == m.providerId &&
                                      selectedMatch.itemId == m.itemId;
                                  final sub = m.remarks.isNotEmpty
                                      ? '${m.title} · ${m.remarks}'
                                      : m.title;
                                  return Tooltip(
                                    message: sub,
                                    child: ChoiceChip(
                                      visualDensity: VisualDensity.compact,
                                      selected: active,
                                      label: ConstrainedBox(
                                        constraints: const BoxConstraints(maxWidth: 220),
                                        child: Text(
                                          sub,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(fontSize: 12.5),
                                        ),
                                      ),
                                      onSelected: (_) => _selectMatch(m),
                                    ),
                                  );
                                },
                              ),
                            ),
                          ),
                        ],
                      ),
                      const Divider(height: 20),
                    ],

                    if (_loadingRouteDetail)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 28),
                        child: Center(child: CircularProgressIndicator()),
                      )
                    else if (selectedMatch != null && selectedMatch.routes.isNotEmpty) ...<Widget>[
                      // 当前匹配条目元信息（单行省略，防止撑爆排版）
                      Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: Row(
                          children: <Widget>[
                            Expanded(
                              child: Text(
                                <String>[
                                  selectedMatch.title,
                                  if (selectedMatch.year.isNotEmpty) selectedMatch.year,
                                  if (selectedMatch.remarks.isNotEmpty) selectedMatch.remarks,
                                ].join(' · '),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                                      fontWeight: FontWeight.w600,
                                    ),
                              ),
                            ),
                            if (_droppedNoiseCount > 0)
                              Text(
                                '已过滤 $_droppedNoiseCount 条无关项',
                                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                                      color: colorScheme.onSurfaceVariant,
                                    ),
                              ),
                          ],
                        ),
                      ),

                      // 线路切换
                      Row(
                        children: <Widget>[
                          const Text('线路：', style: TextStyle(fontWeight: FontWeight.w600)),
                          const SizedBox(width: 8),
                          Expanded(
                            child: SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              child: Row(
                                children:
                                    List<Widget>.generate(selectedMatch.routes.length, (ri) {
                                  final r = selectedMatch.routes[ri];
                                  return Padding(
                                    padding: const EdgeInsets.only(right: 8),
                                    child: FilterChip(
                                      visualDensity: VisualDensity.compact,
                                      label: Text('${r.name} (${r.episodes.length})'),
                                      selected: ri == _selectedRouteIndex,
                                      onSelected: (_) =>
                                          setState(() => _selectedRouteIndex = ri),
                                    ),
                                  );
                                }),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),

                      // 选集网格（高亮历史观看集数，统一紧凑按钮宽度）
                      if (selectedRoute != null)
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: selectedRoute.episodes.map((ep) {
                            final isLastWatched =
                                history != null && history.episodeIndex == ep.index;
                            return ActionChip(
                              backgroundColor: isLastWatched
                                  ? colorScheme.primary.withValues(alpha: 0.28)
                                  : null,
                              avatar: isLastWatched
                                  ? Icon(
                                      Icons.history_rounded,
                                      size: 16,
                                      color: colorScheme.primary,
                                    )
                                  : null,
                              label: ConstrainedBox(
                                constraints: const BoxConstraints(minWidth: 44, maxWidth: 160),
                                child: Text(
                                  ep.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  textAlign: TextAlign.center,
                                ),
                              ),
                              onPressed: () =>
                                  _launchSpecificEpisode(selectedMatch, selectedRoute, ep, history),
                            );
                          }).toList(),
                        ),
                    ] else
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 20),
                        child: Center(
                          child: Text('该源暂未返回有效分集，请切换上方其他播放源或点击「改词重搜」试试'),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _defaultPoster() {
    return Container(
      color: const Color(0xFF1E293B),
      child: const Center(child: Icon(Icons.movie_outlined, size: 36)),
    );
  }
}

/// 多源快速选择弹窗（当命中源超过 5 个时一键整齐浏览切换）
class _ProviderPickerDialog extends StatelessWidget {
  const _ProviderPickerDialog({
    required this.groups,
    this.selectedProviderId,
  });

  final List<ProviderMatchGroup> groups;
  final String? selectedProviderId;

  @override
  Widget build(BuildContext context) {
    final maxH = (MediaQuery.sizeOf(context).height * 0.58).clamp(200.0, 420.0);
    return AlertDialog(
      title: Text('选择播放源（共 ${groups.length} 个）'),
      content: SizedBox(
        width: 480,
        height: maxH,
        child: ListView.separated(
          itemCount: groups.length,
          separatorBuilder: (_, _) => const Divider(height: 1),
          itemBuilder: (context, index) {
            final g = groups[index];
            final isCloud = g.providerKind == ProviderKind.cloudDrive;
            final isSelected = g.providerId == selectedProviderId;
            final bestTitle = g.matches.first.title;
            return ListTile(
              selected: isSelected,
              leading: Icon(
                isCloud ? Icons.cloud_done_rounded : Icons.dns_rounded,
                color: isCloud ? const Color(0xFF22D3EE) : null,
              ),
              title: Text(
                g.providerName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                '首选匹配：$bestTitle（共 ${g.matches.length} 条）',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: isSelected ? const Icon(Icons.check_rounded) : null,
              onTap: () => Navigator.of(context).pop(g),
            );
          },
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}

/// 独立管理 TextEditingController 生命周期的改词重搜弹窗（退场动画结束后自动 dispose）
class _CustomKeywordDialog extends StatefulWidget {
  const _CustomKeywordDialog({
    required this.initialKeyword,
    required this.title,
    required this.originalTitle,
  });

  final String initialKeyword;
  final String title;
  final String originalTitle;

  @override
  State<_CustomKeywordDialog> createState() => _CustomKeywordDialogState();
}

class _CustomKeywordDialogState extends State<_CustomKeywordDialog> {
  late final TextEditingController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController(text: widget.initialKeyword);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('换关键词重新搜源'),
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            TextField(
              controller: _ctrl,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: '搜索关键词',
                hintText: '如译名不匹配，可输入简短片名、别名或原名',
              ),
              onSubmitted: (v) => Navigator.of(context).pop(v.trim()),
            ),
            if (widget.originalTitle.isNotEmpty &&
                widget.originalTitle != widget.title) ...<Widget>[
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                children: <Widget>[
                  ActionChip(
                    label: Text('使用原名：${widget.originalTitle}'),
                    onPressed: () => _ctrl.text = widget.originalTitle,
                  ),
                  ActionChip(
                    label: Text('恢复中文名：${widget.title}'),
                    onPressed: () => _ctrl.text = widget.title,
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_ctrl.text.trim()),
          child: const Text('重新搜索'),
        ),
      ],
    );
  }
}
