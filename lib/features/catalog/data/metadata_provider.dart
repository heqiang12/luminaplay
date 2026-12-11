import '../../../core/models/media_models.dart';

/// 发现页排序方式
enum CatalogSortBy {
  popular('popular', '热门'),
  topRated('top_rated', '高分'),
  newest('newest', '最新');

  const CatalogSortBy(this.code, this.label);

  final String code;
  final String label;
}

/// 聚合列表筛选条件
class CatalogFilter {
  const CatalogFilter({
    this.category = MediaCategory.all,
    this.sortBy = CatalogSortBy.popular,
    this.year = '',
    this.page = 1,
  });

  final MediaCategory category;
  final CatalogSortBy sortBy;
  final String year;
  final int page;

  CatalogFilter copyWith({
    MediaCategory? category,
    CatalogSortBy? sortBy,
    String? year,
    int? page,
  }) {
    return CatalogFilter(
      category: category ?? this.category,
      sortBy: sortBy ?? this.sortBy,
      year: year ?? this.year,
      page: page ?? this.page,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is CatalogFilter &&
        other.category == category &&
        other.sortBy == sortBy &&
        other.year == year &&
        other.page == page;
  }

  @override
  int get hashCode => Object.hash(category, sortBy, year, page);
}

/// 发现页/搜索页聚合结果包
class CatalogPageResult {
  const CatalogPageResult({
    required this.items,
    this.page = 1,
    this.hasMore = false,
    this.noticeMessage,
    this.suggestConfigureTmdb = false,
  });

  final List<MediaItem> items;
  final int page;
  final bool hasMore;
  final String? noticeMessage;
  final bool suggestConfigureTmdb;
}

/// 元数据提供者统一抽象接口（TMDB / Bangumi / 未来可扩展豆瓣榜单代理等）
abstract class MetadataProvider {
  String get providerId;
  Future<CatalogPageResult> discover(CatalogFilter filter);
  Future<List<MediaItem>> search(
    String keyword, {
    MediaCategory category = MediaCategory.all,
    int page = 1,
  });
}
