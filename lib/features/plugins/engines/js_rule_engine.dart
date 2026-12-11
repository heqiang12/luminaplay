import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:quickjs_engine/quickjs_engine.dart';

import '../../../core/models/media_models.dart';
import '../domain/media_provider.dart';
import '../domain/plugin_models.dart';
import 'drpy_selector.dart';
import 'tvbox_t4_engine.dart';
import 'webview_media_sniffer.dart';

/// 跨平台 JS 规则引擎（基于内置 QuickJS-NG，Windows + Android 双端本地执行，无需服务器）
/// 同时原生兼容两种生态：
/// 1. DRPY2 规则（`var rule = { title, host, searchUrl, 一级, 二级, 搜索, lazy, play_parse, headers }`，支持选择器与 `js:` 代码块）
/// 2. 标准 JS 规则脚本（导出 `search(keyword)`、`detail(id)`、`play(flag, id)` 函数）
class JsRulePluginEngine implements BrowsableMediaProvider {
  JsRulePluginEngine({
    required this.manifest,
    required this.dio,
    this.sniffer,
    this.evalTimeout = const Duration(seconds: 15),
  });

  final PluginManifest manifest;
  final Dio dio;
  final MediaStreamSniffer? sniffer;
  final Duration evalTimeout;

  String? _cachedScript;
  _ParsedJsMeta? _cachedMeta;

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
    final meta = await _ensureLoaded();
    final categories = <ProviderCategory>[
      const ProviderCategory(id: '', name: '最新更新'),
    ];
    final seenIds = <String>{''};

    // 1. 标准 JS 规则导出 `categories()`
    if (meta.hasStandardCategories) {
      final code = '''
${ensureAsyncEntryFunctions(autoAwaitNetworkCalls(meta.script))}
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

    // 2. DRPY2 规则：`class_name` + `class_url`（用 `&` 分隔）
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

    // 1. 标准 JS 规则导出 `list(catId, page)`
    if (meta.hasStandardList) {
      final code = '''
${ensureAsyncEntryFunctions(autoAwaitNetworkCalls(meta.script))}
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

    // 2. DRPY2 规则：`url` 分类模板 + `一级` 解析
    final rule = meta.drpyRule;
    if (rule != null) {
      final host = meta.effectiveHost;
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
        if (classUrls.isNotEmpty) effectiveCatId = classUrls.first;
      }

      final pageUrl = DrpySelector.urljoin(
        host,
        urlTpl
            .replaceAll('fyclass', Uri.encodeComponent(effectiveCatId))
            .replaceAll('fypage', '$page'),
      );
      final html = await _httpRequest(pageUrl, headers: mergedHeaders);

      List<ProviderMediaMatch> items;
      if (yijiSpec.startsWith('js:')) {
        final jsBody = autoAwaitNetworkCalls(yijiSpec.substring(3));
        final code = '''
${meta.script}
var HOST = ${jsonEncode(host)};
var MY_URL = ${jsonEncode(pageUrl)};
var input = MY_URL;
var MY_CATE = ${jsonEncode(effectiveCatId)};
var MY_PAGE = $page;
var html = ${jsonEncode(html)};
var d = [];
$jsBody
return typeof __lp_result !== 'undefined' ? __lp_result : d;
''';
        final raw = await _evalJsWithBridge(bodyCode: code, baseHeaders: mergedHeaders);
        items = _parseDynamicMatches(_decodeJsonDynamic(raw), host);
      } else if (yijiSpec.startsWith('json:')) {
        items = _parseDrpyJsonSearch(html, yijiSpec.substring(5), host);
      } else {
        items = _parseDrpySelectorSearch(html, yijiSpec, host);
      }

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
    if (baseMatch.routes.isNotEmpty) return baseMatch;

    final meta = await _ensureLoaded();
    if (meta.hasStandardDetail) {
      return _runStandardDetail(meta, baseMatch);
    }
    if (meta.drpyRule != null) {
      return _runDrpyDetail(meta, baseMatch);
    }
    return baseMatch;
  }

  @override
  Future<PlayStream> resolvePlayStream(
    EpisodeItem episode, {
    ProviderMediaMatch? match,
  }) async {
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

    if (meta.hasStandardPlay) {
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

  /// 加载本地内联脚本或远程 `.js` 脚本并在 QuickJS-NG 中解析元信息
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

    final inspectCode = '''
$script
return {
  hasStandardSearch: typeof search === 'function',
  hasStandardDetail: typeof detail === 'function',
  hasStandardPlay: typeof play === 'function',
  hasStandardCategories: typeof categories === 'function',
  hasStandardList: typeof list === 'function',
  hasDrpyRule: typeof rule === 'object' && rule !== null,
  hasDrpyLazy: typeof rule === 'object' && rule !== null && (
    typeof rule.lazy === 'function' ||
    (typeof rule.lazy === 'string' && rule.lazy.trim().length > 0)
  ),
  rule: typeof rule === 'object' && rule !== null ? {
    title: rule.title || '',
    host: rule.host || '',
    url: rule.url || '',
    class_name: rule.class_name || '',
    class_url: rule.class_url || '',
    searchUrl: rule.searchUrl || '',
    headers: rule.headers || {},
    play_parse: !!rule.play_parse,
    yiji: rule['一级'] !== undefined ? rule['一级'] : '',
    erji: rule['二级'] !== undefined ? rule['二级'] : '',
    sousuo: rule['搜索'] !== undefined ? rule['搜索'] : '',
    lazyIsString: typeof rule.lazy === 'string',
    lazyText: typeof rule.lazy === 'string' ? rule.lazy : ''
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

    final host = (ruleMap?['host'] ?? manifest.baseUrl).toString().trim();

    _cachedMeta = _ParsedJsMeta(
      script: script,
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

  // ===================== 模式一：标准 JS 规则 =====================

  Future<List<ProviderMediaMatch>> _runStandardSearch(
    _ParsedJsMeta meta,
    String keyword,
  ) async {
    final code = '''
${ensureAsyncEntryFunctions(autoAwaitNetworkCalls(meta.script))}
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
${ensureAsyncEntryFunctions(autoAwaitNetworkCalls(meta.script))}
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
${ensureAsyncEntryFunctions(autoAwaitNetworkCalls(meta.script))}
const __out = await play(${jsonEncode(flag)}, ${jsonEncode(playId)});
return __out;
''';
    final raw = await _evalJsWithBridge(
      bodyCode: code,
      baseHeaders: <String, String>{...manifest.headers, ...meta.ruleHeaders},
    );
    return _parseJsPlayOutput(_decodeJsonDynamic(raw));
  }

  // ===================== 模式二：DRPY2 规则 =====================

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

    // 1. JS 代码块模式（`js:...`）
    if (specStr.startsWith('js:')) {
      final jsBody = autoAwaitNetworkCalls(specStr.substring(3));
      final code = '''
${meta.script}
var HOST = ${jsonEncode(host)};
var MY_URL = ${jsonEncode(reqSpec.url)};
var input = MY_URL;
var KEY = ${jsonEncode(keyword)};
var html = ${jsonEncode(html)};
var d = [];
$jsBody
return typeof __lp_result !== 'undefined' ? __lp_result : d;
''';
      final raw = await _evalJsWithBridge(bodyCode: code, baseHeaders: mergedHeaders);
      return _parseDynamicMatches(_decodeJsonDynamic(raw), host);
    }

    // 2. DRPY json: 快捷模式（例如 `json:list;vod_name;vod_pic;vod_remarks;vod_id`）
    if (specStr.startsWith('json:')) {
      return _parseDrpyJsonSearch(html, specStr.substring(5), host);
    }

    // 3. 标准 DRPY 分号选择器模式（`listSel;titleSel;imgSel;descSel;linkSel`）
    return _parseDrpySelectorSearch(html, specStr, host);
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
${meta.script}
var HOST = ${jsonEncode(host)};
var MY_URL = ${jsonEncode(detailUrl)};
var input = MY_URL;
var html = ${jsonEncode(html)};
var VOD = {};
$jsBody
return typeof __lp_result !== 'undefined' ? __lp_result : VOD;
''';
      final raw = await _evalJsWithBridge(bodyCode: code, baseHeaders: mergedHeaders);
      return _mergeDynamicDetail(baseMatch, _decodeJsonDynamic(raw), host);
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
        return baseMatch.copyWith(routes: routes);
      }
    }

    return baseMatch;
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
${meta.script}
var HOST = ${jsonEncode(host)};
var MY_URL = ${jsonEncode(playUrl)};
var input = MY_URL;
var flag = ${jsonEncode(flag)};
${autoAwaitNetworkCalls(rawJs)}
return typeof __lp_result !== 'undefined' ? __lp_result : input;
''';
    } else {
      code = '''
${ensureAsyncEntryFunctions(autoAwaitNetworkCalls(meta.script))}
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

  List<ProviderMediaMatch> _parseDrpySelectorSearch(
    String html,
    String spec,
    String host,
  ) {
    final parts = spec.split(';').map((s) => s.trim()).toList();
    if (parts.isEmpty || parts[0].isEmpty) return const <ProviderMediaMatch>[];

    final listSel = parts[0];
    final titleSel = parts.length > 1 && parts[1].isNotEmpty ? parts[1] : 'a&&title||a&&Text';
    final imgSel = parts.length > 2 ? parts[2] : '';
    final descSel = parts.length > 3 ? parts[3] : '';
    final linkSel = parts.length > 4 && parts[4].isNotEmpty ? parts[4] : 'a&&href';

    final items = DrpySelector.pdfa(html, listSel);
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

  // ===================== QuickJS-NG 隔离沙箱与桥接 =====================

  Future<String> _evalJsWithBridge({
    required String bodyCode,
    required Map<String, String> baseHeaders,
  }) async {
    final runtime = QuickJsRuntime2(
      stackSize: 1024 * 1024,
      memoryLimit: 64 * 1024 * 1024,
    );
    final completer = Completer<String>();
    Timer? pumpTimer;

    try {
      runtime.onMessage('__lp_http', (dynamic args) async {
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
        try {
          return await _httpRequest(
            url,
            method: method,
            body: body,
            headers: customHeaders,
          );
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

      final prelude = runtime.evaluate(_jsHostPrelude);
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
    if (url.trim().isEmpty) return '';
    final res = await dio.request<String>(
      url,
      data: body,
      options: Options(
        method: method,
        headers: headers,
        responseType: ResponseType.plain,
      ),
    );
    return res.data ?? '';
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

      var routes = _parseRoutesFromDynamic(item);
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

    // 2. 标准 TVBox / DRPY 格式：`vod_play_from` + `vod_play_url`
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

  static String _extractFlag(String episodeId) {
    final idx = episodeId.indexOf('::');
    if (idx <= 0) return '';
    return episodeId.substring(0, idx).trim();
  }

  /// 自动为非 async 的入口函数 `search` / `detail` / `play` / `categories` / `list` / `lazy` 补齐 `async`，兼容同步风格写法
  static String ensureAsyncEntryFunctions(String code) {
    var result = code.replaceAllMapped(
      RegExp(r'(?<!async\s)\bfunction\s+(search|detail|play|categories|list)\s*\('),
      (m) => 'async function ${m.group(1)}(',
    );
    result = result.replaceAllMapped(
      RegExp(r'\blazy\s*:\s*(?!async\b)function\s*\('),
      (_) => 'lazy: async function(',
    );
    return result;
  }

  /// 将 DRPY 同步风格的网络调用（`request(...)` / `fetch(...)` / `post(...)` / `getHtml(...)`）
  /// 安全改写为异步 `await`，避开字符串字面量、注释、属性访问与已有 `await` / `function` 声明
  static String autoAwaitNetworkCalls(String code) {
    const targets = <String>{'request', 'fetch', 'post', 'getHtml'};
    final out = StringBuffer();
    final len = code.length;
    var i = 0;

    bool isIdentStart(int c) =>
        (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95 || c == 36;
    bool isIdentPart(int c) => isIdentStart(c) || (c >= 48 && c <= 57);

    while (i < len) {
      final ch = code.codeUnitAt(i);

      // 跳过单行注释
      if (ch == 47 && i + 1 < len && code.codeUnitAt(i + 1) == 47) {
        final nl = code.indexOf('\n', i + 2);
        final end = nl == -1 ? len : nl + 1;
        out.write(code.substring(i, end));
        i = end;
        continue;
      }
      // 跳过多行注释
      if (ch == 47 && i + 1 < len && code.codeUnitAt(i + 1) == 42) {
        final close = code.indexOf('*/', i + 2);
        final end = close == -1 ? len : close + 2;
        out.write(code.substring(i, end));
        i = end;
        continue;
      }
      // 跳过字符串与模板字面量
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
          // 查看后方是否紧跟 `(`
          var lookAhead = i;
          while (lookAhead < len &&
              (code.codeUnitAt(lookAhead) == 32 || code.codeUnitAt(lookAhead) == 9)) {
            lookAhead++;
          }
          final followedByParen = lookAhead < len && code.codeUnitAt(lookAhead) == 40;

          if (followedByParen) {
            // 查看前方非空白字符是否为 `.`、`await`、`function`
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

  static const String _jsHostPrelude = '''
function __hostHttp(url, opts) {
  return sendMessage('__lp_http', JSON.stringify({ url: String(url || ''), opts: opts || {} }));
}
function request(url, opts) { return __hostHttp(url, opts); }
function fetch(url, opts) { return __hostHttp(url, opts); }
function getHtml(url, opts) { return __hostHttp(url, opts); }
function post(url, opts) { return __hostHttp(url, Object.assign({ method: 'POST' }, opts || {})); }
function pdfa(html, rule) {
  return sendMessage('__lp_pdfa', JSON.stringify({ html: String(html || ''), rule: String(rule || '') }));
}
function pdfh(html, rule) {
  return sendMessage('__lp_pdfh', JSON.stringify({ html: String(html || ''), rule: String(rule || '') }));
}
function pd(html, rule, baseUrl) {
  var fallbackBase = typeof HOST !== 'undefined' ? HOST : '';
  return sendMessage('__lp_pd', JSON.stringify({
    html: String(html || ''),
    rule: String(rule || ''),
    baseUrl: String(baseUrl || fallbackBase || '')
  }));
}
function urljoin(base, rel) {
  return sendMessage('__lp_urljoin', JSON.stringify({ base: String(base || ''), rel: String(rel || '') }));
}
function base64Encode(s) {
  return sendMessage('__lp_b64enc', JSON.stringify({ s: String(s || '') }));
}
function base64Decode(s) {
  return sendMessage('__lp_b64dec', JSON.stringify({ s: String(s || '') }));
}
function md5(s) {
  return sendMessage('__lp_md5', JSON.stringify({ s: String(s || '') }));
}
var __lp_result = undefined;
function setResult(v) { __lp_result = v; return v; }
function setResult2(v) { __lp_result = v; return v; }
''';
}

class _ParsedJsMeta {
  const _ParsedJsMeta({
    required this.script,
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
