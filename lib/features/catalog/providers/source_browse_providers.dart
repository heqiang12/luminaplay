import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../plugins/domain/media_provider.dart';
import '../../plugins/providers/plugin_providers.dart';
import '../data/source_browser_service.dart';

/// 发现页顶部双模式：影视榜单（TMDB/Bangumi 元数据）vs 片源直览（100% 存在可播）
enum DiscoverMode {
  metadata('影视榜单'),
  sources('片源直览');

  const DiscoverMode(this.label);

  final String label;
}

class DiscoverModeNotifier extends Notifier<DiscoverMode> {
  @override
  DiscoverMode build() => DiscoverMode.metadata;

  void setMode(DiscoverMode mode) => state = mode;
}

final discoverModeProvider = NotifierProvider<DiscoverModeNotifier, DiscoverMode>(
  DiscoverModeNotifier.new,
);

/// 片源直览服务单例（持有会话级分类缓存）
final sourceBrowserServiceProvider = Provider<SourceBrowserService>(
  (ref) => SourceBrowserService(),
);

/// 片源直览当前选中范围与分类状态
class SourceBrowseSelection {
  const SourceBrowseSelection({
    this.groupName,
    this.singleProviderId,
    this.nativeCategoryId = '',
    this.semanticCategory = SourceSemanticCategory.latest,
    this.semanticTag = SourceSemanticTag.all,
  });

  /// 非空时表示分组模式聚焦该自定义分组；null 表示全部可浏览源
  final String? groupName;

  /// 非空时表示进入「单源精确模式」，直接展示该源原汁原味的站内全部分类
  final String? singleProviderId;

  /// 单源模式下的原生分类 ID（'' 表示最新更新）
  final String nativeCategoryId;

  /// 分组聚合模式下的统一语义大类
  final SourceSemanticCategory semanticCategory;

  /// 分组聚合模式下的统一语义细分标签
  final SourceSemanticTag semanticTag;

  bool get isSingleSourceMode => singleProviderId != null && singleProviderId!.isNotEmpty;

  SourceBrowseSelection copyWith({
    String? groupName,
    bool clearGroupName = false,
    String? singleProviderId,
    bool clearSingleProviderId = false,
    String? nativeCategoryId,
    SourceSemanticCategory? semanticCategory,
    SourceSemanticTag? semanticTag,
  }) {
    return SourceBrowseSelection(
      groupName: clearGroupName ? null : (groupName ?? this.groupName),
      singleProviderId:
          clearSingleProviderId ? null : (singleProviderId ?? this.singleProviderId),
      nativeCategoryId: nativeCategoryId ?? this.nativeCategoryId,
      semanticCategory: semanticCategory ?? this.semanticCategory,
      semanticTag: semanticTag ?? this.semanticTag,
    );
  }
}

class SourceBrowseSelectionNotifier extends Notifier<SourceBrowseSelection> {
  @override
  SourceBrowseSelection build() => const SourceBrowseSelection();

  /// 切换为分组聚合模式（groupName == null 表示全部可浏览源）
  void selectGroup(String? groupName) {
    state = state.copyWith(
      groupName: groupName,
      clearGroupName: groupName == null,
      clearSingleProviderId: true,
    );
  }

  /// 切换为单源原生分类直览模式
  void selectSingleProvider(String providerId) {
    state = state.copyWith(
      singleProviderId: providerId,
      nativeCategoryId: '',
    );
  }

  void setNativeCategory(String categoryId) {
    state = state.copyWith(nativeCategoryId: categoryId);
  }

  void setSemanticCategory(SourceSemanticCategory category) {
    state = state.copyWith(semanticCategory: category);
  }

  void setSemanticTag(SourceSemanticTag tag) {
    state = state.copyWith(semanticTag: tag);
  }
}

final sourceBrowseSelectionProvider =
    NotifierProvider<SourceBrowseSelectionNotifier, SourceBrowseSelection>(
  SourceBrowseSelectionNotifier.new,
);

/// 获取指定单个可浏览播放源的原生分类列表
final singleSourceCategoriesProvider =
    FutureProvider.family<List<ProviderCategory>, String>((ref, providerId) async {
  final sources = ref.watch(browsableSourcesProvider);
  final service = ref.watch(sourceBrowserServiceProvider);
  for (final s in sources) {
    if (s.provider.id == providerId) {
      return service.getCategories(s.provider);
    }
  }
  return const <ProviderCategory>[];
});

/// 片源直览分页结果状态
class SourceBrowseFeedState {
  const SourceBrowseFeedState({
    required this.entries,
    this.page = 1,
    this.hasMore = false,
    this.loadingMore = false,
    this.activeSourceCount = 0,
    this.noticeMessage,
  });

  final List<SourceBrowseEntry> entries;
  final int page;
  final bool hasMore;
  final bool loadingMore;
  final int activeSourceCount;
  final String? noticeMessage;

  SourceBrowseFeedState copyWith({
    List<SourceBrowseEntry>? entries,
    int? page,
    bool? hasMore,
    bool? loadingMore,
    int? activeSourceCount,
    String? noticeMessage,
  }) {
    return SourceBrowseFeedState(
      entries: entries ?? this.entries,
      page: page ?? this.page,
      hasMore: hasMore ?? this.hasMore,
      loadingMore: loadingMore ?? this.loadingMore,
      activeSourceCount: activeSourceCount ?? this.activeSourceCount,
      noticeMessage: noticeMessage ?? this.noticeMessage,
    );
  }
}

/// 片源直览分页数据流（自动响应源切换、分组切换与分类切换）
class SourceBrowseFeedNotifier extends AsyncNotifier<SourceBrowseFeedState> {
  @override
  Future<SourceBrowseFeedState> build() async {
    final selection = ref.watch(sourceBrowseSelectionProvider);
    final sources = ref.watch(browsableSourcesProvider);
    final service = ref.watch(sourceBrowserServiceProvider);

    final res = await _fetchPage(
      selection: selection,
      sources: sources,
      service: service,
      page: 1,
    );
    return SourceBrowseFeedState(
      entries: res.entries,
      page: res.page,
      hasMore: res.hasMore,
      activeSourceCount: res.activeSourceCount,
      noticeMessage: res.noticeMessage,
    );
  }

  Future<void> loadMore() async {
    final current = state.asData?.value;
    if (current == null || !current.hasMore || current.loadingMore) return;

    state = AsyncData<SourceBrowseFeedState>(current.copyWith(loadingMore: true));
    try {
      final selection = ref.read(sourceBrowseSelectionProvider);
      final sources = ref.read(browsableSourcesProvider);
      final service = ref.read(sourceBrowserServiceProvider);
      final nextPage = current.page + 1;
      final res = await _fetchPage(
        selection: selection,
        sources: sources,
        service: service,
        page: nextPage,
      );

      final seen = current.entries.map((e) => e.mediaItem.uid).toSet();
      final appended = <SourceBrowseEntry>[
        ...current.entries,
        ...res.entries.where((e) => seen.add(e.mediaItem.uid)),
      ];
      state = AsyncData<SourceBrowseFeedState>(
        current.copyWith(
          entries: appended,
          page: nextPage,
          hasMore: res.hasMore,
          loadingMore: false,
        ),
      );
    } catch (_) {
      state = AsyncData<SourceBrowseFeedState>(current.copyWith(loadingMore: false));
    }
  }

  Future<SourceBrowseResult> _fetchPage({
    required SourceBrowseSelection selection,
    required List<BrowsableSourceInfo> sources,
    required SourceBrowserService service,
    required int page,
  }) async {
    if (sources.isEmpty) {
      return const SourceBrowseResult(
        entries: <SourceBrowseEntry>[],
        noticeMessage: '当前暂无支持分类直览的已启用播放源，请前往「插件」启用 CMS / T4 / JS 源。',
      );
    }

    if (selection.isSingleSourceMode) {
      for (final s in sources) {
        if (s.provider.id == selection.singleProviderId) {
          return service.browseSingleSource(
            provider: s.provider,
            categoryId: selection.nativeCategoryId,
            page: page,
          );
        }
      }
    }

    final scoped = selection.groupName == null
        ? sources.map((s) => s.provider).toList()
        : sources
            .where((s) => s.groups.contains(selection.groupName))
            .map((s) => s.provider)
            .toList();

    return service.browseGroup(
      providers: scoped,
      category: selection.semanticCategory,
      tag: selection.semanticTag,
      page: page,
    );
  }
}

final sourceBrowseFeedProvider =
    AsyncNotifierProvider<SourceBrowseFeedNotifier, SourceBrowseFeedState>(
  SourceBrowseFeedNotifier.new,
);
