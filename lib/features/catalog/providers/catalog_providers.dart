import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/media_models.dart';
import '../../../core/network/dio_factory.dart';
import '../../../core/providers/storage_providers.dart';
import '../../../core/storage/app_settings.dart';
import '../data/aggregated_catalog_repository.dart';
import '../data/bangumi_metadata_provider.dart';
import '../data/douban_metadata_provider.dart';
import '../data/metadata_provider.dart';
import '../data/tmdb_metadata_provider.dart';

/// 全局 Dio 实例 Provider
final dioProvider = Provider<Dio>((ref) => DioFactory.create());

/// 聚合元数据仓储（自动跟随设置中的 TMDB API Key 与反代镜像变化）
final catalogRepositoryProvider = Provider<AggregatedCatalogRepository>((ref) {
  final dio = ref.watch(dioProvider);
  final settings = ref.watch(appSettingsProvider).asData?.value ?? const AppSettings();

  final tmdb = TmdbMetadataProvider(
    dio: dio,
    apiKey: settings.tmdbApiKey,
    apiBase: settings.tmdbApiBase,
    imageBase: settings.tmdbImageBase,
    backdropBase: settings.tmdbBackdropBase,
  );
  final bangumi = BangumiMetadataProvider(
    dio: dio,
    apiBase: settings.bangumiApiBase,
  );
  final douban = DoubanMetadataProvider(dio: dio);

  return AggregatedCatalogRepository(
    tmdbProvider: tmdb,
    bangumiProvider: bangumi,
    doubanProvider: douban,
    metadataSource: settings.metadataSource,
  );
});

/// 发现页筛选状态
class DiscoverFilterNotifier extends Notifier<CatalogFilter> {
  @override
  CatalogFilter build() => const CatalogFilter();

  void setCategory(MediaCategory category) {
    state = state.copyWith(category: category, page: 1);
  }

  void setSortBy(CatalogSortBy sortBy) {
    state = state.copyWith(sortBy: sortBy, page: 1);
  }

  void setYear(String year) {
    state = state.copyWith(year: year, page: 1);
  }

  void setRegion(CatalogRegion region) {
    state = state.copyWith(region: region, page: 1);
  }

  void setGenre(CatalogGenre genre) {
    state = state.copyWith(genre: genre, page: 1);
  }

  void resetSubFilters() {
    state = CatalogFilter(category: state.category);
  }
}

final discoverFilterProvider = NotifierProvider<DiscoverFilterNotifier, CatalogFilter>(
  DiscoverFilterNotifier.new,
);

/// 发现页多页分页结果状态
class DiscoverFeedState {
  const DiscoverFeedState({
    required this.items,
    this.page = 1,
    this.hasMore = false,
    this.loadingMore = false,
    this.noticeMessage,
    this.suggestConfigureTmdb = false,
  });

  final List<MediaItem> items;
  final int page;
  final bool hasMore;
  final bool loadingMore;
  final String? noticeMessage;
  final bool suggestConfigureTmdb;

  DiscoverFeedState copyWith({
    List<MediaItem>? items,
    int? page,
    bool? hasMore,
    bool? loadingMore,
    String? noticeMessage,
    bool? suggestConfigureTmdb,
  }) {
    return DiscoverFeedState(
      items: items ?? this.items,
      page: page ?? this.page,
      hasMore: hasMore ?? this.hasMore,
      loadingMore: loadingMore ?? this.loadingMore,
      noticeMessage: noticeMessage ?? this.noticeMessage,
      suggestConfigureTmdb: suggestConfigureTmdb ?? this.suggestConfigureTmdb,
    );
  }
}

/// 发现页支持分页追加（无限浏览 + 手动加载下一页）
class DiscoverFeedNotifier extends AsyncNotifier<DiscoverFeedState> {
  @override
  Future<DiscoverFeedState> build() async {
    final filter = ref.watch(discoverFilterProvider);
    final repo = ref.watch(catalogRepositoryProvider);
    final firstPage = await repo.discover(filter.copyWith(page: 1));
    return DiscoverFeedState(
      items: firstPage.items,
      page: firstPage.page,
      hasMore: firstPage.hasMore,
      noticeMessage: firstPage.noticeMessage,
      suggestConfigureTmdb: firstPage.suggestConfigureTmdb,
    );
  }

  Future<void> loadMore() async {
    final current = state.asData?.value;
    if (current == null || !current.hasMore || current.loadingMore) return;

    state = AsyncData<DiscoverFeedState>(current.copyWith(loadingMore: true));
    try {
      final filter = ref.read(discoverFilterProvider);
      final repo = ref.read(catalogRepositoryProvider);
      final nextPage = current.page + 1;
      final res = await repo.discover(filter.copyWith(page: nextPage));

      final seenUids = current.items.map((e) => e.uid).toSet();
      final appended = <MediaItem>[
        ...current.items,
        ...res.items.where((e) => seenUids.add(e.uid)),
      ];
      state = AsyncData<DiscoverFeedState>(
        current.copyWith(
          items: appended,
          page: nextPage,
          hasMore: res.hasMore,
          loadingMore: false,
        ),
      );
    } catch (_) {
      state = AsyncData<DiscoverFeedState>(current.copyWith(loadingMore: false));
    }
  }
}

final discoverFeedProvider = AsyncNotifierProvider<DiscoverFeedNotifier, DiscoverFeedState>(
  DiscoverFeedNotifier.new,
);

/// 搜索关键词与品类状态
class SearchQueryState {
  const SearchQueryState({
    this.keyword = '',
    this.category = MediaCategory.all,
  });

  final String keyword;
  final MediaCategory category;

  SearchQueryState copyWith({String? keyword, MediaCategory? category}) {
    return SearchQueryState(
      keyword: keyword ?? this.keyword,
      category: category ?? this.category,
    );
  }
}

class SearchQueryNotifier extends Notifier<SearchQueryState> {
  @override
  SearchQueryState build() => const SearchQueryState();

  void submit(String keyword) {
    state = state.copyWith(keyword: keyword.trim());
  }

  void setCategory(MediaCategory category) {
    state = state.copyWith(category: category);
  }
}

final searchQueryProvider = NotifierProvider<SearchQueryNotifier, SearchQueryState>(
  SearchQueryNotifier.new,
);

/// 元数据中心搜索结果
final catalogSearchResultsProvider = FutureProvider<List<MediaItem>>((ref) async {
  final query = ref.watch(searchQueryProvider);
  if (query.keyword.isEmpty) return const <MediaItem>[];
  final repo = ref.watch(catalogRepositoryProvider);
  return repo.search(query.keyword, category: query.category);
});
