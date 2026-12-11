import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';

import '../../../core/models/media_models.dart';
import '../domain/plugin_models.dart';

/// TVBox 标准配置解析结果
class TvBoxImportResult {
  const TvBoxImportResult({
    required this.plugins,
    this.cmsCount = 0,
    this.t4Count = 0,
    this.jsCount = 0,
    this.skippedJarCount = 0,
    this.skippedUnsupportedCount = 0,
  });

  final List<PluginManifest> plugins;
  final int cmsCount;
  final int t4Count;
  final int jsCount;
  final int skippedJarCount;
  final int skippedUnsupportedCount;
}

/// 标准 TVBox JSON 配置导入器：
/// - 支持导入 `type=0` (CMS XML) 与 `type=1` (CMS JSON) 标准采集源
/// - 支持导入 `type=4` (T4 远程 HTTP JSON API 源)
/// - 支持导入 `type=3` 中的跨平台 DRPY / JS 规则站点（`api` 或 `ext` 指向 `.js`）
/// - 自动去除常见 `//` 注释行（保留 URL 内的 `http://` 与 `https://`）
/// - 明确识别并跳过仅限安卓 JVM 执行的 `.jar` / `csp_*` 爬虫站点，避免跨端报错
class TvBoxConfigImporter {
  const TvBoxConfigImporter();

  /// 从远程 URL 拉取并解析 TVBox JSON 配置
  Future<TvBoxImportResult> fetchAndParseFromUrl(Dio dio, String url) async {
    final trimmed = url.trim();
    if (trimmed.isEmpty) {
      throw const FormatException('TVBox 配置链接不能为空');
    }
    final res = await dio.get<String>(
      trimmed,
      options: Options(responseType: ResponseType.plain),
    );
    if (res.statusCode != 200 || res.data == null) {
      throw Exception('拉取 TVBox 配置失败 (HTTP ${res.statusCode})');
    }
    return parseJsonText(res.data!, baseConfigUrl: trimmed);
  }

  /// 解析 TVBox 配置 JSON 文本
  TvBoxImportResult parseJsonText(String rawText, {String? baseConfigUrl}) {
    final cleaned = stripJsonComments(rawText).trim();
    if (cleaned.isEmpty) {
      throw const FormatException('TVBox 配置内容为空');
    }

    final decoded = jsonDecode(cleaned);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('TVBox 配置顶层必须是 JSON 对象（包含 sites 数组）');
    }

    final sites = decoded['sites'];
    if (sites is! List<dynamic>) {
      throw const FormatException('未在配置中找到 sites 站点数组');
    }

    final plugins = <PluginManifest>[];
    final seenKeys = <String>{};
    var cmsCount = 0;
    var t4Count = 0;
    var jsCount = 0;
    var skippedJar = 0;
    var skippedOther = 0;

    String resolveRelativeUrl(String target) {
      final t = target.trim();
      if (t.isEmpty) return '';
      if (t.startsWith('http://') || t.startsWith('https://')) return t;
      if (baseConfigUrl != null && baseConfigUrl.trim().isNotEmpty) {
        try {
          return Uri.parse(baseConfigUrl.trim()).resolve(t).toString();
        } catch (_) {}
      }
      return t;
    }

    for (final rawSite in sites) {
      if (rawSite is! Map<String, dynamic>) continue;
      final type = (rawSite['type'] is num)
          ? (rawSite['type'] as num).toInt()
          : int.tryParse(rawSite['type']?.toString() ?? '') ?? -1;
      final api = (rawSite['api'] ?? '').toString().trim();
      final name = (rawSite['name'] ?? rawSite['key'] ?? '').toString().trim();
      final ext = (rawSite['ext'] ?? '').toString().trim();
      final searchable = rawSite['searchable'];

      // 跳过明确标记不可搜索的站点
      if (searchable == 0 || searchable == false) {
        skippedOther++;
        continue;
      }
      if (name.isEmpty) {
        skippedOther++;
        continue;
      }

      // 1. TVBox type=4 远程 HTTP API 源
      if (type == 4 && (api.startsWith('http://') || api.startsWith('https://'))) {
        final dedupKey = 't4:$api:$ext';
        if (!seenKeys.add(dedupKey)) continue;

        final key = (rawSite['key'] ?? name).toString().trim();
        final idHash = sha256.convert(utf8.encode('tvbox_t4:$key:$api:$ext')).toString().substring(0, 10);
        plugins.add(
          PluginManifest(
            id: 't4_$idHash',
            name: name,
            version: '1.0.0',
            apiLevel: 1,
            engine: PluginEngineType.tvboxT4,
            baseUrl: api,
            categories: const <MediaCategory>[
              MediaCategory.movie,
              MediaCategory.tv,
              MediaCategory.anime,
              MediaCategory.variety,
            ],
            author: 'TVBox T4',
            description: 'TVBox type=4 远程 API 源',
            enabled: true,
            priority: 110 + plugins.length,
            config: <String, dynamic>{
              if (ext.isNotEmpty) 'ext': ext,
            },
          ),
        );
        t4Count++;
        continue;
      }

      // 2. TVBox type=3 中的 DRPY2 / CatVodOpen 跨平台 JS 规则站点（非安卓 .jar）
      if (type == 3) {
        final apiLower = api.toLowerCase();
        final extLower = ext.toLowerCase();
        final extIsJsFile = extLower.endsWith('.js') || extLower.contains('.js?');
        final apiIsJsFile = apiLower.endsWith('.js') || apiLower.contains('.js?');
        final isJsSite = extIsJsFile || apiIsJsFile || apiLower.contains('drpy');
        if (isJsSite) {
          final rawScriptTarget = extIsJsFile ? ext : api;
          final resolvedScriptUrl = resolveRelativeUrl(rawScriptTarget);
          if (resolvedScriptUrl.startsWith('http://') || resolvedScriptUrl.startsWith('https://')) {
            final extraExt = (!extIsJsFile && ext.isNotEmpty) ? ext : '';
            final dedupKey = 'js:$resolvedScriptUrl:$extraExt';
            if (!seenKeys.add(dedupKey)) continue;

            final isCatVod = apiLower.contains('_open.js') ||
                resolvedScriptUrl.toLowerCase().contains('_open.js');
            final idHash = sha256
                .convert(utf8.encode('tvbox_js:$name:$resolvedScriptUrl:$extraExt'))
                .toString()
                .substring(0, 10);
            plugins.add(
              PluginManifest(
                id: 'js_$idHash',
                name: name,
                version: '1.0.0',
                apiLevel: 1,
                engine: PluginEngineType.jsRule,
                baseUrl: '',
                categories: const <MediaCategory>[
                  MediaCategory.movie,
                  MediaCategory.tv,
                  MediaCategory.anime,
                  MediaCategory.variety,
                ],
                author: isCatVod ? 'CatVodOpen JS' : 'DRPY2 JS',
                description: isCatVod ? 'CatVodOpen 跨平台 JS 规则' : 'TVBox / DRPY2 跨平台 JS 规则',
                enabled: true,
                priority: 115 + plugins.length,
                config: <String, dynamic>{
                  'jsMode': isCatVod ? 'catvod' : 'drpy',
                  'scriptUrl': resolvedScriptUrl,
                  if (extraExt.isNotEmpty) 'ext': extraExt,
                },
              ),
            );
            jsCount++;
            continue;
          }
        }
        skippedJar++;
        continue;
      }

      // 3. 标准 CMS XML (type=0) 与 CMS JSON (type=1)
      if ((type == 0 || type == 1) &&
          (api.startsWith('http://') || api.startsWith('https://'))) {
        final dedupKey = 'cms:$api';
        if (!seenKeys.add(dedupKey)) continue;

        final key = (rawSite['key'] ?? name).toString().trim();
        final idHash = sha256.convert(utf8.encode('tvbox:$key:$api')).toString().substring(0, 10);

        plugins.add(
          PluginManifest(
            id: 'tvbox_$idHash',
            name: name,
            version: '1.0.0',
            apiLevel: 1,
            engine: PluginEngineType.cmsJson,
            baseUrl: api,
            categories: const <MediaCategory>[
              MediaCategory.movie,
              MediaCategory.tv,
              MediaCategory.anime,
              MediaCategory.variety,
            ],
            author: 'TVBox 导入',
            description: type == 0 ? 'TVBox CMS XML 源' : 'TVBox CMS JSON 源',
            enabled: true,
            priority: 120 + plugins.length,
            config: <String, dynamic>{
              'sourceFormat': type == 0 ? 'tvbox_xml' : 'tvbox_json',
              'searchPath': '?ac=detail&wd=@keyword',
              'detailPath': '?ac=detail&ids=@id',
              'preferredRoutes': const <String>['m3u8', 'mp4'],
            },
          ),
        );
        cmsCount++;
      } else {
        skippedOther++;
      }
    }

    return TvBoxImportResult(
      plugins: plugins,
      cmsCount: cmsCount,
      t4Count: t4Count,
      jsCount: jsCount,
      skippedJarCount: skippedJar,
      skippedUnsupportedCount: skippedOther,
    );
  }

  /// 安全去除 TVBox JSON 中的单行 `//` 注释（严格忽略字符串字面量内的 `http://`）
  static String stripJsonComments(String input) {
    final out = StringBuffer();
    final lines = input.split('\n');
    for (final line in lines) {
      var inString = false;
      var escaped = false;
      var cutPos = line.length;
      for (var i = 0; i < line.length; i++) {
        final ch = line[i];
        if (escaped) {
          escaped = false;
          continue;
        }
        if (ch == r'\') {
          escaped = true;
          continue;
        }
        if (ch == '"') {
          inString = !inString;
          continue;
        }
        if (!inString && ch == '/' && i + 1 < line.length && line[i + 1] == '/') {
          cutPos = i;
          break;
        }
      }
      out.writeln(line.substring(0, cutPos));
    }
    return out.toString();
  }
}
