import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/models/media_models.dart';
import '../../../core/providers/storage_providers.dart';
import '../../../core/utils/formatters.dart';
import '../../detail/presentation/media_detail_page.dart';
import '../../plugins/domain/media_provider.dart';
import '../../plugins/providers/plugin_providers.dart';
import '../data/aggregated_catalog_repository.dart';
import '../data/metadata_provider.dart';
import '../data/source_browser_service.dart';
import '../providers/catalog_providers.dart';
import '../providers/source_browse_providers.dart';
import 'widgets/media_poster_card.dart';

/// 聚合浏览发现页：顶部「继续观看」续播条 + 全品类筛选器 + 支持分页加载的自适应多列海报墙
class DiscoverPage extends ConsumerWidget {
  const DiscoverPage({super.key});

  static const List<(String code, String label)> _yearOptions = <(String, String)>[
    ('', '全部年份'),
    ('2026', '2026 年'),
    ('2025', '2025 年'),
    ('2024', '2024 年'),
    ('2023', '2023 年'),
    ('2022', '2022 年'),
    ('2021', '2021 年'),
    ('2020', '2020 年'),
    ('2010s', '2010 年代'),
    ('classic', '2010 前经典'),
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mode = ref.watch(discoverModeProvider);
    final filter = ref.watch(discoverFilterProvider);
    final historyAsync = ref.watch(watchHistoryProvider);
    final isCompactWidth = MediaQuery.sizeOf(context).width < 600;

    return Scaffold(
      appBar: AppBar(
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (!isCompactWidth) ...<Widget>[
              const Text('聚合发现'),
              const SizedBox(width: 14),
            ],
            Flexible(
              child: SegmentedButton<DiscoverMode>(
                key: const Key('discover_mode_switcher'),
                showSelectedIcon: false,
                style: const ButtonStyle(
                  visualDensity: VisualDensity.compact,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                segments: const <ButtonSegment<DiscoverMode>>[
                  ButtonSegment<DiscoverMode>(
                    value: DiscoverMode.metadata,
                    label: Text('影视榜单'),
                  ),
                  ButtonSegment<DiscoverMode>(
                    value: DiscoverMode.sources,
                    label: Text('片源直览'),
                  ),
                ],
                selected: <DiscoverMode>{mode},
                onSelectionChanged: (next) {
                  if (next.isNotEmpty) {
                    ref.read(discoverModeProvider.notifier).setMode(next.first);
                  }
                },
              ),
            ),
          ],
        ),
        actions: <Widget>[
          IconButton(
            tooltip: '搜索影视',
            icon: const Icon(Icons.search_rounded),
            onPressed: () => context.go('/search'),
          ),
          IconButton(
            tooltip: '刷新列表',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: () {
              if (mode == DiscoverMode.metadata) {
                ref.invalidate(discoverFeedProvider);
              } else {
                ref.read(sourceBrowserServiceProvider).clearCache();
                ref.invalidate(sourceBrowseFeedProvider);
              }
            },
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: NotificationListener<ScrollNotification>(
        onNotification: (notification) {
          if (notification.metrics.pixels >= notification.metrics.maxScrollExtent - 300) {
            if (mode == DiscoverMode.metadata) {
              ref.read(discoverFeedProvider.notifier).loadMore();
            } else {
              ref.read(sourceBrowseFeedProvider.notifier).loadMore();
            }
          }
          return false;
        },
        child: CustomScrollView(
          slivers: <Widget>[
            // 1. 「继续观看」置顶续播横栏
            historyAsync.when(
              data: (entries) {
                if (entries.isEmpty) {
                  return const SliverToBoxAdapter(child: SizedBox.shrink());
                }
                return SliverToBoxAdapter(
                  child: _ContinueWatchingStrip(
                    entries: entries.take(10).toList(),
                    onTapEntry: (entry) {
                      context.push('/detail', extra: entry.toMediaItem());
                    },
                  ),
                );
              },
              loading: () => const SliverToBoxAdapter(child: SizedBox.shrink()),
              error: (_, _) => const SliverToBoxAdapter(child: SizedBox.shrink()),
            ),

            if (mode == DiscoverMode.sources)
              ..._buildSourceBrowseSlivers(context, ref)
            else
              ..._buildMetadataSlivers(context, ref, filter),
          ],
        ),
      ),
    );
  }

  List<Widget> _buildMetadataSlivers(
    BuildContext context,
    WidgetRef ref,
    CatalogFilter filter,
  ) {
    final feedAsync = ref.watch(discoverFeedProvider);
    return <Widget>[

            // 2. 多维筛选面板（品类 / 国家地区 / 题材类型 / 排序与年代）
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    // 第 1 行：品类大类 + 一键重置筛选
                    Row(
                      children: <Widget>[
                        Expanded(
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Row(
                              children: MediaCategory.values.map((cat) {
                                final selected = filter.category == cat;
                                return Padding(
                                  padding: const EdgeInsets.only(right: 8),
                                  child: ChoiceChip(
                                    label: Text(cat.label),
                                    selected: selected,
                                    onSelected: (_) {
                                      ref.read(discoverFilterProvider.notifier).setCategory(cat);
                                    },
                                  ),
                                );
                              }).toList(),
                            ),
                          ),
                        ),
                        if (filter.hasSubFilters)
                          TextButton.icon(
                            key: const Key('discover_reset_filters_button'),
                            onPressed: () {
                              ref.read(discoverFilterProvider.notifier).resetSubFilters();
                            },
                            icon: const Icon(Icons.restart_alt_rounded, size: 17),
                            label: const Text('重置'),
                          ),
                      ],
                    ),
                    const SizedBox(height: 8),

                    // 第 2 行：国家 / 地区横向筛选条
                    _DiscoverChipRow<CatalogRegion>(
                      rowKey: const Key('discover_region_strip'),
                      title: '地区',
                      items: CatalogRegion.values,
                      selectedItem: filter.region,
                      labelOf: (r) => r.label,
                      onSelect: (r) => ref.read(discoverFilterProvider.notifier).setRegion(r),
                    ),
                    const SizedBox(height: 6),

                    // 第 3 行：题材 / 类型横向筛选条
                    _DiscoverChipRow<CatalogGenre>(
                      rowKey: const Key('discover_genre_strip'),
                      title: '类型',
                      items: CatalogGenre.values,
                      selectedItem: filter.genre,
                      labelOf: (g) => g.label,
                      onSelect: (g) => ref.read(discoverFilterProvider.notifier).setGenre(g),
                    ),
                    const SizedBox(height: 8),

                    // 第 4 行：排序 + 年份/年代下拉
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: <Widget>[
                        ...CatalogSortBy.values.map((sort) {
                          return FilterChip(
                            visualDensity: VisualDensity.compact,
                            label: Text(sort.label),
                            selected: filter.sortBy == sort,
                            onSelected: (_) {
                              ref.read(discoverFilterProvider.notifier).setSortBy(sort);
                            },
                          );
                        }),
                        DropdownButtonHideUnderline(
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
                            decoration: BoxDecoration(
                              color: Theme.of(context).colorScheme.surfaceContainerHighest,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: DropdownButton<String>(
                              value: _yearOptions.any((e) => e.$1 == filter.year)
                                  ? filter.year
                                  : '',
                              isDense: true,
                              items: _yearOptions
                                  .map(
                                    (opt) => DropdownMenuItem<String>(
                                      value: opt.$1,
                                      child: Text(opt.$2),
                                    ),
                                  )
                                  .toList(),
                              onChanged: (v) {
                                ref.read(discoverFilterProvider.notifier).setYear(v ?? '');
                              },
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),

            // 3. 聚合海报墙主体 + 分页加载更多
            ...feedAsync.when(
              loading: () => <Widget>[
                const SliverFillRemaining(
                  hasScrollBody: false,
                  child: Center(child: CircularProgressIndicator()),
                ),
              ],
              error: (err, _) => <Widget>[
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          const Icon(Icons.cloud_off_rounded, size: 48),
                          const SizedBox(height: 12),
                          Text(
                            '元数据加载失败：${AggregatedCatalogRepository.formatNetworkError(err)}',
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: 12),
                          Wrap(
                            spacing: 10,
                            runSpacing: 8,
                            alignment: WrapAlignment.center,
                            children: <Widget>[
                              FilledButton.tonal(
                                onPressed: () => ref.invalidate(discoverFeedProvider),
                                child: const Text('重试'),
                              ),
                              OutlinedButton(
                                onPressed: () => ref
                                    .read(discoverModeProvider.notifier)
                                    .setMode(DiscoverMode.sources),
                                child: const Text('切到片源直览'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
              data: (result) {
                final slivers = <Widget>[];

                if (result.suggestConfigureTmdb || result.noticeMessage != null) {
                  slivers.add(
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                        child: Card(
                          color: Theme.of(context)
                              .colorScheme
                              .primaryContainer
                              .withValues(alpha: 0.25),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                            child: Row(
                              children: <Widget>[
                                Icon(
                                  Icons.auto_awesome_rounded,
                                  color: Theme.of(context).colorScheme.primary,
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Text(
                                    result.noticeMessage ??
                                        '当前免 Key 使用 Bangumi 放送库；前往设置填入免费 TMDB API Key 即可解锁全品类电影/剧集/综艺榜单。',
                                    style: Theme.of(context).textTheme.bodySmall,
                                  ),
                                ),
                                if (result.suggestConfigureTmdb)
                                  TextButton(
                                    onPressed: () => context.go('/settings'),
                                    child: const Text('去配置'),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                }

                if (result.items.isEmpty) {
                  slivers.add(
                    SliverFillRemaining(
                      hasScrollBody: false,
                      child: Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            const Icon(Icons.movie_filter_outlined, size: 48),
                            const SizedBox(height: 10),
                            const Text('当前筛选暂无条目'),
                            const SizedBox(height: 12),
                            Wrap(
                              spacing: 10,
                              runSpacing: 8,
                              alignment: WrapAlignment.center,
                              children: <Widget>[
                                FilledButton.tonal(
                                  onPressed: () => ref
                                      .read(discoverModeProvider.notifier)
                                      .setMode(DiscoverMode.sources),
                                  child: const Text('切到片源直览'),
                                ),
                                OutlinedButton(
                                  onPressed: () => context.go('/search'),
                                  child: const Text('去聚合搜索找片'),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                  return slivers;
                }

                final screenWidth = MediaQuery.sizeOf(context).width;
                final crossAxisCount = screenWidth >= 1400
                    ? 7
                    : screenWidth >= 1100
                        ? 5
                        : screenWidth >= 840
                            ? 4
                            : screenWidth >= 600
                                ? 3
                                : 2;

                slivers.add(
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                    sliver: SliverGrid(
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: crossAxisCount,
                        mainAxisSpacing: 14,
                        crossAxisSpacing: 14,
                        childAspectRatio: 0.62,
                      ),
                      delegate: SliverChildBuilderDelegate(
                        (context, index) {
                          final item = result.items[index];
                          return MediaPosterCard(
                            item: item,
                            onTap: () => context.push('/detail', extra: item),
                          );
                        },
                        childCount: result.items.length,
                      ),
                    ),
                  ),
                );

                if (result.hasMore) {
                  slivers.add(
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
                        child: Center(
                          child: result.loadingMore
                              ? const CircularProgressIndicator()
                              : OutlinedButton.icon(
                                  key: const Key('discover_load_more_button'),
                                  onPressed: () =>
                                      ref.read(discoverFeedProvider.notifier).loadMore(),
                                  icon: const Icon(Icons.expand_more_rounded),
                                  label: Text('加载更多（当前已加载第 ${result.page} 页）'),
                                ),
                        ),
                      ),
                    ),
                  );
                }

                return slivers;
              },
            ),
    ];
  }

  /// 「片源直览」模式：支持按源分组聚合（智能语义分类）或单源原生分类直览，点开 100% 存在秒出选集
  List<Widget> _buildSourceBrowseSlivers(BuildContext context, WidgetRef ref) {
    final selection = ref.watch(sourceBrowseSelectionProvider);
    final sources = ref.watch(browsableSourcesProvider);
    final groupNames = ref.watch(pluginGroupNamesProvider);
    final feedAsync = ref.watch(sourceBrowseFeedProvider);
    final colorScheme = Theme.of(context).colorScheme;

    final slivers = <Widget>[
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              // 第 1 行：分组 / 单源范围选择条
              Row(
                children: <Widget>[
                  Expanded(
                    child: SizedBox(
                      height: 38,
                      child: ListView(
                        key: const Key('source_browse_scope_strip'),
                        scrollDirection: Axis.horizontal,
                        children: <Widget>[
                          Padding(
                            padding: const EdgeInsets.only(right: 6),
                            child: ChoiceChip(
                              visualDensity: VisualDensity.compact,
                              showCheckmark: false,
                              avatar: const Icon(Icons.layers_rounded, size: 15),
                              label: Text('全部源 (${sources.length})'),
                              selected:
                                  !selection.isSingleSourceMode && selection.groupName == null,
                              onSelected: (_) => ref
                                  .read(sourceBrowseSelectionProvider.notifier)
                                  .selectGroup(null),
                            ),
                          ),
                          ...groupNames.map((g) {
                            final cnt = sources.where((s) => s.groups.contains(g)).length;
                            final selected =
                                !selection.isSingleSourceMode && selection.groupName == g;
                            return Padding(
                              padding: const EdgeInsets.only(right: 6),
                              child: ChoiceChip(
                                visualDensity: VisualDensity.compact,
                                showCheckmark: false,
                                avatar: const Icon(Icons.folder_special_rounded, size: 15),
                                label: Text('$g ($cnt)'),
                                selected: selected,
                                onSelected: (_) => ref
                                    .read(sourceBrowseSelectionProvider.notifier)
                                    .selectGroup(g),
                              ),
                            );
                          }),
                          if (sources.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
                              child: VerticalDivider(
                                width: 1,
                                color: colorScheme.outlineVariant,
                              ),
                            ),
                          ...sources.map((s) {
                            final selected = selection.singleProviderId == s.provider.id;
                            return Padding(
                              padding: const EdgeInsets.only(right: 6),
                              child: ChoiceChip(
                                visualDensity: VisualDensity.compact,
                                showCheckmark: false,
                                avatar: const Icon(Icons.dns_rounded, size: 15),
                                label: Text(s.provider.name),
                                selected: selected,
                                onSelected: (_) => ref
                                    .read(sourceBrowseSelectionProvider.notifier)
                                    .selectSingleProvider(s.provider.id),
                              ),
                            );
                          }),
                        ],
                      ),
                    ),
                  ),
                  if (MediaQuery.sizeOf(context).width < 520)
                    IconButton(
                      tooltip: '管理播放源与分组',
                      onPressed: () => context.go('/plugins'),
                      icon: const Icon(Icons.tune_rounded, size: 20),
                    )
                  else
                    TextButton.icon(
                      onPressed: () => context.go('/plugins'),
                      icon: const Icon(Icons.tune_rounded, size: 17),
                      label: const Text('管源/分组'),
                    ),
                ],
              ),
              const SizedBox(height: 8),

              // 第 2-3 行：单源模式展示该源原生全部分类；分组模式展示语义大类 + 细分标签
              if (selection.isSingleSourceMode)
                _buildSingleSourceCategoryBar(ref, selection)
              else ...<Widget>[
                _DiscoverChipRow<SourceSemanticCategory>(
                  rowKey: const Key('source_semantic_category_strip'),
                  title: '大类',
                  items: SourceSemanticCategory.values,
                  selectedItem: selection.semanticCategory,
                  labelOf: (c) => c.label,
                  onSelect: (c) => ref
                      .read(sourceBrowseSelectionProvider.notifier)
                      .setSemanticCategory(c),
                ),
                const SizedBox(height: 6),
                _DiscoverChipRow<SourceSemanticTag>(
                  rowKey: const Key('source_semantic_tag_strip'),
                  title: '细分',
                  items: SourceSemanticTag.values,
                  selectedItem: selection.semanticTag,
                  labelOf: (t) => t.label,
                  onSelect: (t) =>
                      ref.read(sourceBrowseSelectionProvider.notifier).setSemanticTag(t),
                ),
              ],
            ],
          ),
        ),
      ),
    ];

    slivers.addAll(
      feedAsync.when(
        loading: () => const <Widget>[
          SliverFillRemaining(
            hasScrollBody: false,
            child: Center(child: CircularProgressIndicator()),
          ),
        ],
        error: (err, _) => <Widget>[
          SliverFillRemaining(
            hasScrollBody: false,
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    const Icon(Icons.cloud_off_rounded, size: 48),
                    const SizedBox(height: 12),
                    Text('拉取片源列表失败：$err', textAlign: TextAlign.center),
                    const SizedBox(height: 12),
                    FilledButton.tonal(
                      onPressed: () => ref.invalidate(sourceBrowseFeedProvider),
                      child: const Text('重试'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
        data: (result) {
          final bodySlivers = <Widget>[];
          if (result.noticeMessage != null) {
            bodySlivers.add(
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                  child: Card(
                    color: colorScheme.primaryContainer.withValues(alpha: 0.22),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      child: Row(
                        children: <Widget>[
                          Icon(Icons.info_outline_rounded, color: colorScheme.primary, size: 20),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              result.noticeMessage!,
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            );
          }

          if (result.entries.isEmpty) {
            bodySlivers.add(
              SliverFillRemaining(
                hasScrollBody: false,
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      const Icon(Icons.video_library_outlined, size: 48),
                      const SizedBox(height: 10),
                      const Text('当前范围与分类暂无影片'),
                      const SizedBox(height: 12),
                      FilledButton.tonal(
                        onPressed: () => context.go('/plugins'),
                        child: const Text('去插件页管理或测活播放源'),
                      ),
                    ],
                  ),
                ),
              ),
            );
            return bodySlivers;
          }

          final screenWidth = MediaQuery.sizeOf(context).width;
          final crossAxisCount = screenWidth >= 1400
              ? 7
              : screenWidth >= 1100
                  ? 5
                  : screenWidth >= 840
                      ? 4
                      : screenWidth >= 600
                          ? 3
                          : 2;

          bodySlivers.add(
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
              sliver: SliverGrid(
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: crossAxisCount,
                  mainAxisSpacing: 14,
                  crossAxisSpacing: 14,
                  childAspectRatio: 0.62,
                ),
                delegate: SliverChildBuilderDelegate(
                  (context, index) {
                    final entry = result.entries[index];
                    return MediaPosterCard(
                      item: entry.mediaItem,
                      onTap: () => context.push(
                        '/detail',
                        extra: MediaDetailRouteArgs(
                          media: entry.mediaItem,
                          initialMatch: entry.match,
                        ),
                      ),
                    );
                  },
                  childCount: result.entries.length,
                ),
              ),
            ),
          );

          if (result.hasMore) {
            bodySlivers.add(
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
                  child: Center(
                    child: result.loadingMore
                        ? const CircularProgressIndicator()
                        : OutlinedButton.icon(
                            key: const Key('source_browse_load_more_button'),
                            onPressed: () =>
                                ref.read(sourceBrowseFeedProvider.notifier).loadMore(),
                            icon: const Icon(Icons.expand_more_rounded),
                            label: Text('加载更多（第 ${result.page} 页）'),
                          ),
                  ),
                ),
              ),
            );
          }
          return bodySlivers;
        },
      ),
    );

    return slivers;
  }

  Widget _buildSingleSourceCategoryBar(
    WidgetRef ref,
    SourceBrowseSelection selection,
  ) {
    final catsAsync = ref.watch(singleSourceCategoriesProvider(selection.singleProviderId!));
    return catsAsync.when(
      loading: () => const SizedBox(
        height: 36,
        child: Align(
          alignment: Alignment.centerLeft,
          child: Text('正在加载该源站内分类...', style: TextStyle(fontSize: 12.5)),
        ),
      ),
      error: (_, _) => const SizedBox.shrink(),
      data: (cats) {
        if (cats.isEmpty) return const SizedBox.shrink();
        final selectedCat = cats.firstWhere(
          (c) => c.id == selection.nativeCategoryId,
          orElse: () => cats.first,
        );
        return _DiscoverChipRow<ProviderCategory>(
          rowKey: const Key('single_source_native_category_strip'),
          title: '分类',
          items: cats,
          selectedItem: selectedCat,
          labelOf: (c) => c.name,
          onSelect: (c) =>
              ref.read(sourceBrowseSelectionProvider.notifier).setNativeCategory(c.id),
        );
      },
    );
  }
}

/// 首页顶部「继续观看」续播条（展示源名、集数与进度）
class _ContinueWatchingStrip extends StatelessWidget {
  const _ContinueWatchingStrip({
    required this.entries,
    required this.onTapEntry,
  });

  final List<WatchHistoryEntry> entries;
  final ValueChanged<WatchHistoryEntry> onTapEntry;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              const Icon(Icons.history_rounded, size: 18),
              const SizedBox(width: 6),
              Text(
                '继续观看',
                style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: 112,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: entries.length,
              separatorBuilder: (_, _) => const SizedBox(width: 12),
              itemBuilder: (context, index) {
                final entry = entries[index];
                return SizedBox(
                  width: 260,
                  child: Card(
                    margin: EdgeInsets.zero,
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: () => onTapEntry(entry),
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: <Widget>[
                            Row(
                              children: <Widget>[
                                Expanded(
                                  child: Text(
                                    entry.mediaTitle,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                                          fontWeight: FontWeight.w700,
                                        ),
                                  ),
                                ),
                                const Icon(Icons.play_circle_fill_rounded, size: 22),
                              ],
                            ),
                            Text(
                              '${entry.providerName} · ${entry.episodeTitle.isNotEmpty ? entry.episodeTitle : '第${entry.episodeIndex}集'} · ${formatDurationMs(entry.positionMs)}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                                  ),
                            ),
                            ClipRRect(
                              borderRadius: BorderRadius.circular(4),
                              child: LinearProgressIndicator(
                                value: entry.progressRatio,
                                minHeight: 5,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// 紧凑单行横向筛选胶囊条（用于地区与题材类型筛选，不占纵向空间）
class _DiscoverChipRow<T> extends StatelessWidget {
  const _DiscoverChipRow({
    required this.rowKey,
    required this.title,
    required this.items,
    required this.selectedItem,
    required this.labelOf,
    required this.onSelect,
  });

  final Key rowKey;
  final String title;
  final List<T> items;
  final T selectedItem;
  final String Function(T) labelOf;
  final ValueChanged<T> onSelect;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return SizedBox(
      height: 36,
      child: Row(
        children: <Widget>[
          SizedBox(
            width: 36,
            child: Text(
              title,
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                    fontWeight: FontWeight.w600,
                  ),
            ),
          ),
          Expanded(
            child: ListView.separated(
              key: rowKey,
              scrollDirection: Axis.horizontal,
              itemCount: items.length,
              separatorBuilder: (_, _) => const SizedBox(width: 6),
              itemBuilder: (context, index) {
                final item = items[index];
                final selected = item == selectedItem;
                return ChoiceChip(
                  visualDensity: VisualDensity.compact,
                  showCheckmark: false,
                  label: Text(
                    labelOf(item),
                    style: const TextStyle(fontSize: 12.5),
                  ),
                  selected: selected,
                  onSelected: (_) => onSelect(item),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
