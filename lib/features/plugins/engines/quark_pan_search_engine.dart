import 'dart:convert';

import 'package:dio/dio.dart';

import '../../../core/models/media_models.dart';
import '../domain/media_provider.dart';
import '../domain/plugin_models.dart';
import 'drpy_selector.dart';
import 'quark_cloud_client.dart';

/// 夸克网盘影视聚合搜片引擎（`engine: quark_pan_search`）：
/// - 专为玩偶哥哥 / 木偶 / 蜡笔 / 欧歌 / 盘搜等夸克网盘资源站设计（Windows + Android 双端通用）
/// - 搜索阶段按声明式 CSS/DRPY 选择器或 JSON 规则抓取影视条目
/// - 详情阶段自动抓取页面中全部 `https://pan.quark.cn/s/...` 分享链接并交由 `QuarkCloudClient` 展开为 4K/原画分集线路
/// - 播放阶段自动转存至专属临时目录并换取 VIP 满速原画直链
class QuarkPanSearchPluginEngine implements BrowsableMediaProvider {
  QuarkPanSearchPluginEngine({
    required this.manifest,
    required this.dio,
    required this.quarkClient,
  });

  final PluginManifest manifest;
  final Dio dio;
  final QuarkCloudClient quarkClient;

  @override
  String get id => manifest.id;

  @override
  String get name => manifest.name;

  @override
  ProviderKind get kind => ProviderKind.cloudDrive;

  @override
  int get priority => manifest.priority;

  @override
  Future<List<ProviderCategory>> fetchCategories() async {
    final categories = <ProviderCategory>[
      const ProviderCategory(id: '', name: '最新更新'),
    ];
    final rawCats = manifest.config['categories'];
    if (rawCats is List) {
      for (final item in rawCats.whereType<Map<dynamic, dynamic>>()) {
        final cid = (item['id'] ?? '').toString().trim();
        final cname = (item['name'] ?? '').toString().trim();
        if (cid.isNotEmpty && cname.isNotEmpty) {
          categories.add(ProviderCategory(id: cid, name: cname));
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
    final tpl = (manifest.config['browseUrl'] ?? '').toString().trim();
    if (tpl.isEmpty) {
      return ProviderBrowsePage(items: const <ProviderMediaMatch>[], page: page);
    }
    final url = DrpySelector.urljoin(
      manifest.baseUrl,
      tpl
          .replaceAll('@category', Uri.encodeQueryComponent(categoryId))
          .replaceAll('@page', '$page'),
    );
    final res = await dio.get<String>(
      url,
      options: Options(headers: manifest.headers, responseType: ResponseType.plain),
    );
    final body = res.data ?? '';
    final listSpec = (manifest.config['browseSpec'] ?? manifest.config['searchSpec'] ?? '')
        .toString()
        .trim();
    final items = _parseList(body, listSpec);
    return ProviderBrowsePage(
      items: items,
      page: page,
      hasMore: items.length >= 10,
    );
  }

  @override
  Future<List<ProviderMediaMatch>> search(String keyword) async {
    final trimmed = keyword.trim();
    if (trimmed.isEmpty) return const <ProviderMediaMatch>[];

    final searchUrlTpl = (manifest.config['searchUrl'] ?? '').toString().trim();
    if (searchUrlTpl.isEmpty) return const <ProviderMediaMatch>[];

    final url = DrpySelector.urljoin(
      manifest.baseUrl,
      searchUrlTpl
          .replaceAll('@keyword', Uri.encodeQueryComponent(trimmed))
          .replaceAll('**', Uri.encodeQueryComponent(trimmed)),
    );
    final method = (manifest.config['searchMethod'] ?? 'GET').toString().toUpperCase();
    final rawBody = (manifest.config['searchBody'] ?? '').toString().trim();
    final body = rawBody.isEmpty
        ? null
        : rawBody
            .replaceAll('@keyword', Uri.encodeQueryComponent(trimmed))
            .replaceAll('**', Uri.encodeQueryComponent(trimmed));

    final res = await dio.request<String>(
      url,
      data: body,
      options: Options(
        method: method,
        headers: manifest.headers,
        responseType: ResponseType.plain,
      ),
    );
    final htmlOrJson = res.data ?? '';
    final spec = (manifest.config['searchSpec'] ?? '').toString().trim();
    return _parseList(htmlOrJson, spec);
  }

  @override
  Future<ProviderMediaMatch> getDetail(ProviderMediaMatch baseMatch) async {
    if (baseMatch.routes.isNotEmpty) return baseMatch;

    // 1. 若 itemId 本身就是夸克分享链接，直接展开
    final directRef = QuarkCloudClient.parseShareUrl(baseMatch.itemId);
    if (directRef != null) {
      final routes = await quarkClient.expandShareToRoutes(
        directRef.canonicalUrl,
        passcode: directRef.passcode,
      );
      return baseMatch.copyWith(routes: routes);
    }

    // 2. 否则拉取详情页，自动提取页面内全部夸克分享链接并展开分集
    final detailUrl = DrpySelector.urljoin(manifest.baseUrl, baseMatch.itemId);
    final res = await dio.get<String>(
      detailUrl,
      options: Options(headers: manifest.headers, responseType: ResponseType.plain),
    );
    final pageText = res.data ?? '';
    final shareRefs = QuarkCloudClient.extractAllShareUrls(pageText);
    if (shareRefs.isEmpty) return baseMatch;

    final routes = <PlayRoute>[];
    var shareIdx = 1;
    for (final ref in shareRefs.take(4)) {
      try {
        final expanded = await quarkClient.expandShareToRoutes(
          ref.canonicalUrl,
          passcode: ref.passcode,
        );
        for (final r in expanded) {
          final suffix = shareRefs.length > 1 ? ' #$shareIdx' : '';
          routes.add(PlayRoute(name: '${r.name}$suffix', episodes: r.episodes));
        }
      } catch (_) {
        // 单个失效分享跳过，继续尝试其余备用分享链接
      }
      shareIdx++;
    }

    return routes.isNotEmpty ? baseMatch.copyWith(routes: routes) : baseMatch;
  }

  @override
  Future<PlayStream> resolvePlayStream(
    EpisodeItem episode, {
    ProviderMediaMatch? match,
  }) {
    return quarkClient.resolveEpisodePlayStream(episode);
  }

  List<ProviderMediaMatch> _parseList(String raw, String spec) {
    if (raw.trim().isEmpty) return const <ProviderMediaMatch>[];

    // JSON 模式：`json:data.list;title;poster;remarks;url`
    if (spec.startsWith('json:')) {
      return _parseJsonList(raw, spec.substring(5));
    }

    // DRPY/CSS 选择器模式：`listSel;titleSel;imgSel;remarksSel;linkSel`
    if (spec.isNotEmpty) {
      final parts = spec.split(';').map((s) => s.trim()).toList();
      final listSel = parts.isNotEmpty ? parts[0] : '';
      final titleSel = parts.length > 1 && parts[1].isNotEmpty ? parts[1] : 'a&&title||a&&Text';
      final imgSel = parts.length > 2 ? parts[2] : '';
      final remarksSel = parts.length > 3 ? parts[3] : '';
      final linkSel = parts.length > 4 && parts[4].isNotEmpty ? parts[4] : 'a&&href';
      if (listSel.isNotEmpty) {
        final nodes = DrpySelector.pdfa(raw, listSel);
        final out = <ProviderMediaMatch>[];
        final seen = <String>{};
        for (final nodeHtml in nodes) {
          final title = DrpySelector.pdfh(nodeHtml, titleSel);
          final link = DrpySelector.pd(nodeHtml, linkSel, manifest.baseUrl);
          if (title.isEmpty || link.isEmpty || !seen.add(link)) continue;
          final poster = imgSel.isNotEmpty ? DrpySelector.pd(nodeHtml, imgSel, manifest.baseUrl) : '';
          final remarks = remarksSel.isNotEmpty ? DrpySelector.pdfh(nodeHtml, remarksSel) : '夸克网盘';
          out.add(
            ProviderMediaMatch(
              providerId: manifest.id,
              providerName: manifest.name,
              providerKind: ProviderKind.cloudDrive,
              itemId: link,
              title: title,
              posterUrl: poster,
              remarks: remarks,
            ),
          );
        }
        return out;
      }
    }

    // 零配置兜底：若页面直接含夸克分享链接，自动提取
    final refs = QuarkCloudClient.extractAllShareUrls(raw);
    return refs
        .map(
          (r) => ProviderMediaMatch(
            providerId: manifest.id,
            providerName: manifest.name,
            providerKind: ProviderKind.cloudDrive,
            itemId: r.canonicalUrl,
            title: '${manifest.name} (${r.pwdId})',
            remarks: '夸克网盘直链',
          ),
        )
        .toList();
  }

  List<ProviderMediaMatch> _parseJsonList(String raw, String spec) {
    try {
      final parts = spec.split(';').map((s) => s.trim()).toList();
      if (parts.length < 2) return const <ProviderMediaMatch>[];
      dynamic node = jsonDecode(raw);
      for (final seg in parts[0].split('.').where((s) => s.isNotEmpty)) {
        if (node is Map && node.containsKey(seg)) {
          node = node[seg];
        } else {
          return const <ProviderMediaMatch>[];
        }
      }
      if (node is! List) return const <ProviderMediaMatch>[];
      final titleKey = parts[1];
      final imgKey = parts.length > 2 ? parts[2] : '';
      final descKey = parts.length > 3 ? parts[3] : '';
      final idKey = parts.length > 4 ? parts[4] : 'url';

      final out = <ProviderMediaMatch>[];
      for (final row in node.whereType<Map<dynamic, dynamic>>()) {
        final title = (row[titleKey] ?? '').toString().trim();
        final itemId = (row[idKey] ?? '').toString().trim();
        if (title.isEmpty || itemId.isEmpty) continue;
        final pic = imgKey.isNotEmpty ? (row[imgKey] ?? '').toString().trim() : '';
        out.add(
          ProviderMediaMatch(
            providerId: manifest.id,
            providerName: manifest.name,
            providerKind: ProviderKind.cloudDrive,
            itemId: DrpySelector.urljoin(manifest.baseUrl, itemId),
            title: title,
            posterUrl: pic.isNotEmpty ? DrpySelector.urljoin(manifest.baseUrl, pic) : '',
            remarks: descKey.isNotEmpty ? (row[descKey] ?? '').toString().trim() : '夸克网盘',
          ),
        );
      }
      return out;
    } catch (_) {
      return const <ProviderMediaMatch>[];
    }
  }
}
