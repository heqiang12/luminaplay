import 'package:dio/dio.dart';

import '../../../core/models/media_models.dart';
import 'metadata_provider.dart';

/// 豆瓣影视公开元数据适配器（国内网络免代理直连、免 API Key，支持多维度筛选、分页与搜索）
class DoubanMetadataProvider implements MetadataProvider {
  DoubanMetadataProvider({
    required this.dio,
    String movieBase = 'https://movie.douban.com',
    String rexxarBase = 'https://m.douban.com/rexxar/api/v2',
  })  : _movieBase = movieBase.replaceAll(RegExp(r'/+$'), ''),
        _rexxarBase = rexxarBase.replaceAll(RegExp(r'/+$'), '');

  final Dio dio;
  final String _movieBase;
  final String _rexxarBase;

  static const int _pageSize = 20;

  static const String _browserUserAgent =
      'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/126.0.0.0 Mobile Safari/537.36';

  static const Map<String, String> _exploreHeaders = <String, String>{
    'User-Agent': _browserUserAgent,
    'Referer': 'https://movie.douban.com/explore',
    'Accept': 'application/json, text/plain, */*',
  };

  static const Map<String, String> _rexxarHeaders = <String, String>{
    'User-Agent': _browserUserAgent,
    'Referer': 'https://m.douban.com/movie/',
    'Accept': 'application/json, text/plain, */*',
  };

  @override
  String get providerId => 'douban';

  @override
  Future<CatalogPageResult> discover(CatalogFilter filter) async {
    final start = (filter.page - 1) * _pageSize;
    final query = _buildSearchSubjectsQuery(filter, start: start, limit: _pageSize);

    try {
      final response = await _getWithRetry(
        '$_movieBase/j/new_search_subjects',
        queryParameters: query,
        headers: _exploreHeaders,
      );
      final parsed = _parseNewSearchSubjects(response.data, filter: filter);
      if (parsed.isNotEmpty || filter.page > 1 || filter.hasSubFilters) {
        return CatalogPageResult(
          items: parsed,
          page: filter.page,
          hasMore: parsed.length >= _pageSize,
        );
      }
    } catch (_) {
      // 主接口触发限流或瞬时异常时，第 1 页且无复杂筛选可回退至豆瓣移动热榜接口
      if (filter.page > 1 || filter.hasSubFilters) {
        rethrow;
      }
    }

    return _discoverRexxarFallback(filter);
  }

  /// 构建豆瓣 `/j/new_search_subjects` 筛选参数（纯函数，便于单元测试覆盖）
  static Map<String, dynamic> buildSearchSubjectsQuery(
    CatalogFilter filter, {
    int start = 0,
    int limit = _pageSize,
  }) =>
      _buildSearchSubjectsQuery(filter, start: start, limit: limit);

  static Map<String, dynamic> _buildSearchSubjectsQuery(
    CatalogFilter filter, {
    required int start,
    required int limit,
  }) {
    final tags = <String>[];
    final categoryTag = _mapCategoryTag(filter.category);
    if (categoryTag.isNotEmpty) {
      tags.add(categoryTag);
    }
    final genreTag = _mapGenreTag(filter.genre);
    if (genreTag.isNotEmpty && !tags.contains(genreTag)) {
      tags.add(genreTag);
    }

    final query = <String, dynamic>{
      'sort': _mapSort(filter.sortBy),
      'range': '0,10',
      'tags': tags.join(','),
      'start': start,
      'limit': limit,
    };

    final country = _mapRegionCountry(filter.region);
    if (country.isNotEmpty) {
      query['countries'] = country;
    }

    final yearRange = _mapYearRange(filter.year);
    if (yearRange.isNotEmpty) {
      query['year_range'] = yearRange;
    }

    return query;
  }

  Future<CatalogPageResult> _discoverRexxarFallback(CatalogFilter filter) async {
    final kind = filter.category == MediaCategory.movie ? 'movie' : 'tv';
    final response = await _getWithRetry(
      '$_rexxarBase/subject/recent_hot/$kind',
      queryParameters: <String, dynamic>{
        'start': (filter.page - 1) * _pageSize,
        'limit': _pageSize,
      },
      headers: _rexxarHeaders,
    );

    if (response.statusCode != 200 || response.data is! Map<String, dynamic>) {
      throw Exception('豆瓣榜单请求失败 (HTTP ${response.statusCode})');
    }

    final map = response.data as Map<String, dynamic>;
    final rawItems = map['items'] as List<dynamic>? ?? const <dynamic>[];
    final items = <MediaItem>[];

    for (final raw in rawItems) {
      if (raw is! Map<String, dynamic>) continue;
      final id = (raw['id'] ?? '').toString().trim();
      final title = (raw['title'] ?? '').toString().trim();
      if (id.isEmpty || title.isEmpty) continue;

      final pic = raw['pic'] as Map<String, dynamic>?;
      final poster = _normalizeUrl(
        (pic?['large'] ?? pic?['normal'] ?? '').toString(),
      );
      final ratingMap = raw['rating'] as Map<String, dynamic>?;
      final score = (ratingMap?['value'] is num)
          ? (ratingMap!['value'] as num).toDouble()
          : 0.0;
      final subtitle = (raw['card_subtitle'] ?? '').toString().trim();
      final yearMatch = RegExp(r'(19|20)\d{2}').firstMatch(subtitle);
      final year = yearMatch?.group(0) ?? '';
      final category = filter.category == MediaCategory.all
          ? (kind == 'movie' ? MediaCategory.movie : MediaCategory.tv)
          : filter.category;

      items.add(
        MediaItem(
          uid: 'douban:$id',
          category: category,
          title: title,
          posterUrl: poster,
          backdropUrl: poster,
          year: year,
          rating: score,
          overview: subtitle,
          genres: <String>[category.label],
          metadataSource: '豆瓣',
        ),
      );
    }

    return CatalogPageResult(
      items: items,
      page: filter.page,
      hasMore: items.length >= _pageSize,
    );
  }

  @override
  Future<List<MediaItem>> search(
    String keyword, {
    MediaCategory category = MediaCategory.all,
    int page = 1,
  }) async {
    final trimmed = keyword.trim();
    if (trimmed.isEmpty || page > 1) return const <MediaItem>[];

    final response = await _getWithRetry(
      '$_movieBase/j/subject_suggest',
      queryParameters: <String, dynamic>{'q': trimmed},
      headers: _exploreHeaders,
    );

    if (response.statusCode != 200 || response.data is! List<dynamic>) {
      return const <MediaItem>[];
    }

    final list = response.data as List<dynamic>;
    final results = <MediaItem>[];
    for (final raw in list) {
      if (raw is! Map<String, dynamic>) continue;
      final id = (raw['id'] ?? '').toString().trim();
      final title = (raw['title'] ?? '').toString().trim();
      if (id.isEmpty || title.isEmpty) continue;

      final rawType = (raw['type'] ?? '').toString().toLowerCase();
      if (rawType != 'movie' && rawType != 'tv' && rawType.isNotEmpty) {
        // 过滤人物/影人条目
        continue;
      }

      final episode = (raw['episode'] ?? '').toString().trim();
      final resolvedCategory = episode.isNotEmpty
          ? MediaCategory.tv
          : (rawType == 'tv' ? MediaCategory.tv : MediaCategory.movie);

      if (category == MediaCategory.movie && resolvedCategory != MediaCategory.movie) {
        continue;
      }
      if (category == MediaCategory.tv && resolvedCategory != MediaCategory.tv) {
        continue;
      }

      final poster = _normalizeUrl((raw['img'] ?? '').toString());
      final subTitle = (raw['sub_title'] ?? '').toString().trim();
      final year = (raw['year'] ?? '').toString().trim();
      final totalEps = int.tryParse(episode);

      results.add(
        MediaItem(
          uid: 'douban:$id',
          category: resolvedCategory,
          title: title,
          originalTitle: subTitle,
          posterUrl: poster,
          backdropUrl: poster,
          year: year,
          totalEpisodes: totalEps != null && totalEps > 0 ? totalEps : null,
          genres: <String>[resolvedCategory.label],
          metadataSource: '豆瓣',
        ),
      );
    }

    return results;
  }

  Future<Response<dynamic>> _getWithRetry(
    String url, {
    Map<String, dynamic>? queryParameters,
    required Map<String, String> headers,
  }) async {
    DioException? lastError;
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        return await dio.get<dynamic>(
          url,
          queryParameters: queryParameters,
          options: Options(headers: headers),
        );
      } on DioException catch (e) {
        lastError = e;
        final retryable = e.type == DioExceptionType.connectionError ||
            e.type == DioExceptionType.connectionTimeout ||
            e.type == DioExceptionType.unknown;
        if (!retryable || attempt == 1) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
    }
    throw lastError!;
  }

  List<MediaItem> _parseNewSearchSubjects(
    dynamic payload, {
    required CatalogFilter filter,
  }) {
    if (payload is! Map<String, dynamic>) return const <MediaItem>[];
    final list = payload['data'] as List<dynamic>? ?? const <dynamic>[];
    final items = <MediaItem>[];

    final resolvedCategory = filter.category == MediaCategory.all
        ? MediaCategory.movie
        : filter.category;
    final genreLabel = filter.genre != CatalogGenre.all ? filter.genre.label : '';
    final regionLabel = filter.region != CatalogRegion.all ? filter.region.label : '';

    for (final raw in list) {
      if (raw is! Map<String, dynamic>) continue;
      final id = (raw['id'] ?? '').toString().trim();
      final title = (raw['title'] ?? '').toString().trim();
      if (id.isEmpty || title.isEmpty) continue;

      final rate = double.tryParse((raw['rate'] ?? '').toString().trim()) ?? 0.0;
      final poster = _normalizeUrl((raw['cover'] ?? '').toString());
      final directors = _extractStringList(raw['directors']);
      final casts = _extractStringList(raw['casts']);

      final overviewParts = <String>[
        if (directors.isNotEmpty) '导演：${directors.take(2).join(' / ')}',
        if (casts.isNotEmpty) '主演：${casts.take(4).join(' / ')}',
      ];
      final tags = <String>[
        if (filter.category != MediaCategory.all) filter.category.label,
        if (regionLabel.isNotEmpty) regionLabel,
        if (genreLabel.isNotEmpty) genreLabel,
      ];

      final exactYear = RegExp(r'^\d{4}$').hasMatch(filter.year) ? filter.year : '';

      items.add(
        MediaItem(
          uid: 'douban:$id',
          category: resolvedCategory,
          title: title,
          posterUrl: poster,
          backdropUrl: poster,
          year: exactYear,
          rating: rate,
          overview: overviewParts.join(' · '),
          genres: tags.isNotEmpty ? tags : <String>[resolvedCategory.label],
          metadataSource: '豆瓣',
        ),
      );
    }

    return items;
  }

  static List<String> _extractStringList(dynamic raw) {
    if (raw is! List<dynamic>) return const <String>[];
    return raw
        .map((e) => e.toString().trim())
        .where((e) => e.isNotEmpty)
        .toList();
  }

  static String _normalizeUrl(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    return trimmed.replaceFirst(RegExp(r'^http://'), 'https://');
  }

  static String _mapSort(CatalogSortBy sortBy) {
    switch (sortBy) {
      case CatalogSortBy.popular:
        return 'U';
      case CatalogSortBy.topRated:
        return 'S';
      case CatalogSortBy.newest:
        return 'R';
    }
  }

  static String _mapCategoryTag(MediaCategory category) {
    switch (category) {
      case MediaCategory.all:
        return '';
      case MediaCategory.movie:
        return '电影';
      case MediaCategory.tv:
        return '电视剧';
      case MediaCategory.anime:
        return '动漫';
      case MediaCategory.variety:
        return '综艺';
    }
  }

  static String _mapGenreTag(CatalogGenre genre) {
    switch (genre) {
      case CatalogGenre.all:
        return '';
      case CatalogGenre.comedy:
        return '喜剧';
      case CatalogGenre.drama:
        return '剧情';
      case CatalogGenre.action:
        return '动作';
      case CatalogGenre.scifi:
        return '科幻';
      case CatalogGenre.mystery:
        return '悬疑';
      case CatalogGenre.crime:
        return '犯罪';
      case CatalogGenre.thriller:
        return '惊悚';
      case CatalogGenre.romance:
        return '爱情';
      case CatalogGenre.family:
        return '家庭';
      case CatalogGenre.documentary:
        return '纪录片';
      case CatalogGenre.war:
        return '战争';
      case CatalogGenre.animation:
        return '动画';
    }
  }

  static String _mapRegionCountry(CatalogRegion region) {
    switch (region) {
      case CatalogRegion.all:
        return '';
      case CatalogRegion.cn:
        return '中国大陆';
      case CatalogRegion.hk:
        return '中国香港';
      case CatalogRegion.tw:
        return '中国台湾';
      case CatalogRegion.us:
        return '美国';
      case CatalogRegion.jp:
        return '日本';
      case CatalogRegion.kr:
        return '韩国';
      case CatalogRegion.gb:
        return '英国';
      case CatalogRegion.fr:
        return '法国';
      case CatalogRegion.th:
        return '泰国';
      case CatalogRegion.de:
        return '德国';
      case CatalogRegion.inCountry:
        return '印度';
    }
  }

  static String _mapYearRange(String year) {
    final trimmed = year.trim();
    if (trimmed.isEmpty) return '';
    if (trimmed == '2010s') return '2010,2019';
    if (trimmed == 'classic') return '1900,2009';
    if (RegExp(r'^\d{4}$').hasMatch(trimmed)) return '$trimmed,$trimmed';
    return '';
  }
}
