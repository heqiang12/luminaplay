import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';

import '../../../core/models/media_models.dart';
import '../domain/plugin_models.dart';
import '../engines/aes_cipher.dart';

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
/// - 自动使用 `okhttp/3.15` User-Agent 拉取配置，兼容校验 UA 的 TVBox 订阅链接
/// - 自动解码三大常见伪装/加密格式：
///   1. 图片隐写 Base64（`<JPEG/PNG 二进制>**<Base64 JSON>`，如饭太硬等接口）
///   2. TVBox 标准 `2423...2324` AES-128-CBC 十六进制加密壳
///   3. 裸 Base64 JSON 订阅文本
/// - 支持多仓索引（`urls` 数组）自动追踪首个可用子仓
/// - 支持导入 `type=0` (CMS XML)、`type=1` (CMS JSON)、`type=4` (T4 远程 API) 与 `type=3` (DRPY2 / CatVodOpen 跨平台 JS)
/// - 明确识别并跳过仅限安卓 JVM 执行的 `.jar` / `csp_*` 爬虫站点，避免跨端报错
class TvBoxConfigImporter {
  const TvBoxConfigImporter();

  static const String _tvBoxUserAgent = 'okhttp/3.15';

  /// 从远程 URL 拉取并解析 TVBox 配置（支持图片隐写 Base64、AES 加密与多仓自动展开）
  Future<TvBoxImportResult> fetchAndParseFromUrl(
    Dio dio,
    String url, {
    int maxDepth = 1,
  }) async {
    final trimmed = url.trim();
    if (trimmed.isEmpty) {
      throw const FormatException('TVBox 配置链接不能为空');
    }
    final res = await dio.get<List<int>>(
      trimmed,
      options: Options(
        responseType: ResponseType.bytes,
        headers: const <String, String>{
          'User-Agent': _tvBoxUserAgent,
          'Accept': '*/*',
        },
      ),
    );
    if (res.statusCode != 200 || res.data == null || res.data!.isEmpty) {
      throw Exception('拉取 TVBox 配置失败 (HTTP ${res.statusCode})');
    }

    final decodedJsonText = decodeRawPayloadBytes(res.data!);
    final cleaned = stripJsonComments(decodedJsonText).trim();
    if (cleaned.isEmpty) {
      throw const FormatException('TVBox 配置内容为空');
    }

    final decoded = jsonDecode(cleaned);
    if (decoded is Map<String, dynamic> &&
        decoded['sites'] is! List &&
        decoded['urls'] is List &&
        maxDepth > 0) {
      // 多仓目录配置：自动尝试追踪首个可用子仓
      final urls = decoded['urls'] as List<dynamic>;
      for (final entry in urls.whereType<Map<dynamic, dynamic>>()) {
        final subUrl = (entry['url'] ?? '').toString().trim();
        if (subUrl.startsWith('http://') || subUrl.startsWith('https://')) {
          try {
            return await fetchAndParseFromUrl(dio, subUrl, maxDepth: maxDepth - 1);
          } catch (_) {
            continue;
          }
        }
      }
      throw const FormatException('多仓配置中的所有子仓链接均无法拉取');
    }

    return parseJsonText(decodedJsonText, baseConfigUrl: trimmed);
  }

  /// 将原始响应字节自动解包为可读 JSON 文本（支持明文 UTF-8、图片隐写 `**` Base64、TVBox AES 十六进制加密、裸 Base64）
  static String decodeRawPayloadBytes(List<int> rawBytes) {
    if (rawBytes.isEmpty) return '';

    // 1. 先检查是否为二进制图片隐写 `**<Base64>`（直接按字节搜索 0x2A 0x2A，避免 JPEG 头部破坏 UTF-8 解码）
    final stegoDecoded = _tryDecodeStegoBase64Bytes(rawBytes);
    if (stegoDecoded != null) {
      return stegoDecoded;
    }

    // 2. 尝试 UTF-8 文本解码后走文本级解包（明文 JSON / `2423...2324` AES 加密 / 文本 `**` / 裸 Base64）
    final text = utf8.decode(rawBytes, allowMalformed: true).trim();
    return decodeRawPayloadText(text);
  }

  /// 将字符串形式的配置负载解包为明文 JSON（供直接粘贴配置文本或单元测试使用）
  static String decodeRawPayloadText(String rawText) {
    final trimmed = rawText.trim();
    if (trimmed.isEmpty) return '';

    // 1. 已经是明文 JSON 或带 `//` 注释的 JSON
    if (trimmed.startsWith('{') || trimmed.startsWith('//')) {
      return trimmed;
    }

    // 2. TVBox 标准 AES-128-CBC 十六进制加密壳（以 `2423` 即 `$#` 开头并包含 `2324` 即 `#$`）
    final aesDecoded = _tryDecodeTvBoxAesHex(trimmed);
    if (aesDecoded != null) {
      return aesDecoded;
    }

    // 3. 文本前缀 + `**` + Base64
    final starIdx = trimmed.indexOf('**');
    if (starIdx >= 0) {
      final candidate = _tryDecodeBase64ToJsonText(trimmed.substring(starIdx + 2));
      if (candidate != null) return candidate;
    }

    // 4. 裸 Base64 编码的 JSON
    final bareB64 = _tryDecodeBase64ToJsonText(trimmed);
    if (bareB64 != null) return bareB64;

    return trimmed;
  }

  static String? _tryDecodeStegoBase64Bytes(List<int> bytes) {
    // 仅在文件头不是 `{` 且不是 `//` 时尝试图片/二进制隐写扫描
    var firstNonWs = 0;
    while (firstNonWs < bytes.length &&
        (bytes[firstNonWs] == 0x20 ||
            bytes[firstNonWs] == 0x0A ||
            bytes[firstNonWs] == 0x0D ||
            bytes[firstNonWs] == 0x09)) {
      firstNonWs++;
    }
    if (firstNonWs < bytes.length && bytes[firstNonWs] == 0x7B) {
      return null; // 以 '{' 开头，直接走明文路径
    }

    // 倒序或正序定位 `**`（0x2A, 0x2A），尝试把其后内容当作 Base64 解码
    for (var i = 0; i < bytes.length - 2; i++) {
      if (bytes[i] == 0x2A && bytes[i + 1] == 0x2A) {
        final tailBytes = bytes.sublist(i + 2);
        final tailAscii = latin1.decode(tailBytes, allowInvalid: true);
        final decoded = _tryDecodeBase64ToJsonText(tailAscii);
        if (decoded != null) return decoded;
      }
    }
    return null;
  }

  static String? _tryDecodeBase64ToJsonText(String raw) {
    final cleaned = raw.replaceAll(RegExp(r'\s+'), '');
    if (cleaned.length < 16) return null;
    if (!RegExp(r'^[A-Za-z0-9+/=_-]+$').hasMatch(cleaned)) return null;
    try {
      final normalized = base64.normalize(cleaned.replaceAll('-', '+').replaceAll('_', '/'));
      final text = utf8.decode(base64Decode(normalized), allowMalformed: false).trim();
      if (text.startsWith('{') || text.startsWith('//') || text.contains('"sites"')) {
        return text;
      }
    } catch (_) {}
    return null;
  }

  /// 解码 TVBox 常见 AES-128-CBC 十六进制加密壳：`2423<hex(key)>2324<hex(ciphertext)><hex(iv, 26 hex chars)>`
  static String? _tryDecodeTvBoxAesHex(String raw) {
    final hex = raw.replaceAll(RegExp(r'\s+'), '').toLowerCase();
    if (!hex.startsWith('2423') || hex.length < 64) return null;
    final keyEndIdx = hex.indexOf('2324', 4);
    if (keyEndIdx <= 4) return null;
    final bodyStart = keyEndIdx + 4;
    if (hex.length - bodyStart <= 26) return null;

    try {
      final keyHex = hex.substring(4, keyEndIdx);
      final ivHex = hex.substring(hex.length - 26);
      final cipherHex = hex.substring(bodyStart, hex.length - 26);
      if (cipherHex.isEmpty || cipherHex.length % 2 != 0) return null;

      final rawKeyStr = utf8.decode(AesCipher.hexToBytes(keyHex));
      final rawIvStr = utf8.decode(AesCipher.hexToBytes(ivHex));
      final paddedKey = rawKeyStr.padRight(16, '0').substring(0, 16);
      final paddedIv = rawIvStr.padRight(16, '0').substring(0, 16);

      final plainBytes = AesCipher.decryptBytes(
        ciphertext: AesCipher.hexToBytes(cipherHex),
        key: Uint8List.fromList(utf8.encode(paddedKey)),
        iv: Uint8List.fromList(utf8.encode(paddedIv)),
        mode: 'CBC',
        padding: 'Pkcs7',
      );
      final text = utf8.decode(plainBytes, allowMalformed: false).trim();
      if (text.startsWith('{') || text.startsWith('//') || text.contains('"sites"')) {
        return text;
      }
    } catch (_) {}
    return null;
  }

  /// 解析 TVBox 配置 JSON 文本（也自动兼容直接粘贴 `**` Base64 或 `2423...2324` 加密文本）
  TvBoxImportResult parseJsonText(String rawText, {String? baseConfigUrl}) {
    final unpacked = decodeRawPayloadText(rawText);
    final cleaned = stripJsonComments(unpacked).trim();
    if (cleaned.isEmpty) {
      throw const FormatException('TVBox 配置内容为空');
    }

    final decoded = jsonDecode(cleaned);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('TVBox 配置顶层必须是 JSON 对象（包含 sites 数组）');
    }

    final sites = decoded['sites'];
    if (sites is! List<dynamic>) {
      if (decoded['urls'] is List<dynamic> && (decoded['urls'] as List).isNotEmpty) {
        final first = (decoded['urls'] as List).first;
        final hintUrl = first is Map ? (first['url'] ?? '').toString() : '';
        throw FormatException(
          '检测到这是 TVBox 多仓目录配置，请改用远程链接导入（自动展开子仓）${hintUrl.isNotEmpty ? '，或直接导入子仓：$hintUrl' : ''}',
        );
      }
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
