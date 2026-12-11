import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:xml/xml.dart';

import '../../../core/models/media_models.dart';
import '../domain/media_provider.dart';
import '../domain/plugin_models.dart';

/// 标准影视采集 JSON / XML 引擎（兼容苹果 CMS v10 JSON 与 TVBox type=0/1 标准采集源，支持分类直览与翻页）
class CmsJsonPluginEngine implements BrowsableMediaProvider {
  CmsJsonPluginEngine({
    required this.manifest,
    required this.dio,
  });

  final PluginManifest manifest;
  final Dio dio;

  @override
  String get id => manifest.id;

  @override
  String get name => manifest.name;

  @override
  ProviderKind get kind => ProviderKind.plugin;

  @override
  int get priority => manifest.priority;

  @override
  Future<List<ProviderCategory>> fetchCategories() async {
    if (manifest.baseUrl.isEmpty) return const <ProviderCategory>[];
    final url = _buildUrl(manifest.baseUrl, '?ac=list');
    final response = await dio.get<dynamic>(
      url,
      options: Options(headers: manifest.headers),
    );
    if (response.statusCode != 200) {
      throw Exception('CMS 源 ${manifest.name} 获取分类失败 (HTTP ${response.statusCode})');
    }

    final categories = <ProviderCategory>[
      const ProviderCategory(id: '', name: '最新更新'),
    ];
    final seenIds = <String>{''};

    final rawData = response.data;
    if (rawData is String && rawData.trimLeft().startsWith('<')) {
      final doc = XmlDocument.parse(rawData.trimLeft());
      for (final ty in doc.findAllElements('ty')) {
        final cid = (ty.getAttribute('id') ?? '').trim();
        final cname = ty.innerText.trim();
        if (cid.isNotEmpty && cname.isNotEmpty && seenIds.add(cid)) {
          categories.add(ProviderCategory(id: cid, name: cname));
        }
      }
      return categories;
    }

    final data = _decodeJsonBody(rawData);
    final rawClass = data['class'] as List<dynamic>? ?? const <dynamic>[];
    for (final item in rawClass.whereType<Map<dynamic, dynamic>>()) {
      final cid = (item['type_id'] ?? item['id'] ?? '').toString().trim();
      final cname = (item['type_name'] ?? item['name'] ?? '').toString().trim();
      if (cid.isNotEmpty && cname.isNotEmpty && seenIds.add(cid)) {
        categories.add(ProviderCategory(id: cid, name: cname));
      }
    }
    return categories;
  }

  @override
  Future<ProviderBrowsePage> browseCategory({
    String categoryId = '',
    int page = 1,
  }) async {
    if (manifest.baseUrl.isEmpty) {
      return ProviderBrowsePage(items: const <ProviderMediaMatch>[], page: page);
    }

    final query = StringBuffer('?ac=detail&pg=$page');
    if (categoryId.trim().isNotEmpty) {
      query.write('&t=${Uri.encodeQueryComponent(categoryId.trim())}');
    }
    final url = _buildUrl(manifest.baseUrl, query.toString());
    final response = await dio.get<dynamic>(
      url,
      options: Options(headers: manifest.headers),
    );
    if (response.statusCode != 200) {
      throw Exception('CMS 源 ${manifest.name} 拉取片单失败 (HTTP ${response.statusCode})');
    }

    final rawData = response.data;
    final items = _parseResponseToMatches(rawData);
    var pageCount = page;

    if (rawData is String && rawData.trimLeft().startsWith('<')) {
      try {
        final doc = XmlDocument.parse(rawData.trimLeft());
        final listEl = doc.findAllElements('list').firstOrNull;
        pageCount = int.tryParse(listEl?.getAttribute('pagecount') ?? '') ??
            (items.length >= 10 ? page + 1 : page);
      } catch (_) {}
    } else {
      final data = _decodeJsonBody(rawData);
      pageCount = (data['pagecount'] is num)
          ? (data['pagecount'] as num).toInt()
          : int.tryParse(data['pagecount']?.toString() ?? '') ??
              (items.length >= 10 ? page + 1 : page);
    }

    return ProviderBrowsePage(
      items: items,
      page: page,
      hasMore: page < pageCount && items.isNotEmpty,
    );
  }

  @override
  Future<List<ProviderMediaMatch>> search(String keyword) async {
    final trimmed = keyword.trim();
    if (trimmed.isEmpty || manifest.baseUrl.isEmpty) {
      return const <ProviderMediaMatch>[];
    }

    final searchPath = (manifest.config['searchPath'] ?? '?ac=detail&wd=@keyword').toString();
    final url = _buildUrl(
      manifest.baseUrl,
      searchPath.replaceAll('@keyword', Uri.encodeQueryComponent(trimmed)),
    );

    final response = await dio.get<dynamic>(
      url,
      options: Options(headers: manifest.headers),
    );
    if (response.statusCode != 200) {
      throw Exception('CMS 源 ${manifest.name} 请求失败 (HTTP ${response.statusCode})');
    }

    return _parseResponseToMatches(response.data);
  }

  @override
  Future<ProviderMediaMatch> getDetail(ProviderMediaMatch baseMatch) async {
    if (baseMatch.routes.isNotEmpty) return baseMatch;

    final detailPath = (manifest.config['detailPath'] ?? '?ac=detail&ids=@id').toString();
    final url = _buildUrl(
      manifest.baseUrl,
      detailPath.replaceAll('@id', Uri.encodeQueryComponent(baseMatch.itemId)),
    );

    final response = await dio.get<dynamic>(
      url,
      options: Options(headers: manifest.headers),
    );
    if (response.statusCode != 200) {
      return baseMatch;
    }

    final matches = _parseResponseToMatches(response.data);
    return matches.isNotEmpty ? matches.first : baseMatch;
  }

  @override
  Future<PlayStream> resolvePlayStream(
    EpisodeItem episode, {
    ProviderMediaMatch? match,
  }) async {
    final playUrl = episode.playUrl.isNotEmpty ? episode.playUrl : episode.id;
    if (playUrl.trim().isEmpty) {
      throw Exception('剧集「${episode.title}」缺少有效播放地址');
    }
    return PlayStream(
      url: playUrl.trim(),
      headers: manifest.playHeaders,
      title: episode.title,
      quality: episode.quality,
    );
  }

  List<ProviderMediaMatch> _parseResponseToMatches(dynamic rawData) {
    if (rawData is String) {
      final trimmed = rawData.trimLeft();
      if (trimmed.startsWith('<')) {
        return _parseXmlBody(trimmed);
      }
    }
    final data = _decodeJsonBody(rawData);
    final list = data['list'] as List<dynamic>? ?? const <dynamic>[];
    return list
        .whereType<Map<String, dynamic>>()
        .map(_parseVodItem)
        .whereType<ProviderMediaMatch>()
        .toList();
  }

  /// 解析标准 CMS XML (TVBox type=0)
  List<ProviderMediaMatch> _parseXmlBody(String xmlText) {
    final doc = XmlDocument.parse(xmlText);
    final videos = doc.findAllElements('video');
    final matches = <ProviderMediaMatch>[];

    for (final v in videos) {
      final vodId = v.getElement('id')?.innerText.trim() ?? '';
      final vodName = v.getElement('name')?.innerText.trim() ?? '';
      if (vodId.isEmpty || vodName.isEmpty) continue;

      final pic = v.getElement('pic')?.innerText.trim() ?? '';
      final note = v.getElement('note')?.innerText.trim() ?? '';
      final year = v.getElement('year')?.innerText.trim() ?? '';

      final ddNodes = v.findAllElements('dd');
      final fromParts = <String>[];
      final urlParts = <String>[];
      for (final dd in ddNodes) {
        final flag = dd.getAttribute('flag')?.trim() ?? '默认线路';
        final body = dd.innerText.trim();
        if (body.isNotEmpty) {
          fromParts.add(flag);
          urlParts.add(body);
        }
      }

      matches.add(
        ProviderMediaMatch(
          providerId: manifest.id,
          providerName: manifest.name,
          providerKind: ProviderKind.plugin,
          itemId: vodId,
          title: vodName,
          posterUrl: pic,
          remarks: note,
          year: year,
          routes: _parsePlayRoutes(
            playFrom: fromParts.join(r'$$$'),
            playUrl: urlParts.join(r'$$$'),
          ),
        ),
      );
    }
    return matches;
  }

  ProviderMediaMatch? _parseVodItem(Map<String, dynamic> vod) {
    final vodId = (vod['vod_id'] ?? '').toString().trim();
    final vodName = (vod['vod_name'] ?? '').toString().trim();
    if (vodId.isEmpty || vodName.isEmpty) return null;

    final routes = _parsePlayRoutes(
      playFrom: (vod['vod_play_from'] ?? '').toString(),
      playUrl: (vod['vod_play_url'] ?? '').toString(),
    );

    return ProviderMediaMatch(
      providerId: manifest.id,
      providerName: manifest.name,
      providerKind: ProviderKind.plugin,
      itemId: vodId,
      title: vodName,
      posterUrl: (vod['vod_pic'] ?? '').toString().trim(),
      remarks: (vod['vod_remarks'] ?? '').toString().trim(),
      year: (vod['vod_year'] ?? '').toString().trim(),
      routes: routes,
    );
  }

  List<PlayRoute> _parsePlayRoutes({
    required String playFrom,
    required String playUrl,
  }) {
    if (playUrl.trim().isEmpty) return const <PlayRoute>[];

    final routeNames = playFrom.split(r'$$$');
    final routeBodies = playUrl.split(r'$$$');
    final preferred = (manifest.config['preferredRoutes'] as List<dynamic>? ?? const <dynamic>[])
        .map((e) => e.toString().toLowerCase())
        .toList();

    final routes = <PlayRoute>[];
    for (var i = 0; i < routeBodies.length; i++) {
      final rawName = i < routeNames.length && routeNames[i].trim().isNotEmpty
          ? routeNames[i].trim()
          : '线路${i + 1}';
      final body = routeBodies[i].trim();
      if (body.isEmpty) continue;

      final epSegments = body.split('#');
      final episodes = <EpisodeItem>[];
      var epIndex = 1;
      for (final seg in epSegments) {
        final trimmed = seg.trim();
        if (trimmed.isEmpty) continue;
        final parts = trimmed.split(r'$');
        final epTitle = parts.length >= 2 && parts[0].trim().isNotEmpty
            ? parts[0].trim()
            : '第$epIndex集';
        final epUrl = parts.length >= 2 ? parts.sublist(1).join(r'$').trim() : parts[0].trim();
        if (epUrl.isEmpty) continue;

        episodes.add(
          EpisodeItem(
            index: epIndex,
            id: '$rawName:$epIndex:$epUrl',
            title: epTitle,
            playUrl: epUrl,
          ),
        );
        epIndex++;
      }

      if (episodes.isNotEmpty) {
        routes.add(PlayRoute(name: rawName, episodes: episodes));
      }
    }

    if (preferred.isNotEmpty && routes.length > 1) {
      int routeRank(PlayRoute r) {
        final lowerName = r.name.toLowerCase();
        final sampleUrl = r.episodes.first.playUrl.toLowerCase();
        for (var i = 0; i < preferred.length; i++) {
          if (lowerName.contains(preferred[i]) || sampleUrl.contains(preferred[i])) {
            return i;
          }
        }
        return preferred.length + 1;
      }

      routes.sort((a, b) => routeRank(a).compareTo(routeRank(b)));
    }

    return routes;
  }

  Map<String, dynamic> _decodeJsonBody(dynamic data) {
    if (data is Map<String, dynamic>) return data;
    if (data is String) {
      final decoded = jsonDecode(data);
      if (decoded is Map<String, dynamic>) return decoded;
    }
    return const <String, dynamic>{};
  }

  String _buildUrl(String base, String relativeOrQuery) {
    if (relativeOrQuery.startsWith('http://') || relativeOrQuery.startsWith('https://')) {
      return relativeOrQuery;
    }
    if (relativeOrQuery.startsWith('?')) {
      final cleanBase = base.endsWith('?') ? base.substring(0, base.length - 1) : base;
      return '$cleanBase$relativeOrQuery';
    }
    return Uri.parse(base).resolve(relativeOrQuery).toString();
  }
}
