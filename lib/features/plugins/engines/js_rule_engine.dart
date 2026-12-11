import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:quickjs_engine/quickjs_engine.dart';

import '../../../core/models/media_models.dart';
import '../domain/media_provider.dart';
import '../domain/plugin_models.dart';
import 'aes_cipher.dart';
import 'drpy_selector.dart';
import 'js_runtime_shims.dart';
import 'tvbox_t4_engine.dart';
import 'webview_media_sniffer.dart';

/// 夸克分享链接可选解析钩子（由 QuarkCloudClient 注入，避免引擎间循环依赖）
typedef QuarkShareExpandHook = Future<List<PlayRoute>> Function(String shareUrl);
typedef QuarkSharePlayHook = Future<PlayStream?> Function(EpisodeItem episode);

/// 跨平台 JS 规则引擎（基于内置 QuickJS-NG，Windows + Android 双端本地执行，无需服务器）
/// 原生兼容三大生态：
/// 1. 完整版 DRPY2 规则（内置 14 套社区 `模板` 继承、`模板修改`、`hostJs` 动态域名、`预处理`、`class_parse` 动态分类、`$js.toString`、`CryptoJS`、`withHeaders`）
/// 2. CatVodOpen 猫影视 JS 规则（`export default { init, home, homeVod, category, detail, play, search }` + `req` + `load` cheerio + `CryptoJS` + `_`）
/// 3. 标准 JS 规则脚本（导出 `search(keyword)`、`detail(id)`、`play(flag, id)`、`categories()`、`list(catId, page)` 函数）
class JsRulePluginEngine implements BrowsableMediaProvider {
  JsRulePluginEngine({
    required this.manifest,
    required this.dio,
    this.sniffer,
    this.quarkShareExpander,
    this.quarkSharePlayer,
    this.evalTimeout = const Duration(seconds: 15),
  });

  final PluginManifest manifest;
  final Dio dio;
  final MediaStreamSniffer? sniffer;
  final QuarkShareExpandHook? quarkShareExpander;
  final QuarkSharePlayHook? quarkSharePlayer;
  final Duration evalTimeout;

  String? _cachedScript;
  _ParsedJsMeta? _cachedMeta;
  final Map<String, String> _kvStore = <String, String>{};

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
    final meta = await _ensureLoaded();
    final categories = <ProviderCategory>[
      const ProviderCategory(id: '', name: '最新更新'),
    ];
    final seenIds = <String>{''};

    // 1. CatVodOpen 规范：`home()` -> `{ class: [{ type_id, type_name }] }`
    if (meta.hasCatVodHome) {
      final raw = await _runCatVodCall(meta, 'home', const <dynamic>[]);
      final decoded = _decodeJsonDeep(raw);
      if (decoded is Map && decoded['class'] is List<dynamic>) {
        for (final item in (decoded['class'] as List<dynamic>).whereType<Map<dynamic, dynamic>>()) {
          final cid = (item['type_id'] ?? item['id'] ?? '').toString().trim();
          final cname = (item['type_name'] ?? item['name'] ?? '').toString().trim();
          if (cid.isNotEmpty && cname.isNotEmpty && seenIds.add(cid)) {
            categories.add(ProviderCategory(id: cid, name: cname));
          }
        }
      }
      return categories;
    }

    // 2. 标准 JS 规则导出 `categories()`
    if (meta.hasStandardCategories) {
      final code = '''
${ensureAsyncEntryFunctions(autoAwaitNetworkCalls(meta.normalizedScript))}
return await categories();
''';
      final raw = await _evalJsWithBridge(
        bodyCode: code,
        baseHeaders: <String, String>{...manifest.headers, ...meta.ruleHeaders},
      );
      final decoded = _decodeJsonDynamic(raw);
      if (decoded is List<dynamic>) {
        for (final item in decoded.whereType<Map<dynamic, dynamic>>()) {
          final cid = (item['id'] ?? item['type_id'] ?? '').toString().trim();
          final cname = (item['name'] ?? item['type_name'] ?? '').toString().trim();
          if (cid.isNotEmpty && cname.isNotEmpty && seenIds.add(cid)) {
            categories.add(ProviderCategory(id: cid, name: cname));
          }
        }
      }
      return categories;
    }

    // 3. DRPY2 规则：先取静态 `class_name` + `class_url`，若为空则执行 `class_parse` 动态抓取首页分类
    final rule = meta.drpyRule;
    if (rule != null) {
      final names = (rule['class_name'] ?? '').toString().split('&').map((e) => e.trim()).toList();
      final urls = (rule['class_url'] ?? '').toString().split('&').map((e) => e.trim()).toList();
      final count = names.length < urls.length ? names.length : urls.length;
      for (var i = 0; i < count; i++) {
        if (names[i].isNotEmpty && urls[i].isNotEmpty && seenIds.add(urls[i])) {
          categories.add(ProviderCategory(id: urls[i], name: names[i]));
        }
      }

      final classParse = (rule['class_parse'] ?? '').toString().trim();
      if (categories.length <= 1 && classParse.isNotEmpty && meta.effectiveHost.isNotEmpty) {
        final homeUrl = (rule['homeUrl'] ?? '/').toString().trim();
        final targetUrl = DrpySelector.urljoin(
          meta.effectiveHost,
          homeUrl.isEmpty ? '/' : homeUrl,
        );
        try {
          final html = await _httpRequest(
            targetUrl,
            headers: <String, String>{...manifest.headers, ...meta.ruleHeaders},
          );
          final parsed = _parseDrpyClassParse(html, classParse, meta.effectiveHost);
          for (final cat in parsed) {
            if (seenIds.add(cat.id)) {
              categories.add(cat);
            }
          }
        } catch (_) {
          // 动态分类拉取失败时保留默认「最新更新」
        }
      }
    }
    return categories;
  }

  @override
  Future<ProviderBrowsePage> browseCategory({
    String categoryId = '',
    int page = 1,
  }) async {
    final meta = await _ensureLoaded();
    final mergedHeaders = <String, String>{...manifest.headers, ...meta.ruleHeaders};

    // 1. CatVodOpen 规范
    if (meta.isCatVodModule) {
      if (categoryId.trim().isEmpty && page == 1 && meta.hasCatVodHomeVod) {
        final raw = await _runCatVodCall(meta, 'homeVod', const <dynamic>[]);
        final decoded = _decodeJsonDeep(raw);
        final items = _parseDynamicMatches(decoded, meta.effectiveHost);
        return ProviderBrowsePage(items: items, page: 1, hasMore: false);
      }
      if (meta.hasCatVodCategory) {
        var tid = categoryId.trim();
        if (tid.isEmpty) {
          final cats = await fetchCategories();
          if (cats.length > 1) tid = cats[1].id;
        }
        if (tid.isEmpty) {
          return ProviderBrowsePage(items: const <ProviderMediaMatch>[], page: page);
        }
        final raw = await _runCatVodCall(
          meta,
          'category',
          <dynamic>[tid, '$page', false, const <String, dynamic>{}],
        );
        final decoded = _decodeJsonDeep(raw);
        final items = _parseDynamicMatches(decoded, meta.effectiveHost);
        final pageCount = decoded is Map && decoded['pagecount'] is num
            ? (decoded['pagecount'] as num).toInt()
            : (items.length >= 10 ? page + 1 : page);
        return ProviderBrowsePage(items: items, page: page, hasMore: page < pageCount);
      }
    }

    // 2. 标准 JS 规则导出 `list(catId, page)`
    if (meta.hasStandardList) {
      final code = '''
${ensureAsyncEntryFunctions(autoAwaitNetworkCalls(meta.normalizedScript))}
return await list(${jsonEncode(categoryId)}, $page);
''';
      final raw = await _evalJsWithBridge(bodyCode: code, baseHeaders: mergedHeaders);
      final decoded = _decodeJsonDynamic(raw);
      final items = _parseDynamicMatches(decoded, meta.effectiveHost);
      final hasMore = decoded is Map && decoded['hasMore'] is bool
          ? decoded['hasMore'] as bool
          : items.length >= 10;
      return ProviderBrowsePage(items: items, page: page, hasMore: hasMore);
    }

    // 3. DRPY2 规则：首页 `推荐`（当 categoryId 为空且 page == 1）或 `url` + `一级`
    final rule = meta.drpyRule;
    if (rule != null) {
      final host = meta.effectiveHost;
      final tuijianSpec = (rule['tuijian'] ?? '').toString().trim();
      if (categoryId.trim().isEmpty && page == 1 && tuijianSpec.isNotEmpty && tuijianSpec != '*') {
        final homeUrl = (rule['homeUrl'] ?? '/').toString().trim();
        final targetUrl = DrpySelector.urljoin(host, homeUrl.isEmpty ? '/' : homeUrl);
        try {
          final html = await _httpRequest(targetUrl, headers: mergedHeaders);
          final items = await _parseDrpyListSpec(
            meta: meta,
            spec: tuijianSpec,
            html: html,
            pageUrl: targetUrl,
            host: host,
            mergedHeaders: mergedHeaders,
            isDouble: rule['double'] == true,
          );
          if (items.isNotEmpty) {
            return ProviderBrowsePage(items: items, page: 1, hasMore: false);
          }
        } catch (_) {
          // 推荐解析失败自动回退到分类列表
        }
      }

      final urlTpl = (rule['url'] ?? '').toString().trim();
      final yijiSpec = (rule['yiji'] ?? '').toString().trim();
      if (urlTpl.isEmpty || yijiSpec.isEmpty) {
        return ProviderBrowsePage(items: const <ProviderMediaMatch>[], page: page);
      }

      var effectiveCatId = categoryId.trim();
      if (effectiveCatId.isEmpty) {
        final classUrls = (rule['class_url'] ?? '')
            .toString()
            .split('&')
            .map((e) => e.trim())
            .where((e) => e.isNotEmpty)
            .toList();
        if (classUrls.isNotEmpty) {
          effectiveCatId = classUrls.first;
        } else {
          final cats = await fetchCategories();
          if (cats.length > 1) effectiveCatId = cats[1].id;
        }
      }

      final pageUrl = DrpySelector.urljoin(
        host,
        urlTpl
            .replaceAll('fyclass', Uri.encodeComponent(effectiveCatId))
            .replaceAll('fypage', '$page'),
      );
      final html = await _httpRequest(pageUrl, headers: mergedHeaders);

      final items = await _parseDrpyListSpec(
        meta: meta,
        spec: yijiSpec,
        html: html,
        pageUrl: pageUrl,
        host: host,
        mergedHeaders: mergedHeaders,
        extraVars: 'var MY_CATE = ${jsonEncode(effectiveCatId)};\nvar MY_PAGE = $page;',
      );

      return ProviderBrowsePage(
        items: items,
        page: page,
        hasMore: items.length >= 10,
      );
    }

    return ProviderBrowsePage(items: const <ProviderMediaMatch>[], page: page);
  }

  @override
  Future<List<ProviderMediaMatch>> search(String keyword) async {
    final trimmed = keyword.trim();
    if (trimmed.isEmpty) return const <ProviderMediaMatch>[];

    final meta = await _ensureLoaded();
    if (meta.hasCatVodSearch) {
      final raw = await _runCatVodCall(meta, 'search', <dynamic>[trimmed, false, '1']);
      return _parseDynamicMatches(_decodeJsonDeep(raw), meta.effectiveHost);
    }
    if (meta.hasStandardSearch) {
      return _runStandardSearch(meta, trimmed);
    }
    if (meta.drpyRule != null) {
      return _runDrpySearch(meta, trimmed);
    }
    return const <ProviderMediaMatch>[];
  }

  @override
  Future<ProviderMediaMatch> getDetail(ProviderMediaMatch baseMatch) async {
    if (baseMatch.routes.isNotEmpty) {
      return _maybeExpandQuarkRoutes(baseMatch);
    }

    final meta = await _ensureLoaded();
    ProviderMediaMatch resolved = baseMatch;
    if (meta.hasCatVodDetail) {
      final raw = await _runCatVodCall(meta, 'detail', <dynamic>[baseMatch.itemId]);
      final decoded = _decodeJsonDeep(raw);
      dynamic detailObj = decoded;
      if (decoded is Map && decoded['list'] is List && (decoded['list'] as List).isNotEmpty) {
        detailObj = (decoded['list'] as List).first;
      }
      resolved = _mergeDynamicDetail(baseMatch, detailObj, meta.effectiveHost);
    } else if (meta.hasStandardDetail) {
      resolved = await _runStandardDetail(meta, baseMatch);
    } else if (meta.drpyRule != null) {
      resolved = await _runDrpyDetail(meta, baseMatch);
    }

    return _maybeExpandQuarkRoutes(resolved);
  }

  @override
  Future<PlayStream> resolvePlayStream(
    EpisodeItem episode, {
    ProviderMediaMatch? match,
  }) async {
    // 1. 若剧集已展开为夸克原生文件标识（quark://...），直接走夸克直连播放引擎
    if (quarkSharePlayer != null &&
        (episode.playUrl.startsWith('quark://') ||
            episode.id.startsWith('quark://') ||
            _looksLikeQuarkShareUrl(episode.playUrl))) {
      final quarkStream = await quarkSharePlayer!(episode);
      if (quarkStream != null && quarkStream.url.isNotEmpty) {
        return quarkStream;
      }
    }

    final rawUrl = episode.playUrl.isNotEmpty ? episode.playUrl.trim() : episode.id.trim();
    if (rawUrl.isEmpty) {
      throw Exception('剧集「${episode.title}」缺少播放地址');
    }

    final meta = await _ensureLoaded();
    final flag = _extractFlag(episode.id);
    final host = meta.effectiveHost.isNotEmpty ? meta.effectiveHost : manifest.baseUrl;
    final defaultHeaders = <String, String>{
      ...manifest.playHeaders,
      ...meta.ruleHeaders,
      if (host.isNotEmpty && !manifest.playHeaders.containsKey('Referer'))
        'Referer': host.endsWith('/') ? host : '$host/',
    };

    var candidateUrl = DrpySelector.urljoin(host, rawUrl);
    var mergedHeaders = <String, String>{...defaultHeaders};
    var forceParse = false;

    if (meta.hasCatVodPlay) {
      final raw = await _runCatVodCall(
        meta,
        'play',
        <dynamic>[flag, rawUrl, const <String>[]],
      );
      final result = _parseJsPlayOutput(_decodeJsonDeep(raw));
      if (result != null) {
        if (result.url.isNotEmpty) candidateUrl = result.url;
        mergedHeaders.addAll(result.headers);
        forceParse = result.parse;
      }
    } else if (meta.hasStandardPlay) {
      final result = await _runStandardPlay(meta, flag, candidateUrl);
      if (result != null) {
        if (result.url.isNotEmpty) candidateUrl = result.url;
        mergedHeaders.addAll(result.headers);
        forceParse = result.parse;
      }
    } else if (meta.drpyRule != null && meta.hasDrpyLazy) {
      final result = await _runDrpyLazy(meta, flag, candidateUrl);
      if (result != null) {
        if (result.url.isNotEmpty) candidateUrl = result.url;
        mergedHeaders.addAll(result.headers);
        forceParse = result.parse;
      }
    }

    // 2. 若 JS play/lazy 返回了夸克分享链接，自动交由夸克网盘直连引擎换取原画直链
    if (quarkSharePlayer != null && _looksLikeQuarkShareUrl(candidateUrl)) {
      final quarkStream = await quarkSharePlayer!(
        EpisodeItem(
          index: episode.index,
          id: episode.id,
          title: episode.title,
          playUrl: _stripPushPrefix(candidateUrl),
          season: episode.season,
          quality: episode.quality,
        ),
      );
      if (quarkStream != null && quarkStream.url.isNotEmpty) {
        return quarkStream;
      }
    }

    if (!forceParse && MediaUrlMatcher.isCandidateMediaUrl(candidateUrl)) {
      return PlayStream(
        url: candidateUrl,
        headers: mergedHeaders,
        title: episode.title,
        quality: episode.quality,
      );
    }

    final embedded = MediaUrlMatcher.extractEmbeddedMediaUrl(candidateUrl);
    if (embedded != null) {
      return PlayStream(
        url: embedded,
        headers: mergedHeaders,
        title: episode.title,
        quality: episode.quality,
      );
    }

    // 网页播放器或显式要求解析 -> 自动回退无头 WebView 嗅探
    if (sniffer != null &&
        (candidateUrl.startsWith('http://') || candidateUrl.startsWith('https://'))) {
      final sniffed = await sniffer!.sniffMediaStream(
        pageUrl: candidateUrl,
        headers: mergedHeaders,
        title: episode.title,
      );
      if (sniffed != null && sniffed.url.isNotEmpty) {
        return sniffed;
      }
    }

    return PlayStream(
      url: candidateUrl,
      headers: mergedHeaders,
      title: episode.title,
      quality: episode.quality,
    );
  }

  /// 检查详情页线路中是否包含夸克网盘分享链接；若有，自动递归展开为清晰分集线路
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
        if (_looksLikeQuarkShareUrl(raw)) {
          shareUrls.add(_stripPushPrefix(raw));
        } else {
          normalEps.add(ep);
        }
      }

      if (normalEps.isNotEmpty) {
        nextRoutes.add(PlayRoute(name: route.name, episodes: normalEps));
      }

      for (var i = 0; i < shareUrls.length; i++) {
        try {
          final quarkRoutes = await expander(shareUrls[i]);
          if (quarkRoutes.isNotEmpty) {
            expandedAny = true;
            for (final qr in quarkRoutes) {
              final suffix = shareUrls.length > 1 ? ' #${i + 1}' : '';
              nextRoutes.add(
                PlayRoute(
                  name: '${qr.name}$suffix',
                  episodes: qr.episodes,
                ),
              );
            }
          } else {
            nextRoutes.add(
              PlayRoute(
                name: route.name,
                episodes: <EpisodeItem>[
                  EpisodeItem(
                    index: 1,
                    id: '${route.name}::1::${shareUrls[i]}',
                    title: '夸克网盘分享',
                    playUrl: shareUrls[i],
                  ),
                ],
              ),
            );
          }
        } catch (_) {
          // Cookie 未配置或分享失效时保留原条目，由点击时友好提示
          nextRoutes.add(
            PlayRoute(
              name: route.name,
              episodes: <EpisodeItem>[
                EpisodeItem(
                  index: 1,
                  id: '${route.name}::1::${shareUrls[i]}',
                  title: '夸克分享（需先配置 Cookie）',
                  playUrl: shareUrls[i],
                ),
              ],
            ),
          );
        }
      }
    }

    return expandedAny ? match.copyWith(routes: nextRoutes) : match;
  }

  static bool _looksLikeQuarkShareUrl(String url) {
    final cleaned = _stripPushPrefix(url).toLowerCase();
    return cleaned.contains('pan.quark.cn/s/');
  }

  static String _stripPushPrefix(String url) {
    final trimmed = url.trim();
    if (trimmed.startsWith('push://')) {
      return trimmed.substring(7).trim();
    }
    return trimmed;
  }

  /// 加载本地内联脚本或远程 `.js` 脚本并在 QuickJS-NG 中解析元信息（含模板合并 / hostJs / 预处理 / CatVodOpen 识别）
  Future<_ParsedJsMeta> _ensureLoaded() async {
    if (_cachedMeta != null) return _cachedMeta!;

    var script = _cachedScript ?? (manifest.config['script'] ?? '').toString();
    if (script.trim().isEmpty) {
      final scriptUrl = (manifest.config['scriptUrl'] ?? '').toString().trim();
      if (scriptUrl.isEmpty) {
        throw Exception('JS 规则「${manifest.name}」缺少脚本内容或 scriptUrl');
      }
      final res = await dio.get<String>(
        scriptUrl,
        options: Options(
          responseType: ResponseType.plain,
          headers: manifest.headers,
        ),
      );
      if (res.statusCode != 200 || res.data == null || res.data!.trim().isEmpty) {
        throw Exception('下载远程 JS 规则失败 (HTTP ${res.statusCode})');
      }
      script = res.data!;
      _cachedScript = script;
    }

    final normalized = JsRuntimeShims.normalizeCatVodModuleScript(script);

    final inspectCode = '''
$normalized
var __cv = null;
if (typeof __catvod_module === 'object' && __catvod_module !== null) {
  __cv = __catvod_module;
} else if (typeof __jsEvalReturn === 'function') {
  try { __cv = __jsEvalReturn(); } catch (e) {}
}

var __mergedRule = null;
if (typeof rule === 'object' && rule !== null) {
  rule = __lpApplyDrpyMuban(rule);
  __mergedRule = rule;
}

return {
  isCatVod: __cv !== null,
  hasCatVodInit: __cv !== null && typeof __cv.init === 'function',
  hasCatVodHome: __cv !== null && typeof __cv.home === 'function',
  hasCatVodHomeVod: __cv !== null && typeof __cv.homeVod === 'function',
  hasCatVodCategory: __cv !== null && typeof __cv.category === 'function',
  hasCatVodDetail: __cv !== null && typeof __cv.detail === 'function',
  hasCatVodSearch: __cv !== null && typeof __cv.search === 'function',
  hasCatVodPlay: __cv !== null && typeof __cv.play === 'function',
  hasStandardSearch: typeof search === 'function',
  hasStandardDetail: typeof detail === 'function',
  hasStandardPlay: typeof play === 'function',
  hasStandardCategories: typeof categories === 'function',
  hasStandardList: typeof list === 'function',
  hasDrpyRule: __mergedRule !== null,
  hasDrpyLazy: __mergedRule !== null && (
    typeof __mergedRule.lazy === 'function' ||
    (typeof __mergedRule.lazy === 'string' && __mergedRule.lazy.trim().length > 0)
  ),
  rule: __mergedRule !== null ? {
    title: __mergedRule.title || '',
    host: __mergedRule.host || '',
    hostJs: typeof __mergedRule.hostJs === 'string' ? __mergedRule.hostJs : '',
    homeUrl: __mergedRule.homeUrl || '',
    url: __mergedRule.url || '',
    class_name: __mergedRule.class_name || '',
    class_url: __mergedRule.class_url || '',
    class_parse: __mergedRule.class_parse || '',
    searchUrl: __mergedRule.searchUrl || '',
    headers: __mergedRule.headers || {},
    play_parse: !!__mergedRule.play_parse,
    double: !!__mergedRule.double,
    preprocess: typeof __mergedRule['预处理'] === 'string' ? __mergedRule['预处理'] : '',
    tuijian: __mergedRule['推荐'] !== undefined ? __mergedRule['推荐'] : '',
    yiji: __mergedRule['一级'] !== undefined ? __mergedRule['一级'] : '',
    erji: __mergedRule['二级'] !== undefined ? __mergedRule['二级'] : '',
    sousuo: __mergedRule['搜索'] !== undefined ? __mergedRule['搜索'] : '',
    tab_rename: __mergedRule.tab_rename || {},
    tab_remove: Array.isArray(__mergedRule.tab_remove) ? __mergedRule.tab_remove : [],
    lazyIsString: typeof __mergedRule.lazy === 'string',
    lazyText: typeof __mergedRule.lazy === 'string' ? __mergedRule.lazy : ''
  } : null
};
''';

    final raw = await _evalJsWithBridge(
      bodyCode: inspectCode,
      baseHeaders: manifest.headers,
    );
    final decoded = _decodeJsonDynamic(raw);
    if (decoded is! Map<String, dynamic>) {
      throw Exception('解析 JS 规则「${manifest.name}」元数据失败');
    }

    final ruleMap = decoded['rule'] is Map
        ? Map<String, dynamic>.from(decoded['rule'] as Map)
        : null;
    final rawRuleHeaders = ruleMap?['headers'];
    final ruleHeaders = <String, String>{};
    if (rawRuleHeaders is Map) {
      for (final e in rawRuleHeaders.entries) {
        ruleHeaders[e.key.toString()] = e.value.toString();
      }
    }

    var host = (ruleMap?['host'] ?? manifest.baseUrl).toString().trim();

    // 1. 执行 DRPY2 `hostJs` 动态获取最新可用域名
    final hostJs = (ruleMap?['hostJs'] ?? '').toString().trim();
    if (hostJs.isNotEmpty) {
      try {
        final rawHostJs = hostJs.startsWith('js:') ? hostJs.substring(3) : hostJs;
        final hostCode = '''
var HOST = ${jsonEncode(host)};
var MY_URL = HOST;
var input = HOST;
${autoAwaitNetworkCalls(rawHostJs)}
return typeof HOST === 'string' && HOST.trim() ? HOST.trim() : input;
''';
        final resolvedHostRaw = await _evalJsWithBridge(
          bodyCode: hostCode,
          baseHeaders: <String, String>{...manifest.headers, ...ruleHeaders},
        );
        final resolvedHost = _decodeJsonDynamic(resolvedHostRaw)?.toString().trim() ?? '';
        if (resolvedHost.startsWith('http://') || resolvedHost.startsWith('https://')) {
          host = resolvedHost;
        }
      } catch (_) {
        // hostJs 失败时回退静态 host
      }
    }

    // 2. 执行 DRPY2 `预处理`（如过盾/动态注入 Header/Cookie）
    final preprocess = (ruleMap?['preprocess'] ?? '').toString().trim();
    if (preprocess.isNotEmpty) {
      try {
        final rawPre = preprocess.startsWith('js:') ? preprocess.substring(3) : preprocess;
        final preCode = '''
var HOST = ${jsonEncode(host)};
rule_fetch_params.headers = Object.assign({}, rule_fetch_params.headers, ${jsonEncode(ruleHeaders)});
${autoAwaitNetworkCalls(rawPre)}
return { host: HOST, headers: rule_fetch_params.headers || {} };
''';
        final preRaw = await _evalJsWithBridge(
          bodyCode: preCode,
          baseHeaders: <String, String>{...manifest.headers, ...ruleHeaders},
        );
        final preObj = _decodeJsonDynamic(preRaw);
        if (preObj is Map) {
          final preHost = (preObj['host'] ?? '').toString().trim();
          if (preHost.startsWith('http://') || preHost.startsWith('https://')) {
            host = preHost;
          }
          if (preObj['headers'] is Map) {
            for (final e in (preObj['headers'] as Map).entries) {
              ruleHeaders[e.key.toString()] = e.value.toString();
            }
          }
        }
      } catch (_) {
        // 预处理失败不影响后续主流程
      }
    }

    _cachedMeta = _ParsedJsMeta(
      script: script,
      normalizedScript: normalized,
      isCatVodModule: decoded['isCatVod'] == true,
      hasCatVodInit: decoded['hasCatVodInit'] == true,
      hasCatVodHome: decoded['hasCatVodHome'] == true,
      hasCatVodHomeVod: decoded['hasCatVodHomeVod'] == true,
      hasCatVodCategory: decoded['hasCatVodCategory'] == true,
      hasCatVodDetail: decoded['hasCatVodDetail'] == true,
      hasCatVodSearch: decoded['hasCatVodSearch'] == true,
      hasCatVodPlay: decoded['hasCatVodPlay'] == true,
      hasStandardSearch: decoded['hasStandardSearch'] == true,
      hasStandardDetail: decoded['hasStandardDetail'] == true,
      hasStandardPlay: decoded['hasStandardPlay'] == true,
      hasStandardCategories: decoded['hasStandardCategories'] == true,
      hasStandardList: decoded['hasStandardList'] == true,
      hasDrpyLazy: decoded['hasDrpyLazy'] == true,
      drpyRule: ruleMap,
      effectiveHost: host,
      ruleHeaders: ruleHeaders,
    );
    return _cachedMeta!;
  }

  // ===================== 模式零：CatVodOpen 猫影视 JS 规范 =====================

  Future<String> _runCatVodCall(
    _ParsedJsMeta meta,
    String methodName,
    List<dynamic> args,
  ) async {
    final initSnippet = meta.hasCatVodInit
        ? 'await __cv.init(${jsonEncode(_extParam)});'
        : '';
    final code = '''
${meta.normalizedScript}
var __cv = (typeof __catvod_module === 'object' && __catvod_module !== null)
  ? __catvod_module
  : (typeof __jsEvalReturn === 'function' ? __jsEvalReturn() : null);
if (!__cv || typeof __cv[${jsonEncode(methodName)}] !== 'function') {
  return null;
}
$initSnippet
return await __cv[${jsonEncode(methodName)}].apply(__cv, ${jsonEncode(args)});
''';
    return _evalJsWithBridge(
      bodyCode: code,
      baseHeaders: <String, String>{...manifest.headers, ...meta.ruleHeaders},
    );
  }

  // ===================== 模式一：标准 JS 规则 =====================

  Future<List<ProviderMediaMatch>> _runStandardSearch(
    _ParsedJsMeta meta,
    String keyword,
  ) async {
    final code = '''
${ensureAsyncEntryFunctions(autoAwaitNetworkCalls(meta.normalizedScript))}
const __kw = ${jsonEncode(keyword)};
const __out = await search(__kw);
return __out;
''';
    final raw = await _evalJsWithBridge(
      bodyCode: code,
      baseHeaders: <String, String>{...manifest.headers, ...meta.ruleHeaders},
    );
    return _parseDynamicMatches(_decodeJsonDynamic(raw), meta.effectiveHost);
  }

  Future<ProviderMediaMatch> _runStandardDetail(
    _ParsedJsMeta meta,
    ProviderMediaMatch baseMatch,
  ) async {
    final code = '''
${ensureAsyncEntryFunctions(autoAwaitNetworkCalls(meta.normalizedScript))}
const __id = ${jsonEncode(baseMatch.itemId)};
const __out = await detail(__id);
return __out;
''';
    final raw = await _evalJsWithBridge(
      bodyCode: code,
      baseHeaders: <String, String>{...manifest.headers, ...meta.ruleHeaders},
    );
    return _mergeDynamicDetail(baseMatch, _decodeJsonDynamic(raw), meta.effectiveHost);
  }

  Future<_JsPlayOutput?> _runStandardPlay(
    _ParsedJsMeta meta,
    String flag,
    String playId,
  ) async {
    final code = '''
${ensureAsyncEntryFunctions(autoAwaitNetworkCalls(meta.normalizedScript))}
const __out = await play(${jsonEncode(flag)}, ${jsonEncode(playId)});
return __out;
''';
    final raw = await _evalJsWithBridge(
      bodyCode: code,
      baseHeaders: <String, String>{...manifest.headers, ...meta.ruleHeaders},
    );
    return _parseJsPlayOutput(_decodeJsonDynamic(raw));
  }

  // ===================== 模式二：完整版 DRPY2 规则 =====================

  Future<List<ProviderMediaMatch>> _runDrpySearch(
    _ParsedJsMeta meta,
    String keyword,
  ) async {
    final rule = meta.drpyRule!;
    final host = meta.effectiveHost;
    final rawSearchUrl = (rule['searchUrl'] ?? '').toString().trim();
    if (rawSearchUrl.isEmpty) return const <ProviderMediaMatch>[];

    final reqSpec = _buildDrpyRequestSpec(rawSearchUrl, host, keyword: keyword);
    final mergedHeaders = <String, String>{...manifest.headers, ...meta.ruleHeaders};
    final html = await _httpRequest(
      reqSpec.url,
      method: reqSpec.method,
      body: reqSpec.body,
      headers: mergedHeaders,
    );

    var searchSpec = rule['sousuo'];
    if (searchSpec == null ||
        searchSpec.toString().trim().isEmpty ||
        searchSpec.toString().trim() == '*') {
      searchSpec = rule['yiji'];
    }
    if (searchSpec == null) return const <ProviderMediaMatch>[];
    final specStr = searchSpec.toString().trim();
    if (specStr.isEmpty) return const <ProviderMediaMatch>[];

    return _parseDrpyListSpec(
      meta: meta,
      spec: specStr,
      html: html,
      pageUrl: reqSpec.url,
      host: host,
      mergedHeaders: mergedHeaders,
      extraVars: 'var KEY = ${jsonEncode(keyword)};',
    );
  }

  Future<List<ProviderMediaMatch>> _parseDrpyListSpec({
    required _ParsedJsMeta meta,
    required String spec,
    required String html,
    required String pageUrl,
    required String host,
    required Map<String, String> mergedHeaders,
    String extraVars = '',
    bool isDouble = false,
  }) async {
    if (spec.startsWith('js:')) {
      final jsBody = autoAwaitNetworkCalls(spec.substring(3));
      final code = '''
${meta.normalizedScript}
if (typeof rule === 'object' && rule !== null) rule = __lpApplyDrpyMuban(rule);
var HOST = ${jsonEncode(host)};
var MY_URL = ${jsonEncode(pageUrl)};
var input = MY_URL;
$extraVars
var html = ${jsonEncode(html)};
var d = [];
$jsBody
return typeof __lp_result !== 'undefined' ? __lp_result : d;
''';
      final raw = await _evalJsWithBridge(bodyCode: code, baseHeaders: mergedHeaders);
      return _parseDynamicMatches(_decodeJsonDynamic(raw), host);
    }

    if (spec.startsWith('json:')) {
      return _parseDrpyJsonSearch(html, spec.substring(5), host);
    }

    return _parseDrpySelectorSearch(html, spec, host, isDouble: isDouble);
  }

  Future<ProviderMediaMatch> _runDrpyDetail(
    _ParsedJsMeta meta,
    ProviderMediaMatch baseMatch,
  ) async {
    final rule = meta.drpyRule!;
    final host = meta.effectiveHost;
    final detailUrl = DrpySelector.urljoin(host, baseMatch.itemId);
    final erji = rule['erji'];

    if (erji == null || erji.toString().trim() == '*') {
      return baseMatch.copyWith(
        routes: <PlayRoute>[
          PlayRoute(
            name: '默认线路',
            episodes: <EpisodeItem>[
              EpisodeItem(
                index: 1,
                id: '默认线路::1::$detailUrl',
                title: '正片',
                playUrl: detailUrl,
              ),
            ],
          ),
        ],
      );
    }

    final mergedHeaders = <String, String>{...manifest.headers, ...meta.ruleHeaders};
    final html = await _httpRequest(detailUrl, headers: mergedHeaders);

    // 1. 二级 JS 代码块
    if (erji is String && erji.trim().startsWith('js:')) {
      final jsBody = autoAwaitNetworkCalls(erji.trim().substring(3));
      final code = '''
${meta.normalizedScript}
if (typeof rule === 'object' && rule !== null) rule = __lpApplyDrpyMuban(rule);
var HOST = ${jsonEncode(host)};
var MY_URL = ${jsonEncode(detailUrl)};
var input = MY_URL;
var html = ${jsonEncode(html)};
var VOD = {};
$jsBody
return typeof __lp_result !== 'undefined' ? __lp_result : VOD;
''';
      final raw = await _evalJsWithBridge(bodyCode: code, baseHeaders: mergedHeaders);
      final merged = _mergeDynamicDetail(baseMatch, _decodeJsonDynamic(raw), host);
      return _applyTabTransforms(merged, rule);
    }

    // 2. 二级 DRPY 对象（{ title, img, desc, content, tabs, lists, tab_text, list_text, list_url }）
    if (erji is Map) {
      final map = Map<String, dynamic>.from(erji);
      final tabsRule = (map['tabs'] ?? '').toString().trim();
      final listsRule = (map['lists'] ?? '').toString().trim();
      final tabTextRule = (map['tab_text'] ?? 'body&&Text').toString().trim();
      final listTextRule = (map['list_text'] ?? 'a&&Text').toString().trim();
      final listUrlRule = (map['list_url'] ?? 'a&&href').toString().trim();

      final tabNodes = tabsRule.isNotEmpty ? DrpySelector.pdfa(html, tabsRule) : const <String>[];
      final routes = <PlayRoute>[];

      final routeCount = tabNodes.isNotEmpty ? tabNodes.length : 1;
      for (var i = 0; i < routeCount; i++) {
        final routeName = tabNodes.isNotEmpty
            ? (DrpySelector.pdfh(tabNodes[i], tabTextRule).isNotEmpty
                ? DrpySelector.pdfh(tabNodes[i], tabTextRule)
                : '线路${i + 1}')
            : '默认线路';

        if (listsRule.isEmpty) continue;
        final resolvedListRule = listsRule.replaceAll('#id', '$i');
        final epNodes = DrpySelector.pdfa(html, resolvedListRule);
        final episodes = <EpisodeItem>[];
        var epIndex = 1;
        for (final epHtml in epNodes) {
          final epTitle = DrpySelector.pdfh(epHtml, listTextRule);
          final epUrl = DrpySelector.pd(epHtml, listUrlRule, host);
          if (epUrl.isEmpty) continue;
          episodes.add(
            EpisodeItem(
              index: epIndex,
              id: '$routeName::$epIndex::$epUrl',
              title: epTitle.isNotEmpty ? epTitle : '第$epIndex集',
              playUrl: epUrl,
            ),
          );
          epIndex++;
        }
        if (episodes.isNotEmpty) {
          routes.add(PlayRoute(name: routeName, episodes: episodes));
        }
      }

      if (routes.isNotEmpty) {
        return _applyTabTransforms(baseMatch.copyWith(routes: routes), rule);
      }
    }

    return baseMatch;
  }

  /// 应用 DRPY2 的 `tab_remove` 过滤与 `tab_rename` 重命名
  ProviderMediaMatch _applyTabTransforms(
    ProviderMediaMatch match,
    Map<String, dynamic> rule,
  ) {
    final removeList = (rule['tab_remove'] as List<dynamic>? ?? const <dynamic>[])
        .map((e) => e.toString().trim())
        .where((e) => e.isNotEmpty)
        .toList();
    final renameMap = rule['tab_rename'] is Map
        ? (rule['tab_rename'] as Map).map((k, v) => MapEntry(k.toString(), v.toString()))
        : const <String, String>{};

    if (removeList.isEmpty && renameMap.isEmpty) return match;

    final nextRoutes = <PlayRoute>[];
    for (final r in match.routes) {
      if (removeList.any((drop) => r.name.contains(drop))) continue;
      var nextName = r.name;
      renameMap.forEach((from, to) {
        if (from.isNotEmpty && nextName.contains(from)) {
          nextName = nextName.replaceAll(from, to);
        }
      });
      nextRoutes.add(PlayRoute(name: nextName, episodes: r.episodes));
    }
    return match.copyWith(routes: nextRoutes);
  }

  Future<_JsPlayOutput?> _runDrpyLazy(
    _ParsedJsMeta meta,
    String flag,
    String playUrl,
  ) async {
    final rule = meta.drpyRule!;
    final host = meta.effectiveHost;
    final mergedHeaders = <String, String>{...manifest.headers, ...meta.ruleHeaders};
    final lazyIsString = rule['lazyIsString'] == true;
    final lazyText = (rule['lazyText'] ?? '').toString().trim();

    String code;
    if (lazyIsString) {
      final rawJs = lazyText.startsWith('js:') ? lazyText.substring(3) : lazyText;
      code = '''
${meta.normalizedScript}
if (typeof rule === 'object' && rule !== null) rule = __lpApplyDrpyMuban(rule);
var HOST = ${jsonEncode(host)};
var MY_URL = ${jsonEncode(playUrl)};
var input = MY_URL;
var flag = ${jsonEncode(flag)};
${autoAwaitNetworkCalls(rawJs)}
return typeof __lp_result !== 'undefined' ? __lp_result : input;
''';
    } else {
      code = '''
${ensureAsyncEntryFunctions(autoAwaitNetworkCalls(meta.normalizedScript))}
if (typeof rule === 'object' && rule !== null) rule = __lpApplyDrpyMuban(rule);
var HOST = ${jsonEncode(host)};
var input = ${jsonEncode(playUrl)};
var flag = ${jsonEncode(flag)};
var __out = await rule.lazy.call(rule, input, flag);
return typeof __out !== 'undefined' ? __out : input;
''';
    }

    final raw = await _evalJsWithBridge(bodyCode: code, baseHeaders: mergedHeaders);
    return _parseJsPlayOutput(_decodeJsonDynamic(raw));
  }

  // ===================== DRPY 非 JS 声明式解析 =====================

  /// 解析 DRPY `class_parse`（格式：`列表选择器;名称选择器;链接选择器;可选提取正则`）
  List<ProviderCategory> _parseDrpyClassParse(
    String html,
    String classParse,
    String host,
  ) {
    final parts = classParse.split(';').map((s) => s.trim()).toList();
    if (parts.length < 3) return const <ProviderCategory>[];

    final listSel = parts[0];
    final nameSel = parts[1].isNotEmpty ? parts[1] : 'a&&Text';
    final urlSel = parts[2].isNotEmpty ? parts[2] : 'a&&href';
    final regexStr = parts.length > 3 ? parts[3] : '';
    RegExp? idRegex;
    if (regexStr.isNotEmpty) {
      try {
        idRegex = RegExp(regexStr);
      } catch (_) {}
    }

    final nodes = DrpySelector.pdfa(html, listSel);
    final result = <ProviderCategory>[];
    final seen = <String>{};
    for (final nodeHtml in nodes) {
      final cname = DrpySelector.pdfh(nodeHtml, nameSel).trim();
      var cid = DrpySelector.pdfh(nodeHtml, urlSel).trim();
      if (cname.isEmpty || cid.isEmpty) continue;
      if (idRegex != null) {
        final m = idRegex.firstMatch(cid);
        if (m == null) continue;
        cid = (m.groupCount >= 1 ? m.group(1) : m.group(0))?.trim() ?? '';
      }
      if (cid.isEmpty || !seen.add(cid)) continue;
      result.add(ProviderCategory(id: cid, name: cname));
    }
    return result;
  }

  List<ProviderMediaMatch> _parseDrpySelectorSearch(
    String html,
    String spec,
    String host, {
    bool isDouble = false,
  }) {
    final parts = spec.split(';').map((s) => s.trim()).toList();
    if (parts.isEmpty || parts[0].isEmpty) return const <ProviderMediaMatch>[];

    // 兼容 DRPY `double: true` 的 6 段推荐语法：`外层组;内层项;标题;图;备注;链接`
    List<String> items;
    int offset = 0;
    if (isDouble && parts.length >= 6) {
      final groups = DrpySelector.pdfa(html, parts[0]);
      items = <String>[];
      for (final g in groups) {
        items.addAll(DrpySelector.pdfa(g, parts[1]));
      }
      offset = 1;
    } else {
      items = DrpySelector.pdfa(html, parts[0]);
    }

    final titleSel = parts.length > 1 + offset && parts[1 + offset].isNotEmpty
        ? parts[1 + offset]
        : 'a&&title||a&&Text';
    final imgSel = parts.length > 2 + offset ? parts[2 + offset] : '';
    final descSel = parts.length > 3 + offset ? parts[3 + offset] : '';
    final linkSel = parts.length > 4 + offset && parts[4 + offset].isNotEmpty
        ? parts[4 + offset]
        : 'a&&href';

    final matches = <ProviderMediaMatch>[];
    final seen = <String>{};

    for (final itemHtml in items) {
      final title = DrpySelector.pdfh(itemHtml, titleSel);
      final link = DrpySelector.pd(itemHtml, linkSel, host);
      if (title.isEmpty || link.isEmpty || !seen.add(link)) continue;

      final poster = imgSel.isNotEmpty ? DrpySelector.pd(itemHtml, imgSel, host) : '';
      final remarks = descSel.isNotEmpty ? DrpySelector.pdfh(itemHtml, descSel) : '';

      matches.add(
        ProviderMediaMatch(
          providerId: manifest.id,
          providerName: manifest.name,
          providerKind: ProviderKind.plugin,
          itemId: link,
          title: title,
          posterUrl: poster,
          remarks: remarks,
        ),
      );
    }
    return matches;
  }

  List<ProviderMediaMatch> _parseDrpyJsonSearch(
    String rawJson,
    String spec,
    String host,
  ) {
    final parts = spec.split(';').map((s) => s.trim()).toList();
    if (parts.length < 2) return const <ProviderMediaMatch>[];

    final decoded = _decodeJsonDynamic(rawJson);
    dynamic listNode = decoded;
    for (final seg in parts[0].split('.').where((s) => s.isNotEmpty)) {
      if (listNode is Map && listNode.containsKey(seg)) {
        listNode = listNode[seg];
      } else {
        listNode = null;
        break;
      }
    }
    if (listNode is! List<dynamic>) return const <ProviderMediaMatch>[];

    final titleKey = parts[1];
    final imgKey = parts.length > 2 ? parts[2] : '';
    final descKey = parts.length > 3 ? parts[3] : '';
    final idKey = parts.length > 4 ? parts[4] : 'vod_id';

    final matches = <ProviderMediaMatch>[];
    for (final row in listNode.whereType<Map<String, dynamic>>()) {
      final title = (row[titleKey] ?? '').toString().trim();
      final itemId = (row[idKey] ?? '').toString().trim();
      if (title.isEmpty || itemId.isEmpty) continue;
      final pic = imgKey.isNotEmpty ? (row[imgKey] ?? '').toString().trim() : '';
      matches.add(
        ProviderMediaMatch(
          providerId: manifest.id,
          providerName: manifest.name,
          providerKind: ProviderKind.plugin,
          itemId: itemId,
          title: title,
          posterUrl: pic.isNotEmpty ? DrpySelector.urljoin(host, pic) : '',
          remarks: descKey.isNotEmpty ? (row[descKey] ?? '').toString().trim() : '',
        ),
      );
    }
    return matches;
  }

  // ===================== QuickJS-NG 隔离沙箱与完整桥接 =====================

  Future<String> _evalJsWithBridge({
    required String bodyCode,
    required Map<String, String> baseHeaders,
  }) async {
    final runtime = QuickJsRuntime2(
      stackSize: 2 * 1024 * 1024,
      memoryLimit: 96 * 1024 * 1024,
    );
    final completer = Completer<String>();
    Timer? pumpTimer;

    try {
      Future<Map<String, dynamic>> runHttpBridge(dynamic args) async {
        final map = args is Map ? Map<String, dynamic>.from(args) : const <String, dynamic>{};
        final url = (map['url'] ?? '').toString().trim();
        final opts = map['opts'] is Map
            ? Map<String, dynamic>.from(map['opts'] as Map)
            : const <String, dynamic>{};
        final method = (opts['method'] ?? 'GET').toString().toUpperCase();
        final customHeaders = <String, String>{...baseHeaders};
        if (opts['headers'] is Map) {
          for (final e in (opts['headers'] as Map).entries) {
            customHeaders[e.key.toString()] = e.value.toString();
          }
        }
        final body = opts['body'] ?? opts['data'];
        final withHeaders = opts['withHeaders'] == true;
        final res = await _httpRequestFull(
          url,
          method: method,
          body: body,
          headers: customHeaders,
        );
        return <String, dynamic>{
          ...res,
          'withHeaders': withHeaders,
        };
      }

      runtime.onMessage('__lp_http', (dynamic args) async {
        try {
          final full = await runHttpBridge(args);
          if (full['withHeaders'] == true) {
            return jsonEncode(<String, dynamic>{
              'body': full['body'],
              'headers': full['headers'],
              'cookie': full['cookie'],
            });
          }
          return full['body']?.toString() ?? '';
        } finally {
          Future.microtask(() {
            if (!completer.isCompleted) {
              runtime.executePendingJob();
            }
          });
        }
      });

      runtime.onMessage('__lp_http_full', (dynamic args) async {
        try {
          final full = await runHttpBridge(args);
          return jsonEncode(<String, dynamic>{
            'code': full['code'],
            'body': full['body'],
            'headers': full['headers'],
            'cookie': full['cookie'],
          });
        } finally {
          Future.microtask(() {
            if (!completer.isCompleted) {
              runtime.executePendingJob();
            }
          });
        }
      });

      runtime.onMessage('__lp_pdfa', (dynamic args) {
        final m = args is Map ? args : const <String, dynamic>{};
        return DrpySelector.pdfa(
          (m['html'] ?? '').toString(),
          (m['rule'] ?? '').toString(),
        );
      });

      runtime.onMessage('__lp_pdfh', (dynamic args) {
        final m = args is Map ? args : const <String, dynamic>{};
        return DrpySelector.pdfh(
          (m['html'] ?? '').toString(),
          (m['rule'] ?? '').toString(),
        );
      });

      runtime.onMessage('__lp_pd', (dynamic args) {
        final m = args is Map ? args : const <String, dynamic>{};
        return DrpySelector.pd(
          (m['html'] ?? '').toString(),
          (m['rule'] ?? '').toString(),
          (m['baseUrl'] ?? '').toString(),
        );
      });

      runtime.onMessage('__lp_urljoin', (dynamic args) {
        final m = args is Map ? args : const <String, dynamic>{};
        return DrpySelector.urljoin(
          (m['base'] ?? '').toString(),
          (m['rel'] ?? '').toString(),
        );
      });

      runtime.onMessage('__lp_b64enc', (dynamic args) {
        final m = args is Map ? args : const <String, dynamic>{};
        return base64Encode(utf8.encode((m['s'] ?? '').toString()));
      });

      runtime.onMessage('__lp_b64dec', (dynamic args) {
        final m = args is Map ? args : const <String, dynamic>{};
        try {
          return utf8.decode(
            base64Decode((m['s'] ?? '').toString()),
            allowMalformed: true,
          );
        } catch (_) {
          return '';
        }
      });

      runtime.onMessage('__lp_md5', (dynamic args) {
        final m = args is Map ? args : const <String, dynamic>{};
        return md5.convert(utf8.encode((m['s'] ?? '').toString())).toString();
      });

      runtime.onMessage('__lp_hash', (dynamic args) {
        final m = args is Map ? args : const <String, dynamic>{};
        final alg = (m['alg'] ?? '').toString().toLowerCase();
        final s = (m['s'] ?? '').toString();
        switch (alg) {
          case 'sha1':
            return sha1.convert(utf8.encode(s)).toString();
          case 'sha256':
            return sha256.convert(utf8.encode(s)).toString();
          case 'hmac_sha256':
            final key = (m['key'] ?? '').toString();
            return Hmac(sha256, utf8.encode(key)).convert(utf8.encode(s)).toString();
          default:
            return md5.convert(utf8.encode(s)).toString();
        }
      });

      runtime.onMessage('__lp_enc', (dynamic args) {
        final m = args is Map ? args : const <String, dynamic>{};
        final op = (m['op'] ?? '').toString();
        final s = (m['s'] ?? '').toString();
        try {
          if (op == 'b64_to_hex') {
            return AesCipher.bytesToHex(Uint8List.fromList(base64Decode(s)));
          }
          if (op == 'hex_to_b64') {
            return base64Encode(AesCipher.hexToBytes(s));
          }
        } catch (_) {}
        return '';
      });

      runtime.onMessage('__lp_aes', (dynamic args) {
        final m = args is Map ? args : const <String, dynamic>{};
        final op = (m['op'] ?? '').toString();
        final data = (m['data'] ?? '').toString();
        final key = (m['key'] ?? '').toString();
        final iv = (m['iv'] ?? '').toString();
        final mode = (m['mode'] ?? 'CBC').toString();
        final padding = (m['padding'] ?? 'Pkcs7').toString();
        try {
          if (op == 'encrypt') {
            return AesCipher.encryptBase64(
              dataBase64: data,
              keyBase64: key,
              ivBase64: iv.isEmpty ? null : iv,
              mode: mode,
              padding: padding,
            );
          }
          return AesCipher.decryptBase64(
            dataBase64: data,
            keyBase64: key,
            ivBase64: iv.isEmpty ? null : iv,
            mode: mode,
            padding: padding,
          );
        } catch (_) {
          return '';
        }
      });

      runtime.onMessage('__lp_dom_query', (dynamic args) {
        final m = args is Map ? args : const <String, dynamic>{};
        return JsRuntimeShims.queryDomNodes(
          (m['html'] ?? '').toString(),
          (m['selector'] ?? '').toString(),
        );
      });

      runtime.onMessage('__lp_kv', (dynamic args) {
        final m = args is Map ? args : const <String, dynamic>{};
        final op = (m['op'] ?? '').toString();
        final k = (m['k'] ?? '').toString();
        if (op == 'set') {
          _kvStore[k] = (m['v'] ?? '').toString();
          return 'ok';
        }
        if (op == 'del') {
          _kvStore.remove(k);
          return 'ok';
        }
        return _kvStore[k] ?? '';
      });

      runtime.onMessage('__lp_done', (dynamic args) {
        if (!completer.isCompleted) {
          final v = args is Map ? args['v'] : args;
          completer.complete(v == null ? 'null' : v.toString());
        }
      });

      runtime.onMessage('__lp_fail', (dynamic args) {
        if (!completer.isCompleted) {
          final e = args is Map ? args['e'] : args;
          completer.completeError(Exception('JS 规则执行错误: $e'));
        }
      });

      final prelude = runtime.evaluate(JsRuntimeShims.buildHostPrelude());
      if (prelude.isError) {
        throw Exception('初始化 JS 桥接环境失败: ${prelude.stringResult}');
      }

      final wrapped = '''
(async () => {
  try {
    const __ret = await (async () => {
$bodyCode
    })();
    sendMessage('__lp_done', JSON.stringify({ v: JSON.stringify(typeof __ret === 'undefined' ? null : __ret) }));
  } catch (err) {
    sendMessage('__lp_fail', JSON.stringify({ e: String(err && err.stack ? err.stack : err) }));
  }
})();
''';

      final evalRes = runtime.evaluate(wrapped);
      if (evalRes.isError) {
        throw Exception('JS 规则语法或运行错误: ${evalRes.stringResult}');
      }

      runtime.executePendingJob();
      pumpTimer = Timer.periodic(const Duration(milliseconds: 15), (_) {
        if (!completer.isCompleted) {
          runtime.executePendingJob();
        }
      });

      return await completer.future.timeout(evalTimeout);
    } finally {
      pumpTimer?.cancel();
      runtime.dispose();
    }
  }

  Future<String> _httpRequest(
    String url, {
    String method = 'GET',
    dynamic body,
    Map<String, String> headers = const <String, String>{},
  }) async {
    final full = await _httpRequestFull(
      url,
      method: method,
      body: body,
      headers: headers,
    );
    return full['body']?.toString() ?? '';
  }

  Future<Map<String, dynamic>> _httpRequestFull(
    String url, {
    String method = 'GET',
    dynamic body,
    Map<String, String> headers = const <String, String>{},
  }) async {
    if (url.trim().isEmpty) {
      return const <String, dynamic>{
        'code': 0,
        'body': '',
        'headers': <String, String>{},
        'cookie': '',
      };
    }
    final res = await dio.request<String>(
      url,
      data: body,
      options: Options(
        method: method,
        headers: headers,
        responseType: ResponseType.plain,
        validateStatus: (code) => code != null && code < 500,
      ),
    );
    final respHeaders = <String, String>{};
    final setCookies = <String>[];
    res.headers.forEach((name, values) {
      if (name.toLowerCase() == 'set-cookie') {
        for (final v in values) {
          final pair = v.split(';').first.trim();
          if (pair.isNotEmpty) setCookies.add(pair);
        }
      }
      respHeaders[name] = values.join('; ');
    });
    return <String, dynamic>{
      'code': res.statusCode ?? 200,
      'body': res.data ?? '',
      'headers': respHeaders,
      'cookie': setCookies.join('; '),
    };
  }

  // ===================== 公共结果归一化 =====================

  List<ProviderMediaMatch> _parseDynamicMatches(dynamic decoded, String host) {
    List<dynamic> list;
    if (decoded is List<dynamic>) {
      list = decoded;
    } else if (decoded is Map && decoded['list'] is List<dynamic>) {
      list = decoded['list'] as List<dynamic>;
    } else {
      return const <ProviderMediaMatch>[];
    }

    final matches = <ProviderMediaMatch>[];
    for (final raw in list.whereType<Map<dynamic, dynamic>>()) {
      final item = Map<String, dynamic>.from(raw);
      final title = (item['title'] ?? item['vod_name'] ?? item['name'] ?? '').toString().trim();
      final itemId = (item['id'] ?? item['vod_id'] ?? item['url'] ?? '').toString().trim();
      if (title.isEmpty || itemId.isEmpty) continue;

      final pic = (item['poster'] ?? item['img'] ?? item['vod_pic'] ?? item['pic'] ?? '')
          .toString()
          .trim();
      final remarks = (item['remarks'] ?? item['desc'] ?? item['vod_remarks'] ?? '')
          .toString()
          .trim();
      final year = (item['year'] ?? item['vod_year'] ?? '').toString().trim();

      final routes = _parseRoutesFromDynamic(item);
      matches.add(
        ProviderMediaMatch(
          providerId: manifest.id,
          providerName: manifest.name,
          providerKind: ProviderKind.plugin,
          itemId: itemId,
          title: title,
          posterUrl: pic.isNotEmpty ? DrpySelector.urljoin(host, pic) : '',
          remarks: remarks,
          year: year,
          routes: routes,
        ),
      );
    }
    return matches;
  }

  ProviderMediaMatch _mergeDynamicDetail(
    ProviderMediaMatch baseMatch,
    dynamic decoded,
    String host,
  ) {
    if (decoded is! Map) return baseMatch;
    final map = Map<String, dynamic>.from(decoded);
    final routes = _parseRoutesFromDynamic(map);
    final pic = (map['poster'] ?? map['vod_pic'] ?? '').toString().trim();
    final remarks = (map['remarks'] ?? map['vod_remarks'] ?? '').toString().trim();
    final year = (map['year'] ?? map['vod_year'] ?? '').toString().trim();

    return baseMatch.copyWith(
      posterUrl: pic.isNotEmpty ? DrpySelector.urljoin(host, pic) : baseMatch.posterUrl,
      remarks: remarks.isNotEmpty ? remarks : baseMatch.remarks,
      year: year.isNotEmpty ? year : baseMatch.year,
      routes: routes.isNotEmpty ? routes : baseMatch.routes,
    );
  }

  List<PlayRoute> _parseRoutesFromDynamic(Map<String, dynamic> map) {
    // 1. 标准星幕 routes 数组：[{ name: '线路1', episodes: [{ title, url }] }]
    if (map['routes'] is List<dynamic>) {
      final routes = <PlayRoute>[];
      var rIdx = 1;
      for (final rawRoute in (map['routes'] as List<dynamic>).whereType<Map<dynamic, dynamic>>()) {
        final rName = (rawRoute['name'] ?? '线路$rIdx').toString().trim();
        final rawEps = rawRoute['episodes'] as List<dynamic>? ?? const <dynamic>[];
        final eps = <EpisodeItem>[];
        var eIdx = 1;
        for (final rawEp in rawEps.whereType<Map<dynamic, dynamic>>()) {
          final eTitle = (rawEp['title'] ?? rawEp['name'] ?? '第$eIdx集').toString().trim();
          final eUrl = (rawEp['url'] ?? rawEp['playUrl'] ?? rawEp['id'] ?? '').toString().trim();
          if (eUrl.isEmpty) continue;
          eps.add(
            EpisodeItem(
              index: eIdx,
              id: '$rName::$eIdx::$eUrl',
              title: eTitle,
              playUrl: eUrl,
            ),
          );
          eIdx++;
        }
        if (eps.isNotEmpty) {
          routes.add(PlayRoute(name: rName, episodes: eps));
        }
        rIdx++;
      }
      if (routes.isNotEmpty) return routes;
    }

    // 2. 标准 TVBox / DRPY / CatVod 格式：`vod_play_from` + `vod_play_url`
    final playFrom = (map['vod_play_from'] ?? '').toString();
    final playUrl = (map['vod_play_url'] ?? '').toString();
    if (playUrl.trim().isNotEmpty) {
      return parseTvBoxPlayRoutes(playFrom: playFrom, playUrl: playUrl);
    }
    return const <PlayRoute>[];
  }

  _JsPlayOutput? _parseJsPlayOutput(dynamic decoded) {
    if (decoded == null) return null;
    if (decoded is String) {
      final url = decoded.trim();
      return url.isEmpty ? null : _JsPlayOutput(url: url);
    }
    if (decoded is Map) {
      final map = Map<String, dynamic>.from(decoded);
      final url = (map['url'] ?? '').toString().trim();
      final parse = map['parse'] == 1 ||
          map['parse'] == true ||
          map['parse']?.toString() == '1';
      final headers = <String, String>{};
      final rawH = map['header'] ?? map['headers'];
      if (rawH is Map) {
        for (final e in rawH.entries) {
          headers[e.key.toString()] = e.value.toString();
        }
      } else if (rawH is String && rawH.trim().isNotEmpty) {
        try {
          final hDecoded = jsonDecode(rawH);
          if (hDecoded is Map) {
            for (final e in hDecoded.entries) {
              headers[e.key.toString()] = e.value.toString();
            }
          }
        } catch (_) {}
      }
      if (url.isEmpty) return null;
      return _JsPlayOutput(url: url, headers: headers, parse: parse);
    }
    return null;
  }

  static _DrpyRequestSpec _buildDrpyRequestSpec(
    String template,
    String host, {
    required String keyword,
  }) {
    final encodedKw = Uri.encodeQueryComponent(keyword);
    final parts = template.split(';');
    final rawPath = parts[0]
        .replaceAll('**', encodedKw)
        .replaceAll('fypage', '1')
        .trim();
    final url = DrpySelector.urljoin(host, rawPath);

    if (parts.length >= 2 && parts[1].trim().toLowerCase() == 'post') {
      final body = parts.length >= 3
          ? parts[2].replaceAll('**', encodedKw).replaceAll('fypage', '1').trim()
          : '';
      return _DrpyRequestSpec(url: url, method: 'POST', body: body);
    }
    return _DrpyRequestSpec(url: url, method: 'GET');
  }

  static dynamic _decodeJsonDynamic(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty || trimmed == 'null' || trimmed == 'undefined') return null;
    try {
      return jsonDecode(trimmed);
    } catch (_) {
      return trimmed;
    }
  }

  /// CatVodOpen 函数经常返回 `JSON.stringify({...})`（双重序列化字符串），自动展开两层
  static dynamic _decodeJsonDeep(String raw) {
    final first = _decodeJsonDynamic(raw);
    if (first is String) {
      final trimmed = first.trim();
      if (trimmed.startsWith('{') || trimmed.startsWith('[')) {
        try {
          return jsonDecode(trimmed);
        } catch (_) {}
      }
    }
    return first;
  }

  static String _extractFlag(String episodeId) {
    final idx = episodeId.indexOf('::');
    if (idx <= 0) return '';
    return episodeId.substring(0, idx).trim();
  }

  /// 自动为非 async 的入口函数 `search` / `detail` / `play` / `categories` / `list` / `lazy` / `$js.toString(...)` 补齐 `async`，兼容同步风格写法
  static String ensureAsyncEntryFunctions(String code) {
    var result = code.replaceAllMapped(
      RegExp(r'(?<!async\s)\bfunction\s+(search|detail|play|categories|list)\s*\('),
      (m) => 'async function ${m.group(1)}(',
    );
    result = result.replaceAllMapped(
      RegExp(r'\blazy\s*:\s*(?!async\b)function\s*\('),
      (_) => 'lazy: async function(',
    );
    result = result.replaceAllMapped(
      RegExp(r'\$js\.toString\(\s*(?!async\b)(\([^)]*\)\s*=>|function\s*\()'),
      (m) => r'$js.toString(async ' + m.group(1)!,
    );
    return result;
  }

  /// 将 DRPY 同步风格的网络调用（`request(...)` / `fetch(...)` / `post(...)` / `getHtml(...)` / `getCode(...)` / `fetchCookie(...)`）
  /// 安全改写为异步 `await`，避开字符串字面量、注释、属性访问与已有 `await` / `function` 声明
  static String autoAwaitNetworkCalls(String code) {
    const targets = <String>{'request', 'fetch', 'post', 'getHtml', 'getCode', 'fetchCookie'};
    final out = StringBuffer();
    final len = code.length;
    var i = 0;

    bool isIdentStart(int c) =>
        (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95 || c == 36;
    bool isIdentPart(int c) => isIdentStart(c) || (c >= 48 && c <= 57);

    while (i < len) {
      final ch = code.codeUnitAt(i);

      if (ch == 47 && i + 1 < len && code.codeUnitAt(i + 1) == 47) {
        final nl = code.indexOf('\n', i + 2);
        final end = nl == -1 ? len : nl + 1;
        out.write(code.substring(i, end));
        i = end;
        continue;
      }
      if (ch == 47 && i + 1 < len && code.codeUnitAt(i + 1) == 42) {
        final close = code.indexOf('*/', i + 2);
        final end = close == -1 ? len : close + 2;
        out.write(code.substring(i, end));
        i = end;
        continue;
      }
      if (ch == 39 || ch == 34 || ch == 96) {
        final quote = ch;
        out.writeCharCode(ch);
        i++;
        while (i < len) {
          final c = code.codeUnitAt(i);
          out.writeCharCode(c);
          if (c == 92 && i + 1 < len) {
            i++;
            out.writeCharCode(code.codeUnitAt(i));
          } else if (c == quote) {
            i++;
            break;
          }
          i++;
        }
        continue;
      }

      if (isIdentStart(ch)) {
        final start = i;
        while (i < len && isIdentPart(code.codeUnitAt(i))) {
          i++;
        }
        final word = code.substring(start, i);

        if (targets.contains(word)) {
          var lookAhead = i;
          while (lookAhead < len &&
              (code.codeUnitAt(lookAhead) == 32 || code.codeUnitAt(lookAhead) == 9)) {
            lookAhead++;
          }
          final followedByParen = lookAhead < len && code.codeUnitAt(lookAhead) == 40;

          if (followedByParen) {
            final prevTrimmed = code.substring(0, start).trimRight();
            final isMember = prevTrimmed.endsWith('.');
            final isAlreadyAwaited = RegExp(r'(?:^|[^\w$])await$').hasMatch(prevTrimmed);
            final isDecl = RegExp(r'(?:^|[^\w$])function$').hasMatch(prevTrimmed);

            if (!isMember && !isAlreadyAwaited && !isDecl) {
              out.write('await ');
            }
          }
        }

        out.write(word);
        continue;
      }

      out.writeCharCode(ch);
      i++;
    }

    return out.toString();
  }
}

class _ParsedJsMeta {
  const _ParsedJsMeta({
    required this.script,
    required this.normalizedScript,
    required this.isCatVodModule,
    required this.hasCatVodInit,
    required this.hasCatVodHome,
    required this.hasCatVodHomeVod,
    required this.hasCatVodCategory,
    required this.hasCatVodDetail,
    required this.hasCatVodSearch,
    required this.hasCatVodPlay,
    required this.hasStandardSearch,
    required this.hasStandardDetail,
    required this.hasStandardPlay,
    required this.hasStandardCategories,
    required this.hasStandardList,
    required this.hasDrpyLazy,
    required this.drpyRule,
    required this.effectiveHost,
    required this.ruleHeaders,
  });

  final String script;
  final String normalizedScript;
  final bool isCatVodModule;
  final bool hasCatVodInit;
  final bool hasCatVodHome;
  final bool hasCatVodHomeVod;
  final bool hasCatVodCategory;
  final bool hasCatVodDetail;
  final bool hasCatVodSearch;
  final bool hasCatVodPlay;
  final bool hasStandardSearch;
  final bool hasStandardDetail;
  final bool hasStandardPlay;
  final bool hasStandardCategories;
  final bool hasStandardList;
  final bool hasDrpyLazy;
  final Map<String, dynamic>? drpyRule;
  final String effectiveHost;
  final Map<String, String> ruleHeaders;
}

class _DrpyRequestSpec {
  const _DrpyRequestSpec({
    required this.url,
    required this.method,
    this.body,
  });

  final String url;
  final String method;
  final String? body;
}

class _JsPlayOutput {
  const _JsPlayOutput({
    required this.url,
    this.headers = const <String, String>{},
    this.parse = false,
  });

  final String url;
  final Map<String, String> headers;
  final bool parse;
}
