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

/// 发现页国家 / 地区筛选（对应 TMDB ISO 3166-1 `with_origin_country`）
enum CatalogRegion {
  all('', '全部地区'),
  cn('CN', '中国大陆'),
  hk('HK', '中国香港'),
  tw('TW', '中国台湾'),
  us('US', '美国'),
  jp('JP', '日本'),
  kr('KR', '韩国'),
  gb('GB', '英国'),
  fr('FR', '法国'),
  th('TH', '泰国'),
  de('DE', '德国'),
  inCountry('IN', '印度');

  const CatalogRegion(this.code, this.label);

  final String code;
  final String label;
}

/// 发现页题材类型筛选（精确区分 TMDB 电影与剧集官方 Genre ID）
enum CatalogGenre {
  all('', '全部类型', movieId: '', tvId: ''),
  comedy('comedy', '喜剧', movieId: '35', tvId: '35'),
  drama('drama', '剧情', movieId: '18', tvId: '18'),
  action('action', '动作冒险', movieId: '28', tvId: '10759'),
  scifi('scifi', '科幻奇幻', movieId: '878|14', tvId: '10765'),
  mystery('mystery', '悬疑', movieId: '9648', tvId: '9648'),
  crime('crime', '犯罪', movieId: '80', tvId: '80'),
  thriller('thriller', '惊悚恐怖', movieId: '53|27', tvId: '9648'),
  romance('romance', '爱情', movieId: '10749', tvId: '18'),
  family('family', '家庭', movieId: '10751', tvId: '10751'),
  documentary('documentary', '纪录片', movieId: '99', tvId: '99'),
  war('war', '战争历史', movieId: '10752|36', tvId: '10768'),
  animation('animation', '动画', movieId: '16', tvId: '16');

  const CatalogGenre(
    this.code,
    this.label, {
    required this.movieId,
    required this.tvId,
  });

  final String code;
  final String label;
  final String movieId;
  final String tvId;
}

/// 聚合列表筛选条件
class CatalogFilter {
  const CatalogFilter({
    this.category = MediaCategory.all,
    this.sortBy = CatalogSortBy.popular,
    this.year = '',
    this.region = CatalogRegion.all,
    this.genre = CatalogGenre.all,
    this.page = 1,
  });

  final MediaCategory category;
  final CatalogSortBy sortBy;

  /// 年份或年代代码：如 `''`、`2026`、`2010s`、`classic`
  final String year;
  final CatalogRegion region;
  final CatalogGenre genre;
  final int page;

  bool get hasSubFilters =>
      region != CatalogRegion.all ||
      genre != CatalogGenre.all ||
      year.isNotEmpty ||
      sortBy != CatalogSortBy.popular;

  CatalogFilter copyWith({
    MediaCategory? category,
    CatalogSortBy? sortBy,
    String? year,
    CatalogRegion? region,
    CatalogGenre? genre,
    int? page,
  }) {
    return CatalogFilter(
      category: category ?? this.category,
      sortBy: sortBy ?? this.sortBy,
      year: year ?? this.year,
      region: region ?? this.region,
      genre: genre ?? this.genre,
      page: page ?? this.page,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is CatalogFilter &&
        other.category == category &&
        other.sortBy == sortBy &&
        other.year == year &&
        other.region == region &&
        other.genre == genre &&
        other.page == page;
  }

  @override
  int get hashCode => Object.hash(category, sortBy, year, region, genre, page);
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
