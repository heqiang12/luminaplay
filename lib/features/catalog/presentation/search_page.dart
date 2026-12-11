import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/models/media_models.dart';
import '../../detail/presentation/media_detail_page.dart';
import '../../plugins/providers/plugin_providers.dart';
import '../providers/catalog_providers.dart';
import 'widgets/media_poster_card.dart';

/// 全局聚合搜索页（并发检索：已启用的网盘/插件源直搜 + 元数据中心聚合结果）
class SearchPage extends ConsumerStatefulWidget {
  const SearchPage({super.key});

  @override
  ConsumerState<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends ConsumerState<SearchPage> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(
      text: ref.read(searchQueryProvider).keyword,
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _triggerSearch() {
    ref.read(searchQueryProvider.notifier).submit(_controller.text);
  }

  @override
  Widget build(BuildContext context) {
    final queryState = ref.watch(searchQueryProvider);
    final resultsAsync = ref.watch(catalogSearchResultsProvider);
    final directAsync = ref.watch(directProviderSearchProvider(queryState.keyword));

    return Scaffold(
      appBar: AppBar(title: const Text('聚合搜索')),
      body: Column(
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Expanded(
                      child: TextField(
                        controller: _controller,
                        textInputAction: TextInputAction.search,
                        onSubmitted: (_) => _triggerSearch(),
                        decoration: InputDecoration(
                          hintText: '搜索电影、电视剧、动漫或综艺片名...',
                          prefixIcon: const Icon(Icons.search_rounded),
                          suffixIcon: _controller.text.isNotEmpty
                              ? IconButton(
                                  icon: const Icon(Icons.clear_rounded),
                                  onPressed: () {
                                    _controller.clear();
                                    _triggerSearch();
                                    setState(() {});
                                  },
                                )
                              : null,
                        ),
                        onChanged: (_) => setState(() {}),
                      ),
                    ),
                    const SizedBox(width: 8),
                    if (MediaQuery.sizeOf(context).width < 460)
                      FilledButton(
                        onPressed: _triggerSearch,
                        child: const Text('搜索'),
                      )
                    else
                      FilledButton.icon(
                        onPressed: _triggerSearch,
                        icon: const Icon(Icons.search_rounded),
                        label: const Text('搜索'),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: MediaCategory.values.map((cat) {
                      return Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: ChoiceChip(
                          label: Text(cat.label),
                          selected: queryState.category == cat,
                          onSelected: (_) {
                            ref.read(searchQueryProvider.notifier).setCategory(cat);
                          },
                        ),
                      );
                    }).toList(),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: queryState.keyword.isEmpty
                ? const Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Icon(Icons.travel_explore_rounded, size: 52),
                        SizedBox(height: 12),
                        Text('输入片名即可同时检索元数据中心与已启用的播放源'),
                      ],
                    ),
                  )
                : CustomScrollView(
                    slivers: <Widget>[
                      // 区块一：已启用网盘与插件源直搜结果
                      directAsync.when(
                        loading: () => const SliverToBoxAdapter(
                          child: Padding(
                            padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                            child: LinearProgressIndicator(minHeight: 2),
                          ),
                        ),
                        error: (_, _) => const SliverToBoxAdapter(child: SizedBox.shrink()),
                        data: (matches) {
                          if (matches.isEmpty) {
                            return const SliverToBoxAdapter(child: SizedBox.shrink());
                          }
                          return SliverToBoxAdapter(
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  Text(
                                    '已启用播放源 / 网盘直搜命中 (${matches.length})',
                                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                                          fontWeight: FontWeight.w700,
                                        ),
                                  ),
                                  const SizedBox(height: 8),
                                  ...matches.take(12).map((m) {
                                    final isCloud = m.providerKind == ProviderKind.cloudDrive;
                                    return Card(
                                      margin: const EdgeInsets.only(bottom: 8),
                                      child: ListTile(
                                        leading: Icon(
                                          isCloud
                                              ? Icons.cloud_done_rounded
                                              : Icons.play_circle_outline_rounded,
                                          color: isCloud
                                              ? const Color(0xFF22D3EE)
                                              : Theme.of(context).colorScheme.primary,
                                        ),
                                        title: Text(
                                          m.title,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                        subtitle: Text(
                                          <String>[
                                            '[${m.providerKind.label}] ${m.providerName}',
                                            if (m.remarks.isNotEmpty) m.remarks,
                                            if (m.year.isNotEmpty) m.year,
                                          ].join(' · '),
                                        ),
                                        trailing: const Icon(Icons.chevron_right_rounded),
                                        onTap: () {
                                          final item = MediaItem(
                                            uid: 'direct:${m.providerId}:${m.itemId}',
                                            category: queryState.category == MediaCategory.all
                                                ? MediaCategory.tv
                                                : queryState.category,
                                            title: m.title,
                                            posterUrl: m.posterUrl,
                                            year: m.year,
                                            metadataSource: m.providerName,
                                            directProviderId: m.providerId,
                                            directProviderItemId: m.itemId,
                                          );
                                          context.push(
                                            '/detail',
                                            extra: MediaDetailRouteArgs(
                                              media: item,
                                              initialMatch: m,
                                            ),
                                          );
                                        },
                                      ),
                                    );
                                  }),
                                ],
                              ),
                            ),
                          );
                        },
                      ),

                      // 区块二：元数据聚合结果
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
                          child: Text(
                            '元数据聚合结果',
                            style: Theme.of(context).textTheme.titleMedium?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                          ),
                        ),
                      ),
                      resultsAsync.when(
                        loading: () => const SliverToBoxAdapter(
                          child: Padding(
                            padding: EdgeInsets.all(32),
                            child: Center(child: CircularProgressIndicator()),
                          ),
                        ),
                        error: (err, _) => SliverToBoxAdapter(
                          child: Padding(
                            padding: const EdgeInsets.all(20),
                            child: Text('元数据搜索失败：$err'),
                          ),
                        ),
                        data: (items) {
                          if (items.isEmpty) {
                            return const SliverToBoxAdapter(
                              child: Padding(
                                padding: EdgeInsets.all(24),
                                child: Center(child: Text('元数据中心未匹配到条目')),
                              ),
                            );
                          }
                          final width = MediaQuery.sizeOf(context).width;
                          final cols = width >= 1200
                              ? 6
                              : width >= 840
                                  ? 4
                                  : 2;
                          return SliverPadding(
                            padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                            sliver: SliverGrid(
                              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                                crossAxisCount: cols,
                                mainAxisSpacing: 14,
                                crossAxisSpacing: 14,
                                childAspectRatio: 0.62,
                              ),
                              delegate: SliverChildBuilderDelegate(
                                (context, index) {
                                  final item = items[index];
                                  return MediaPosterCard(
                                    item: item,
                                    onTap: () => context.push('/detail', extra: item),
                                  );
                                },
                                childCount: items.length,
                              ),
                            ),
                          );
                        },
                      ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}
