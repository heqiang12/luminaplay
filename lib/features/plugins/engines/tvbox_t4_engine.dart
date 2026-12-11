import 'dart:convert';

import 'package:dio/dio.dart';

import '../../../core/models/media_models.dart';
import '../domain/media_provider.dart';
import '../domain/plugin_models.dart';
import 'js_rule_engine.dart';
import 'webview_media_sniffer.dart';

/// TVBox type=4 远程 HTTP JSON API 引擎（Windows + Android 双端通用）
/// 兼容标准 T4 / Hippy / CatVod / DrpyS 远程爬虫接口：
/// - 搜索：GET {baseUrl}?wd={keyword}&quick=false&pg=1(&ext=...)
/// - 详情：GET {baseUrl}?ac=detail&ids={vod_id}(&ext=...)
/// - 解析：GET {baseUrl}?play={rawUrl}&flag={flag}(&ext=...)，返回 {url, parse, header}
class TvBoxT4PluginEngine implements BrowsableMediaProvider {
  TvBoxT4PluginEngine({
    required this.manifest,
    required this.dio,
    this.sniffer,
    this.quarkShareExpander,
    this.quarkSharePlayer,
  });

  final PluginManifest manifest;
  final Dio dio;
  final MediaStreamSniffer? sniffer;
  final QuarkShareExpandHook? quarkShareExpander;
  final QuarkSharePlayHook? quarkSharePlayer;

  @override
  String get id => manifest.id;

  @override
  String get name => manifest.name;

  @override
  ProviderKind get kind => ProviderKind.plugin;

  @override
  int get priority => manifest.priority;

  String get _extParam => (manifest.config['ext'] ?? '').toString().trim();

  @override
  Future<List<ProviderCategory>> fetchCategories() async {
    if (manifest.baseUrl.isEmpty) return const <ProviderCategory>[];
    final url = _buildT4Url(<String, String>{
      if (_extParam.isNotEmpty) 'ext': _extParam,
    });
    final response = await dio.get<dynamic>(
      url,
      options: Options(headers: manifest.headers),
    );
    if (response.statusCode != 200) {
      throw Exception('T4 远程源 ${manifest.name} 获取分类失败 (HTTP ${response.statusCode})');
    }

    final data = _decodeJsonMap(response.data);
    final categories = <ProviderCategory>[
      const ProviderCategory(id: '', name: '最新更新'),
    ];
    final seenIds = <String>{''};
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

    final params = <String, String>{
      if (_extParam.isNotEmpty) 'ext': _extParam,
    };
    if (categoryId.trim().isNotEmpty) {
      params['ac'] = 'detail';
      params['t'] = categoryId.trim();
      params['pg'] = '$page';
    } else if (page > 1) {
      params['ac'] = 'detail';
      params['pg'] = '$page';
    }

    final url = _buildT4Url(params);
    final response = await dio.get<dynamic>(
      url,
      options: Options(headers: manifest.headers),
    );
    if (response.statusCode != 200) {
      throw Exception('T4 远程源 ${manifest.name} 拉取片单失败 (HTTP ${response.statusCode})');
    }

    final data = _decodeJsonMap(response.data);
    final list = data['list'] as List<dynamic>? ?? const <dynamic>[];
    final items = list
        .whereType<Map<String, dynamic>>()
        .map(_parseVodItem)
        .whereType<ProviderMediaMatch>()
        .toList();
    final pageCount = (data['pagecount'] is num)
        ? (data['pagecount'] as num).toInt()
        : int.tryParse(data['pagecount']?.toString() ?? '') ??
            (categoryId.trim().isNotEmpty && items.length >= 10 ? page + 1 : page);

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

    final url = _buildT4Url(<String, String>{
      'wd': trimmed,
      'quick': 'false',
      'pg': '1',
      if (_extParam.isNotEmpty) 'ext': _extParam,
    });

    final response = await dio.get<dynamic>(
      url,
      options: Options(headers: manifest.headers),
    );
    if (response.statusCode != 200) {
      throw Exception('T4 远程源 ${manifest.name} 搜索失败 (HTTP ${response.statusCode})');
    }

    final data = _decodeJsonMap(response.data);
    final list = data['list'] as List<dynamic>? ?? const <dynamic>[];
    return list
        .whereType<Map<String, dynamic>>()
        .map(_parseVodItem)
        .whereType<ProviderMediaMatch>()
        .toList();
  }

  @override
  Future<ProviderMediaMatch> getDetail(ProviderMediaMatch baseMatch) async {
    if (baseMatch.routes.isNotEmpty) return baseMatch;
    if (manifest.baseUrl.isEmpty || baseMatch.itemId.isEmpty) return baseMatch;

    final url = _buildT4Url(<String, String>{
      'ac': 'detail',
      'ids': baseMatch.itemId,
      if (_extParam.isNotEmpty) 'ext': _extParam,
    });

    final response = await dio.get<dynamic>(
      url,
      options: Options(headers: manifest.headers),
    );
    if (response.statusCode != 200) {
      return baseMatch;
    }

    final data = _decodeJsonMap(response.data);
    final list = data['list'] as List<dynamic>? ?? const <dynamic>[];
    for (final item in list.whereType<Map<String, dynamic>>()) {
      final parsed = _parseVodItem(item);
      if (parsed != null) return _maybeExpandQuarkRoutes(parsed);
    }
    return baseMatch;
  }

  Future<ProviderMediaMatch> _maybeExpandQuarkRoutes(ProviderMediaMatch match) async {
    final expander = quarkShareExpander;
    if (expander == null || match.routes.isEmpty) return match;
    final nextRoutes = <PlayRoute>[];
    var expandedAny = false;
    for (final route in match.routes) {
      final shareUrls = <String>[];
      final normalEps = <EpisodeItem>[];
      for (final ep in route.episodes) {
        final raw = ep.playUrl.isNotEmpty ? ep.playUrl : ep.id;
        final cleaned = raw.startsWith('push://') ? raw.substring(7).trim() : raw.trim();
        if (cleaned.toLowerCase().contains('pan.quark.cn/s/')) {
          shareUrls.add(cleaned);
        } else {
          normalEps.add(ep);
        }
      }
      if (normalEps.isNotEmpty) {
        nextRoutes.add(PlayRoute(name: route.name, episodes: normalEps));
      }
      for (final share in shareUrls) {
        try {
          final qr = await expander(share);
          if (qr.isNotEmpty) {
            expandedAny = true;
            nextRoutes.addAll(qr);
          }
        } catch (_) {}
      }
    }
    return expandedAny ? match.copyWith(routes: nextRoutes) : match;
  }

  @override
  Future<PlayStream> resolvePlayStream(
    EpisodeItem episode, {
    ProviderMediaMatch? match,
  }) async {
    final rawPlayId = episode.playUrl.isNotEmpty ? episode.playUrl.trim() : episode.id.trim();
    if (rawPlayId.isEmpty) {
      throw Exception('剧集「${episode.title}」缺少有效播放标识');
    }

    if (quarkSharePlayer != null &&
        (rawPlayId.startsWith('quark://') ||
            rawPlayId.toLowerCase().contains('pan.quark.cn/s/'))) {
      final qStream = await quarkSharePlayer!(episode);
      if (qStream != null && qStream.url.isNotEmpty) return qStream;
    }

    // 从 episode.id ("flag::index::raw") 提取线路标识
    final flag = _extractFlag(episode.id);
    final baseHeaders = <String, String>{...manifest.playHeaders};

    if (manifest.baseUrl.isNotEmpty) {
      try {
        final playApiUrl = _buildT4Url(<String, String>{
          'play': rawPlayId,
          if (flag.isNotEmpty) 'flag': flag,
          if (_extParam.isNotEmpty) 'ext': _extParam,
        });

        final response = await dio.get<dynamic>(
          playApiUrl,
          options: Options(headers: manifest.headers),
        );
        if (response.statusCode == 200) {
          final data = _decodeJsonMap(response.data);
          final resolvedUrl = _extractPlayUrl(data['url']);
          final mergedHeaders = <String, String>{
            ...baseHeaders,
            ..._parseHeaderField(data['header'] ?? data['headers']),
          };
          final needParse = data['parse'] == 1 ||
              data['parse'] == true ||
              data['parse']?.toString() == '1';

          if (resolvedUrl.isNotEmpty) {
            if (!needParse && MediaUrlMatcher.isCandidateMediaUrl(resolvedUrl)) {
              return PlayStream(
                url: resolvedUrl,
                headers: mergedHeaders,
                title: episode.title,
                quality: episode.quality,
              );
            }

            // 需要解析或返回的是网页链接 -> 尝试从参数提取内嵌直链或走无头 WebView 嗅探
            final embedded = MediaUrlMatcher.extractEmbeddedMediaUrl(resolvedUrl);
            if (embedded != null) {
              return PlayStream(
                url: embedded,
                headers: mergedHeaders,
                title: episode.title,
                quality: episode.quality,
              );
            }

            if (needParse && sniffer != null) {
              final sniffed = await sniffer!.sniffMediaStream(
                pageUrl: resolvedUrl,
                headers: mergedHeaders,
                title: episode.title,
              );
              if (sniffed != null && sniffed.url.isNotEmpty) {
                return sniffed;
              }
            }

            return PlayStream(
              url: resolvedUrl,
              headers: mergedHeaders,
              title: episode.title,
              quality: episode.quality,
            );
          }
        }
      } catch (_) {
        // 若 T4 远程解析接口不可用，但原地址本身已是直链或可嗅探页，继续走下方兜底
      }
    }

    if (MediaUrlMatcher.isCandidateMediaUrl(rawPlayId)) {
      return PlayStream(
        url: rawPlayId,
        headers: baseHeaders,
        title: episode.title,
        quality: episode.quality,
      );
    }

    if ((rawPlayId.startsWith('http://') || rawPlayId.startsWith('https://')) &&
        sniffer != null) {
      final sniffed = await sniffer!.sniffMediaStream(
        pageUrl: rawPlayId,
        headers: baseHeaders,
        title: episode.title,
      );
      if (sniffed != null && sniffed.url.isNotEmpty) {
        return sniffed;
      }
    }

    throw Exception('T4 远程源「${manifest.name}」未能解析「${episode.title}」的播放地址');
  }

  Uri _parseBaseUri() => Uri.parse(manifest.baseUrl.trim());

  String _buildT4Url(Map<String, String> extraQuery) {
    final base = _parseBaseUri();
    final merged = <String, String>{
      ...base.queryParameters,
      ...extraQuery,
    };
    return base.replace(queryParameters: merged).toString();
  }

  ProviderMediaMatch? _parseVodItem(Map<String, dynamic> vod) {
    final vodId = (vod['vod_id'] ?? vod['id'] ?? '').toString().trim();
    final vodName = (vod['vod_name'] ?? vod['name'] ?? vod['title'] ?? '').toString().trim();
    if (vodId.isEmpty || vodName.isEmpty) return null;

    final routes = parseTvBoxPlayRoutes(
      playFrom: (vod['vod_play_from'] ?? '').toString(),
      playUrl: (vod['vod_play_url'] ?? '').toString(),
    );

    return ProviderMediaMatch(
      providerId: manifest.id,
      providerName: manifest.name,
      providerKind: ProviderKind.plugin,
      itemId: vodId,
      title: vodName,
      posterUrl: (vod['vod_pic'] ?? vod['pic'] ?? '').toString().trim(),
      remarks: (vod['vod_remarks'] ?? vod['remarks'] ?? '').toString().trim(),
      year: (vod['vod_year'] ?? vod['year'] ?? '').toString().trim(),
      routes: routes,
    );
  }

  static String _extractFlag(String episodeId) {
    final idx = episodeId.indexOf('::');
    if (idx <= 0) return '';
    return episodeId.substring(0, idx).trim();
  }

  static String _extractPlayUrl(dynamic rawUrl) {
    if (rawUrl is String) return rawUrl.trim();
    if (rawUrl is List<dynamic>) {
      // 兼容部分 T4 返回 ["标清", "https://...", "高清", "https://..."] 格式
      for (final item in rawUrl) {
        final s = item?.toString().trim() ?? '';
        if (s.startsWith('http://') || s.startsWith('https://')) {
          return s;
        }
      }
    }
    return '';
  }

  static Map<String, String> _parseHeaderField(dynamic rawHeader) {
    if (rawHeader == null) return const <String, String>{};
    if (rawHeader is Map) {
      return rawHeader.map((k, v) => MapEntry<String, String>(k.toString(), v.toString()));
    }
    if (rawHeader is String && rawHeader.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(rawHeader);
        if (decoded is Map) {
          return decoded.map((k, v) => MapEntry<String, String>(k.toString(), v.toString()));
        }
      } catch (_) {}
    }
    return const <String, String>{};
  }

  static Map<String, dynamic> _decodeJsonMap(dynamic data) {
    if (data is Map<String, dynamic>) return data;
    if (data is Map) return Map<String, dynamic>.from(data);
    if (data is String && data.trim().isNotEmpty) {
      final decoded = jsonDecode(data);
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    }
    return const <String, dynamic>{};
  }
}

/// 复用标准 TVBox `vod_play_from` + `vod_play_url`（`$$$` 分线路、`#` 分集、`$` 分标题与播放标识）解析工具
List<PlayRoute> parseTvBoxPlayRoutes({
  required String playFrom,
  required String playUrl,
}) {
  if (playUrl.trim().isEmpty) return const <PlayRoute>[];

  final routeNames = playFrom.split(r'$$$');
  final routeBodies = playUrl.split(r'$$$');
  final routes = <PlayRoute>[];

  for (var i = 0; i < routeBodies.length; i++) {
    final rawName = i < routeNames.length && routeNames[i].trim().isNotEmpty
        ? routeNames[i].trim()
        : '线路${i + 1}';
    final body = routeBodies[i].trim();
    if (body.isEmpty) continue;

    final episodes = <EpisodeItem>[];
    var epIndex = 1;
    for (final seg in body.split('#')) {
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
          id: '$rawName::$epIndex::$epUrl',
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

  return routes;
}
