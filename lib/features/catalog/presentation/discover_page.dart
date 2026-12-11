import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/models/media_models.dart';
import '../../../core/providers/storage_providers.dart';
import '../../../core/utils/formatters.dart';
import '../data/metadata_provider.dart';
import '../providers/catalog_providers.dart';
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
    final filter = ref.watch(discoverFilterProvider);
    final feedAsync = ref.watch(discoverFeedProvider);
    final historyAsync = ref.watch(watchHistoryProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('聚合发现'),
        actions: <Widget>[
          IconButton(
            tooltip: '搜索影视',
            icon: const Icon(Icons.search_rounded),
            onPressed: () => context.go('/search'),
          ),
          IconButton(
            tooltip: '刷新列表',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: () => ref.invalidate(discoverFeedProvider),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: NotificationListener<ScrollNotification>(
        onNotification: (notification) {
          if (notification.metrics.pixels >= notification.metrics.maxScrollExtent - 300) {
            ref.read(discoverFeedProvider.notifier).loadMore();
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
                          Text('元数据加载异常：$err', textAlign: TextAlign.center),
                          const SizedBox(height: 12),
                          FilledButton.tonal(
                            onPressed: () => ref.invalidate(discoverFeedProvider),
                            child: const Text('重试'),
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
                            FilledButton.tonal(
                              onPressed: () => context.go('/search'),
                              child: const Text('去聚合搜索找片'),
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
          ],
        ),
      ),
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
