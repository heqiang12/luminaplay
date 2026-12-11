import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/models/media_models.dart';
import '../../../core/providers/storage_providers.dart';
import '../../../core/utils/formatters.dart';
import '../../catalog/providers/catalog_providers.dart';
import '../../player/domain/playback_session.dart';
import '../../plugins/domain/media_provider.dart';
import '../../plugins/providers/plugin_providers.dart';

/// 统一影视详情页：
/// - 并发聚合查询所有已启用播放源与网盘挂载（单源 12s 超时保护 + 网盘置顶 + 精确片名优先排序）
/// - 支持 Bangumi 简介自动补全、改词重搜（兼容中外译名差异）
/// - 自动读取历史记录，支持「继续观看」精准恢复与原源失效时的懒加载跨源对齐
class MediaDetailPage extends ConsumerStatefulWidget {
  const MediaDetailPage({super.key, required this.media});

  final MediaItem media;

  @override
  ConsumerState<MediaDetailPage> createState() => _MediaDetailPageState();
}

class _MediaDetailPageState extends ConsumerState<MediaDetailPage> {
  late MediaItem _media;
  late String _searchKeyword;

  bool _loadingSources = true;
  bool _loadingRouteDetail = false;
  List<ProviderMediaMatch> _matches = const <ProviderMediaMatch>[];
  int _selectedMatchIndex = 0;
  int _selectedRouteIndex = 0;

  @override
  void initState() {
    super.initState();
    _media = widget.media;
    _searchKeyword = widget.media.title;
    Future<void>.microtask(() {
      unawaited(_hydrateMetadata());
      unawaited(_aggregateSources());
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

  Future<void> _aggregateSources({String? overrideKeyword}) async {
    final keyword = (overrideKeyword ?? _searchKeyword).trim();
    if (overrideKeyword != null) {
      _searchKeyword = keyword;
    }

    setState(() => _loadingSources = true);
    final providers = ref.read(activeMediaProvidersProvider);
    final history = await ref.read(historyRepositoryProvider).getByMediaUid(_media.uid);

    if (providers.isEmpty || keyword.isEmpty) {
      if (!mounted) return;
      setState(() {
        _loadingSources = false;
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
    final merged = <ProviderMediaMatch>[];
    for (final b in batches) {
      merged.addAll(b);
    }

    final normalizedQuery = keyword.toLowerCase();
    int titleRelevance(ProviderMediaMatch m) {
      final t = m.title.toLowerCase().trim();
      if (t == normalizedQuery) return 0;
      if (t.contains(normalizedQuery) || normalizedQuery.contains(t)) return 1;
      return 2;
    }

    // 智能排序：1. 网盘置顶；2. 上次观看的源+精确条目；3. 片名完全匹配优先
    merged.sort((a, b) {
      final aCloud = a.providerKind == ProviderKind.cloudDrive ? 0 : 1;
      final bCloud = b.providerKind == ProviderKind.cloudDrive ? 0 : 1;
      if (aCloud != bCloud) return aCloud.compareTo(bCloud);

      if (history != null) {
        final aExactHist =
            (a.providerId == history.providerId && a.itemId == history.providerItemId) ? 0 : 1;
        final bExactHist =
            (b.providerId == history.providerId && b.itemId == history.providerItemId) ? 0 : 1;
        if (aExactHist != bExactHist) return aExactHist.compareTo(bExactHist);

        final aLast = a.providerId == history.providerId ? 0 : 1;
        final bLast = b.providerId == history.providerId ? 0 : 1;
        if (aLast != bLast) return aLast.compareTo(bLast);
      }

      return titleRelevance(a).compareTo(titleRelevance(b));
    });

    var initialIdx = 0;
    if (history != null) {
      final exactIdx = merged.indexWhere(
        (m) => m.providerId == history.providerId && m.itemId == history.providerItemId,
      );
      final providerIdx = merged.indexWhere((m) => m.providerId == history.providerId);
      if (exactIdx >= 0) {
        initialIdx = exactIdx;
      } else if (providerIdx >= 0) {
        initialIdx = providerIdx;
      }
    } else if (_media.directProviderId != null) {
      final dirIdx = merged.indexWhere(
        (m) =>
            m.providerId == _media.directProviderId &&
            (_media.directProviderItemId == null || m.itemId == _media.directProviderItemId),
      );
      if (dirIdx >= 0) initialIdx = dirIdx;
    }

    if (!mounted) return;
    setState(() {
      _matches = merged;
      _selectedMatchIndex = initialIdx;
      _selectedRouteIndex = 0;
      _loadingSources = false;
    });

    if (merged.isNotEmpty) {
      await _ensureMatchDetailLoaded(initialIdx);
    }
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
      copy[index] = enriched;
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

  Future<void> _launchSmartResume(WatchHistoryEntry? history) async {
    if (_matches.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('当前暂无可用播放源，请前往「插件」或「片库-网盘」添加规则/挂载')),
      );
      return;
    }

    // 先加载当前选中源；若当前源无分集，自动顺次尝试加载其他候选源详情（修复 XPath 备用源未加载问题）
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

    // 统计每个 providerId 返回了几条匹配（多条时显示片名便于区分）
    final providerCount = <String, int>{};
    for (final m in _matches) {
      providerCount[m.providerId] = (providerCount[m.providerId] ?? 0) + 1;
    }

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
          // 1. 顶部影视信息卡
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  ClipRRect(
                    borderRadius: BorderRadius.circular(10),
                    child: SizedBox(
                      width: 112,
                      height: 162,
                      child: _media.posterUrl.isNotEmpty
                          ? CachedNetworkImage(
                              imageUrl: _media.posterUrl,
                              fit: BoxFit.cover,
                              errorWidget: (_, _, _) => _defaultPoster(),
                            )
                          : _defaultPoster(),
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          _media.title,
                          style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                        ),
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          children: <Widget>[
                            Chip(label: Text(_media.category.label)),
                            if (_media.year.isNotEmpty) Chip(label: Text(_media.year)),
                            if (_media.totalEpisodes != null && _media.totalEpisodes! > 0)
                              Chip(label: Text('共 ${_media.totalEpisodes} 集')),
                            if (_media.rating > 0)
                              Chip(
                                avatar: const Icon(Icons.star_rounded, size: 16, color: Colors.amber),
                                label: Text(_media.rating.toStringAsFixed(1)),
                              ),
                            ..._media.genres.map((g) => Chip(label: Text(g))),
                          ],
                        ),
                        if (_media.overview.isNotEmpty) ...<Widget>[
                          const SizedBox(height: 10),
                          Text(
                            _media.overview,
                            maxLines: 4,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                                ),
                          ),
                        ],
                        const SizedBox(height: 14),
                        Wrap(
                          spacing: 10,
                          runSpacing: 8,
                          children: <Widget>[
                            FilledButton.icon(
                              key: const Key('primary_resume_play_button'),
                              onPressed: _loadingSources ? null : () => _launchSmartResume(history),
                              icon: const Icon(Icons.play_arrow_rounded),
                              label: Text(
                                history != null
                                    ? '继续观看 · ${history.providerName} ${history.episodeTitle.isNotEmpty ? history.episodeTitle : '第${history.episodeIndex}集'} (${formatDurationMs(history.positionMs)})'
                                    : '立即播放',
                              ),
                            ),
                            OutlinedButton.icon(
                              onPressed: () => ref.read(favoritesProvider.notifier).toggle(_media),
                              icon: Icon(isFav ? Icons.bookmark_added : Icons.bookmark_add_outlined),
                              label: Text(isFav ? '已追剧' : '加入追剧'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),

          const SizedBox(height: 18),

          // 2. 多源聚合标题栏 + 改词重搜按钮
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  '聚合播放源（网盘优先 · 当前搜索词：$_searchKeyword）',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                ),
              ),
              TextButton.icon(
                key: const Key('custom_keyword_research_button'),
                onPressed: _showCustomKeywordDialog,
                icon: const Icon(Icons.edit_note_rounded, size: 18),
                label: const Text('改词重搜'),
              ),
            ],
          ),
          const SizedBox(height: 8),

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
                    const Text('暂未在已启用的插件或网盘中匹配到片源'),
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
            // 播放源切换列表
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: List<Widget>.generate(_matches.length, (i) {
                final m = _matches[i];
                final isCloud = m.providerKind == ProviderKind.cloudDrive;
                final isSelected = i == _selectedMatchIndex;
                final multiFromSame = (providerCount[m.providerId] ?? 1) > 1;
                final chipText = multiFromSame
                    ? '[${m.providerKind.label}] ${m.providerName} · ${m.title}'
                    : '[${m.providerKind.label}] ${m.providerName}';

                return ChoiceChip(
                  avatar: Icon(
                    isCloud ? Icons.cloud_done_rounded : Icons.dns_rounded,
                    size: 16,
                    color: isCloud ? const Color(0xFF22D3EE) : null,
                  ),
                  label: Text(chipText),
                  selected: isSelected,
                  onSelected: (_) async {
                    setState(() {
                      _selectedMatchIndex = i;
                      _selectedRouteIndex = 0;
                    });
                    await _ensureMatchDetailLoaded(i);
                  },
                );
              }),
            ),
            const SizedBox(height: 14),

            if (_loadingRouteDetail)
              const Padding(
                padding: EdgeInsets.all(24),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (selectedMatch != null && selectedMatch.routes.isNotEmpty) ...<Widget>[
              // 当前选中匹配源的副标题信息（区分同名剧/年份/备注）
              if (selectedMatch.remarks.isNotEmpty || selectedMatch.title != _media.title)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Text(
                    <String>[
                      '匹配条目：${selectedMatch.title}',
                      if (selectedMatch.year.isNotEmpty) selectedMatch.year,
                      if (selectedMatch.remarks.isNotEmpty) selectedMatch.remarks,
                    ].join(' · '),
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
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
                        children: List<Widget>.generate(selectedMatch.routes.length, (ri) {
                          final r = selectedMatch.routes[ri];
                          return Padding(
                            padding: const EdgeInsets.only(right: 8),
                            child: FilterChip(
                              label: Text('${r.name} (${r.episodes.length})'),
                              selected: ri == _selectedRouteIndex,
                              onSelected: (_) => setState(() => _selectedRouteIndex = ri),
                            ),
                          );
                        }),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),

              // 选集网格（高亮历史观看集数）
              if (selectedRoute != null)
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: selectedRoute.episodes.map((ep) {
                    final isLastWatched = history != null && history.episodeIndex == ep.index;
                    return ActionChip(
                      backgroundColor: isLastWatched
                          ? Theme.of(context).colorScheme.primary.withValues(alpha: 0.28)
                          : null,
                      avatar: isLastWatched
                          ? Icon(
                              Icons.history_rounded,
                              size: 16,
                              color: Theme.of(context).colorScheme.primary,
                            )
                          : null,
                      label: Text(ep.title),
                      onPressed: () =>
                          _launchSpecificEpisode(selectedMatch, selectedRoute, ep, history),
                    );
                  }).toList(),
                ),
            ] else
              const Padding(
                padding: EdgeInsets.all(16),
                child: Text('该源暂未返回分集信息，请切换其他源或点击「改词重搜」试试'),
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
