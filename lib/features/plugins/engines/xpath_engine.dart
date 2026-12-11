import 'package:dio/dio.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:xpath_selector_html_parser/xpath_selector_html_parser.dart';

import '../../../core/models/media_models.dart';
import '../domain/media_provider.dart';
import '../domain/plugin_models.dart';
import 'webview_media_sniffer.dart';

/// 声明式 HTML XPath 规则解析引擎（完整兼容星幕规范与 Kazumi 规则语法，支持纯 HTTP 与无头 WebView 双层流嗅探）
class XPathPluginEngine implements MediaProvider {
  XPathPluginEngine({
    required this.manifest,
    required this.dio,
    this.sniffer,
  });

  final PluginManifest manifest;
  final Dio dio;
  final MediaStreamSniffer? sniffer;

  @override
  String get id => manifest.id;

  @override
  String get name => manifest.name;

  @override
  ProviderKind get kind => ProviderKind.plugin;

  @override
  int get priority => manifest.priority;

  @override
  Future<List<ProviderMediaMatch>> search(String keyword) async {
    final trimmed = keyword.trim();
    final searchUrlTemplate = (manifest.config['searchUrl'] ?? '').toString().trim();
    final searchListXPath = (manifest.config['searchList'] ?? '').toString().trim();
    if (trimmed.isEmpty || searchUrlTemplate.isEmpty || searchListXPath.isEmpty) {
      return const <ProviderMediaMatch>[];
    }

    final searchMethod = (manifest.config['searchMethod'] ?? 'GET').toString().toUpperCase();
    final targetUrl = searchUrlTemplate.replaceAll(
      '@keyword',
      Uri.encodeQueryComponent(trimmed),
    );
    final htmlText = searchMethod == 'POST'
        ? await _postSearchHtml(targetUrl)
        : await _fetchHtml(targetUrl);

    final doc = html_parser.parse(htmlText).documentElement;
    if (doc == null) return const <ProviderMediaMatch>[];

    final xpath = HtmlXPath.node(doc);
    final nodes = xpath.query(searchListXPath).nodes;

    final titleQuery = (manifest.config['searchTitle'] ?? './/a/text()').toString();
    final linkQuery = (manifest.config['searchLink'] ?? './/a/@href').toString();
    final posterQuery = (manifest.config['searchPoster'] ?? './/img/@src').toString();

    final results = <ProviderMediaMatch>[];
    for (final node in nodes) {
      final sub = HtmlXPath.node(node.node);
      final title = _extractText(sub, titleQuery);
      final rawLink = _extractHref(sub, linkQuery);
      final rawPoster = (sub.query(posterQuery).attr ?? '').trim();
      if (title.isEmpty || rawLink.isEmpty) continue;

      final fullLink = _resolveUrl(rawLink);
      final fullPoster = rawPoster.isNotEmpty ? _resolveUrl(rawPoster) : '';

      results.add(
        ProviderMediaMatch(
          providerId: manifest.id,
          providerName: manifest.name,
          providerKind: ProviderKind.plugin,
          itemId: fullLink,
          title: title,
          posterUrl: fullPoster,
        ),
      );
    }

    return results;
  }

  @override
  Future<ProviderMediaMatch> getDetail(ProviderMediaMatch baseMatch) async {
    final chapterRoadsXPath = (manifest.config['chapterRoads'] ?? '').toString().trim();
    if (chapterRoadsXPath.isEmpty) return baseMatch;

    final detailUrl = _resolveUrl(baseMatch.itemId);
    final htmlText = await _fetchHtml(detailUrl);
    final doc = html_parser.parse(htmlText).documentElement;
    if (doc == null) return baseMatch;

    final xpath = HtmlXPath.node(doc);
    final routeNamesXPath = (manifest.config['routeNames'] ?? '').toString().trim();
    final routeNameNodes =
        routeNamesXPath.isNotEmpty ? xpath.query(routeNamesXPath).nodes : const <dynamic>[];
    final roadNodes = xpath.query(chapterRoadsXPath).nodes;

    // 兼容 Kazumi 规范的 chapterResult（直接指向分集 <a> 节点）以及星幕 chapterItems + chapterTitle + chapterLink
    final kazumiChapterResult = (manifest.config['chapterResult'] ?? '').toString().trim();
    final itemsXPath = kazumiChapterResult.isNotEmpty
        ? kazumiChapterResult
        : (manifest.config['chapterItems'] ?? './/a').toString();
    final titleXPath = (manifest.config['chapterTitle'] ?? './text()').toString();
    final linkXPath = (manifest.config['chapterLink'] ?? './@href').toString();

    final routes = <PlayRoute>[];
    for (var i = 0; i < roadNodes.length; i++) {
      final routeName = (i < routeNameNodes.length &&
              (routeNameNodes[i].text?.toString().trim().isNotEmpty ?? false))
          ? routeNameNodes[i].text.toString().trim()
          : '线路${i + 1}';

      final roadXPath = HtmlXPath.node(roadNodes[i].node);
      final itemNodes = roadXPath.query(itemsXPath).nodes;
      final episodes = <EpisodeItem>[];

      var epIndex = 1;
      for (final epNode in itemNodes) {
        final String epTitle;
        final String epLink;

        if (kazumiChapterResult.isNotEmpty) {
          // Kazumi 规则：chapterResult 直接命中 <a> 节点，节点文本为集名，href 为播放链接
          epTitle = (epNode.text ?? '').trim();
          epLink = (epNode.attributes['href'] ?? '').trim();
        } else {
          final sub = HtmlXPath.node(epNode.node);
          epTitle = _extractText(sub, titleXPath);
          epLink = _extractHref(sub, linkXPath);
        }
        if (epLink.isEmpty) continue;

        final resolvedLink = _resolveUrl(epLink);
        episodes.add(
          EpisodeItem(
            index: epIndex,
            id: resolvedLink,
            title: epTitle.isEmpty ? '第$epIndex集' : epTitle,
            playUrl: resolvedLink,
          ),
        );
        epIndex++;
      }

      if (episodes.isNotEmpty) {
        routes.add(PlayRoute(name: routeName, episodes: episodes));
      }
    }

    return ProviderMediaMatch(
      providerId: baseMatch.providerId,
      providerName: baseMatch.providerName,
      providerKind: baseMatch.providerKind,
      itemId: baseMatch.itemId,
      title: baseMatch.title,
      posterUrl: baseMatch.posterUrl,
      remarks: baseMatch.remarks,
      year: baseMatch.year,
      routes: routes,
    );
  }

  @override
  Future<PlayStream> resolvePlayStream(
    EpisodeItem episode, {
    ProviderMediaMatch? match,
  }) async {
    final target = episode.playUrl.isNotEmpty ? episode.playUrl : episode.id;
    if (_looksLikeDirectMediaUrl(target)) {
      return PlayStream(
        url: target,
        headers: manifest.playHeaders,
        title: episode.title,
      );
    }

    final resolvedPageUrl = _resolveUrl(target);

    // 1. 高速路径：先尝试纯 HTTP 拉取播放页源码并按 XPath / 正则提取直链
    try {
      final htmlText = await _fetchHtml(resolvedPageUrl);

      final playXPath = (manifest.config['playUrlXPath'] ?? '').toString().trim();
      if (playXPath.isNotEmpty) {
        final doc = html_parser.parse(htmlText).documentElement;
        if (doc != null) {
          final found = HtmlXPath.node(doc).query(playXPath).attr?.trim() ?? '';
          if (found.isNotEmpty) {
            return PlayStream(
              url: _resolveUrl(found),
              headers: manifest.playHeaders,
              title: episode.title,
            );
          }
        }
      }

      final normalizedHtml = htmlText.replaceAll(r'\/', '/');
      final regexPattern = (manifest.config['playUrlRegex'] ??
              r'''(https?://[^"'\s\\]+\.(?:m3u8|mp4)[^"'\s\\]*)''')
          .toString();
      final matchStream = RegExp(regexPattern, caseSensitive: false).firstMatch(normalizedHtml);
      if (matchStream != null) {
        final rawUrl = (matchStream.groupCount >= 1 ? matchStream.group(1) : matchStream.group(0))!;
        if (MediaUrlMatcher.isCandidateMediaUrl(rawUrl)) {
          return PlayStream(
            url: rawUrl,
            headers: manifest.playHeaders,
            title: episode.title,
          );
        }
      }
    } catch (_) {
      // 纯 HTTP 拉取失败时继续交由无头 WebView 嗅探兜底
    }

    // 2. 无头 WebView 兜底嗅探：针对前端 JS 动态加载 / iframe 嵌套播放器网页
    if (sniffer != null) {
      final sniffed = await sniffer!.sniffMediaStream(
        pageUrl: resolvedPageUrl,
        headers: <String, String>{...manifest.headers, ...manifest.playHeaders},
        title: episode.title,
      );
      if (sniffed != null && sniffed.url.isNotEmpty) {
        return sniffed;
      }
    }

    throw Exception('未能从播放页提取到可播放视频流：$resolvedPageUrl');
  }

  String _extractText(HtmlXPath sub, String query) {
    final result = sub.query(query);
    final byAttr = result.attr?.trim() ?? '';
    if (byAttr.isNotEmpty) return byAttr;
    return (result.node?.text ?? '').trim();
  }

  String _extractHref(HtmlXPath sub, String query) {
    final result = sub.query(query);
    final byAttr = result.attr?.trim() ?? '';
    if (byAttr.isNotEmpty) return byAttr;
    return (result.node?.attributes['href'] ?? '').trim();
  }

  Future<String> _fetchHtml(String url) async {
    final response = await dio.get<String>(
      url,
      options: Options(
        headers: manifest.headers,
        responseType: ResponseType.plain,
      ),
    );
    if (response.statusCode != 200 || response.data == null) {
      throw Exception('XPath 源 ${manifest.name} 请求失败 (HTTP ${response.statusCode})');
    }
    return response.data!;
  }

  Future<String> _postSearchHtml(String urlWithQuery) async {
    final uri = Uri.parse(urlWithQuery);
    final endpoint = uri.replace(queryParameters: const <String, String>{}).toString();
    final response = await dio.post<String>(
      endpoint,
      data: uri.queryParameters,
      options: Options(
        headers: manifest.headers,
        contentType: Headers.formUrlEncodedContentType,
        responseType: ResponseType.plain,
      ),
    );
    if (response.statusCode != 200 || response.data == null) {
      throw Exception('XPath POST 源 ${manifest.name} 请求失败 (HTTP ${response.statusCode})');
    }
    return response.data!;
  }

  bool _looksLikeDirectMediaUrl(String url) {
    final lower = url.toLowerCase();
    return lower.contains('.m3u8') ||
        lower.contains('.mp4') ||
        lower.contains('.mkv') ||
        lower.contains('.flv');
  }

  String _resolveUrl(String raw) {
    if (raw.startsWith('http://') || raw.startsWith('https://')) return raw;
    if (raw.startsWith('//')) return 'https:$raw';
    if (manifest.baseUrl.isEmpty) return raw;
    return Uri.parse(manifest.baseUrl).resolve(raw).toString();
  }
}
