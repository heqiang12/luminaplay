import 'package:dio/dio.dart';

import '../../../core/models/media_models.dart';
import 'metadata_provider.dart';

/// Bangumi 元数据适配器（免 API Key 开箱可用：支持新番排期、动画 + 三次元剧集检索与完整详情补全）
class BangumiMetadataProvider implements MetadataProvider {
  BangumiMetadataProvider({
    required this.dio,
    required String apiBase,
  }) : _apiBase = apiBase.replaceAll(RegExp(r'/+$'), '');

  final Dio dio;
  final String _apiBase;

  @override
  String get providerId => 'bangumi';

  @override
  Future<CatalogPageResult> discover(CatalogFilter filter) async {
    final response = await dio.get<dynamic>('$_apiBase/calendar');
    if (response.statusCode != 200 || response.data is! List<dynamic>) {
      throw Exception('Bangumi 日历请求失败 (HTTP ${response.statusCode})');
    }

    final days = response.data as List<dynamic>;
    final items = <MediaItem>[];
    final seenIds = <String>{};

    for (final day in days) {
      if (day is! Map<String, dynamic>) continue;
      final weekdayName = (day['weekday'] as Map<String, dynamic>?)?['cn']?.toString() ?? '';
      final list = day['items'] as List<dynamic>? ?? const <dynamic>[];
      for (final raw in list) {
        if (raw is! Map<String, dynamic>) continue;
        final item = _parseSubject(raw, weekdayTag: weekdayName);
        if (item == null || !seenIds.add(item.uid)) continue;
        if (filter.year.isNotEmpty && item.year != filter.year) continue;
        items.add(item);
      }
    }

    if (filter.sortBy == CatalogSortBy.topRated) {
      items.sort((a, b) => b.rating.compareTo(a.rating));
    } else if (filter.sortBy == CatalogSortBy.newest) {
      items.sort((a, b) => b.year.compareTo(a.year));
    }

    return CatalogPageResult(
      items: items,
      page: 1,
      hasMore: false,
    );
  }

  @override
  Future<List<MediaItem>> search(
    String keyword, {
    MediaCategory category = MediaCategory.all,
    int page = 1,
  }) async {
    final trimmed = keyword.trim();
    if (trimmed.isEmpty) return const <MediaItem>[];

    // Bangumi type: 2=动画, 6=三次元(真人剧/电影/特摄)
    final subjectTypes = switch (category) {
      MediaCategory.anime => <int>[2],
      MediaCategory.tv || MediaCategory.movie || MediaCategory.variety => <int>[6],
      MediaCategory.all => <int>[2, 6],
    };

    final response = await dio.post<dynamic>(
      '$_apiBase/v0/search/subjects',
      queryParameters: <String, dynamic>{
        'limit': 20,
        'offset': (page - 1) * 20,
      },
      data: <String, dynamic>{
        'keyword': trimmed,
        'filter': <String, dynamic>{
          'type': subjectTypes,
        },
      },
    );

    if (response.statusCode != 200 || response.data is! Map<String, dynamic>) {
      return const <MediaItem>[];
    }

    final data = response.data as Map<String, dynamic>;
    final list = data['data'] as List<dynamic>? ?? const <dynamic>[];
    final results = <MediaItem>[];
    for (final raw in list) {
      if (raw is! Map<String, dynamic>) continue;
      final item = _parseV0Subject(raw);
      if (item != null) results.add(item);
    }
    return results;
  }

  /// 按 Bangumi 条目 ID 补全完整中文简介、总集数与标签（解决 /calendar 无简介问题）
  Future<MediaItem?> fetchSubjectDetail(int subjectId) async {
    final response = await dio.get<dynamic>('$_apiBase/v0/subjects/$subjectId');
    if (response.statusCode != 200 || response.data is! Map<String, dynamic>) {
      return null;
    }
    return _parseV0Subject(response.data as Map<String, dynamic>);
  }

  MediaItem? _parseSubject(Map<String, dynamic> raw, {String weekdayTag = ''}) {
    final id = raw['id'];
    if (id == null) return null;
    final nameCn = (raw['name_cn'] ?? '').toString().trim();
    final nameOrig = (raw['name'] ?? '').toString().trim();
    final title = nameCn.isNotEmpty ? nameCn : nameOrig;
    if (title.isEmpty) return null;

    final images = raw['images'] as Map<String, dynamic>?;
    final poster = (images?['large'] ?? images?['common'] ?? images?['medium'] ?? '')
        .toString()
        .replaceFirst(RegExp(r'^http://'), 'https://');
    final ratingMap = raw['rating'] as Map<String, dynamic>?;
    final score = (ratingMap?['score'] is num) ? (ratingMap!['score'] as num).toDouble() : 0.0;
    final airDate = (raw['air_date'] ?? '').toString();
    final year = airDate.length >= 4 ? airDate.substring(0, 4) : '';

    return MediaItem(
      uid: 'bgm:$id',
      category: MediaCategory.anime,
      title: title,
      originalTitle: nameOrig,
      posterUrl: poster,
      backdropUrl: poster,
      year: year,
      rating: score,
      overview: (raw['summary'] ?? '').toString().trim(),
      genres: weekdayTag.isNotEmpty ? <String>['动画', weekdayTag] : const <String>['动画'],
      totalEpisodes: raw['eps'] is int ? raw['eps'] as int : null,
      metadataSource: 'Bangumi',
    );
  }

  MediaItem? _parseV0Subject(Map<String, dynamic> raw) {
    final id = raw['id'];
    if (id == null) return null;
    final nameCn = (raw['name_cn'] ?? '').toString().trim();
    final nameOrig = (raw['name'] ?? '').toString().trim();
    final title = nameCn.isNotEmpty ? nameCn : nameOrig;
    if (title.isEmpty) return null;

    final subjectType = raw['type'] is int ? raw['type'] as int : 2;
    final category = subjectType == 6 ? MediaCategory.tv : MediaCategory.anime;

    final images = raw['images'] as Map<String, dynamic>?;
    final poster = (images?['large'] ?? images?['common'] ?? raw['image'] ?? '')
        .toString()
        .replaceFirst(RegExp(r'^http://'), 'https://');
    final score = (raw['score'] is num)
        ? (raw['score'] as num).toDouble()
        : ((raw['rating'] as Map<String, dynamic>?)?['score'] is num
            ? ((raw['rating'] as Map<String, dynamic>)['score'] as num).toDouble()
            : 0.0);
    final date = (raw['date'] ?? '').toString();
    final year = date.length >= 4 ? date.substring(0, 4) : '';

    final metaTags = (raw['meta_tags'] as List<dynamic>? ?? const <dynamic>[])
        .map((e) => e.toString().trim())
        .where((e) => e.isNotEmpty)
        .take(4)
        .toList();

    final eps = raw['total_episodes'] is int
        ? raw['total_episodes'] as int
        : (raw['eps'] is int ? raw['eps'] as int : null);

    return MediaItem(
      uid: 'bgm:$id',
      category: category,
      title: title,
      originalTitle: nameOrig,
      posterUrl: poster,
      backdropUrl: poster,
      year: year,
      rating: score,
      overview: (raw['summary'] ?? '').toString().trim(),
      genres: metaTags.isNotEmpty ? metaTags : <String>[category.label],
      totalEpisodes: eps,
      metadataSource: 'Bangumi',
    );
  }
}
