import 'package:dio/dio.dart';

import '../../../core/models/media_models.dart';
import 'metadata_provider.dart';

/// TMDB v3 全品类影视元数据适配器（支持自定义 API / 图片国内反代地址）
class TmdbMetadataProvider implements MetadataProvider {
  TmdbMetadataProvider({
    required this.dio,
    required String apiKey,
    required String apiBase,
    required String imageBase,
    required String backdropBase,
  })  : _apiKey = apiKey.trim(),
        _apiBase = apiBase.replaceAll(RegExp(r'/+$'), ''),
        _imageBase = imageBase.replaceAll(RegExp(r'/+$'), ''),
        _backdropBase = backdropBase.replaceAll(RegExp(r'/+$'), '');

  final Dio dio;
  final String _apiKey;
  final String _apiBase;
  final String _imageBase;
  final String _backdropBase;

  @override
  String get providerId => 'tmdb';

  bool get isConfigured => _apiKey.isNotEmpty;

  @override
  Future<CatalogPageResult> discover(CatalogFilter filter) async {
    if (!isConfigured) {
      return const CatalogPageResult(
        items: <MediaItem>[],
        suggestConfigureTmdb: true,
      );
    }

    final query = <String, dynamic>{
      'api_key': _apiKey,
      'language': 'zh-CN',
      'page': filter.page,
    };

    String endpoint;
    MediaCategory forcedCategory = filter.category;

    switch (filter.category) {
      case MediaCategory.all:
        endpoint = '/trending/all/week';
      case MediaCategory.movie:
        endpoint = '/discover/movie';
        query['sort_by'] = _mapMovieSort(filter.sortBy);
        if (filter.sortBy == CatalogSortBy.topRated) {
          query['vote_count.gte'] = 200;
        }
        if (filter.year.isNotEmpty) {
          query['primary_release_year'] = filter.year;
        }
      case MediaCategory.tv:
        endpoint = '/discover/tv';
        query['sort_by'] = _mapTvSort(filter.sortBy);
        query['without_genres'] = '16,10764,10767';
        if (filter.sortBy == CatalogSortBy.topRated) {
          query['vote_count.gte'] = 100;
        }
        if (filter.year.isNotEmpty) {
          query['first_air_date_year'] = filter.year;
        }
      case MediaCategory.anime:
        endpoint = '/discover/tv';
        query['sort_by'] = _mapTvSort(filter.sortBy);
        query['with_genres'] = '16';
        if (filter.year.isNotEmpty) {
          query['first_air_date_year'] = filter.year;
        }
      case MediaCategory.variety:
        endpoint = '/discover/tv';
        query['sort_by'] = _mapTvSort(filter.sortBy);
        query['with_genres'] = '10764|10767';
        if (filter.year.isNotEmpty) {
          query['first_air_date_year'] = filter.year;
        }
    }

    final response = await dio.get<dynamic>(
      '$_apiBase$endpoint',
      queryParameters: query,
    );

    if (response.statusCode != 200 || response.data is! Map<String, dynamic>) {
      throw Exception('TMDB 请求失败 (HTTP ${response.statusCode})');
    }

    final map = response.data as Map<String, dynamic>;
    final results = map['results'] as List<dynamic>? ?? const <dynamic>[];
    final totalPages = (map['total_pages'] as num?)?.toInt() ?? 1;

    final items = <MediaItem>[];
    for (final raw in results) {
      if (raw is! Map<String, dynamic>) continue;
      final item = _parseTmdbItem(raw, forcedCategory: forcedCategory);
      if (item != null) items.add(item);
    }

    return CatalogPageResult(
      items: items,
      page: filter.page,
      hasMore: filter.page < totalPages,
    );
  }

  @override
  Future<List<MediaItem>> search(
    String keyword, {
    MediaCategory category = MediaCategory.all,
    int page = 1,
  }) async {
    final trimmed = keyword.trim();
    if (!isConfigured || trimmed.isEmpty) return const <MediaItem>[];

    final endpoint = switch (category) {
      MediaCategory.movie => '/search/movie',
      MediaCategory.tv || MediaCategory.anime || MediaCategory.variety => '/search/tv',
      MediaCategory.all => '/search/multi',
    };

    final response = await dio.get<dynamic>(
      '$_apiBase$endpoint',
      queryParameters: <String, dynamic>{
        'api_key': _apiKey,
        'language': 'zh-CN',
        'query': trimmed,
        'page': page,
      },
    );

    if (response.statusCode != 200 || response.data is! Map<String, dynamic>) {
      return const <MediaItem>[];
    }

    final map = response.data as Map<String, dynamic>;
    final results = map['results'] as List<dynamic>? ?? const <dynamic>[];
    final items = <MediaItem>[];
    for (final raw in results) {
      if (raw is! Map<String, dynamic>) continue;
      if (raw['media_type'] == 'person') continue;
      final item = _parseTmdbItem(raw, forcedCategory: category);
      if (item != null) items.add(item);
    }
    return items;
  }

  String _mapMovieSort(CatalogSortBy sort) => switch (sort) {
        CatalogSortBy.popular => 'popularity.desc',
        CatalogSortBy.topRated => 'vote_average.desc',
        CatalogSortBy.newest => 'primary_release_date.desc',
      };

  String _mapTvSort(CatalogSortBy sort) => switch (sort) {
        CatalogSortBy.popular => 'popularity.desc',
        CatalogSortBy.topRated => 'vote_average.desc',
        CatalogSortBy.newest => 'first_air_date.desc',
      };

  MediaItem? _parseTmdbItem(
    Map<String, dynamic> raw, {
    required MediaCategory forcedCategory,
  }) {
    final id = raw['id'];
    if (id == null) return null;

    final rawMediaType = (raw['media_type'] ?? '').toString();
    final isMovie = rawMediaType == 'movie' ||
        (rawMediaType.isEmpty && forcedCategory == MediaCategory.movie) ||
        (rawMediaType.isEmpty && raw.containsKey('title') && !raw.containsKey('name'));

    final genreIds = (raw['genre_ids'] as List<dynamic>? ?? const <dynamic>[])
        .whereType<num>()
        .map((e) => e.toInt())
        .toSet();

    MediaCategory category;
    if (forcedCategory != MediaCategory.all) {
      category = forcedCategory;
    } else if (isMovie) {
      category = MediaCategory.movie;
    } else if (genreIds.contains(16)) {
      category = MediaCategory.anime;
    } else if (genreIds.contains(10764) || genreIds.contains(10767)) {
      category = MediaCategory.variety;
    } else {
      category = MediaCategory.tv;
    }

    final title = (raw['title'] ?? raw['name'] ?? '').toString().trim();
    if (title.isEmpty) return null;
    final origTitle = (raw['original_title'] ?? raw['original_name'] ?? '').toString().trim();
    final date = (raw['release_date'] ?? raw['first_air_date'] ?? '').toString();
    final year = date.length >= 4 ? date.substring(0, 4) : '';
    final rating = (raw['vote_average'] is num) ? (raw['vote_average'] as num).toDouble() : 0.0;

    final posterPath = (raw['poster_path'] ?? '').toString();
    final backdropPath = (raw['backdrop_path'] ?? '').toString();

    return MediaItem(
      uid: 'tmdb:${isMovie ? 'movie' : 'tv'}:$id',
      category: category,
      title: title,
      originalTitle: origTitle,
      posterUrl: posterPath.isNotEmpty ? '$_imageBase$posterPath' : '',
      backdropUrl: backdropPath.isNotEmpty ? '$_backdropBase$backdropPath' : '',
      year: year,
      rating: double.parse(rating.toStringAsFixed(1)),
      overview: (raw['overview'] ?? '').toString().trim(),
      genres: _mapGenreLabels(genreIds),
      metadataSource: 'TMDB',
    );
  }

  List<String> _mapGenreLabels(Set<int> ids) {
    const map = <int, String>{
      12: '冒险',
      14: '奇幻',
      16: '动画',
      18: '剧情',
      27: '恐怖',
      28: '动作',
      35: '喜剧',
      36: '历史',
      53: '惊悚',
      80: '犯罪',
      878: '科幻',
      9648: '悬疑',
      10749: '爱情',
      10751: '家庭',
      10759: '动作冒险',
      10764: '真人秀',
      10765: '科幻奇幻',
      10767: '脱口秀',
    };
    return ids.map((id) => map[id]).whereType<String>().take(3).toList();
  }
}
