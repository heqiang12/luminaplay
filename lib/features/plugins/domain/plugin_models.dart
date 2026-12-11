import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../../core/models/media_models.dart';

/// 插件引擎类型枚举
enum PluginEngineType {
  cmsJson('cms_json', 'CMS JSON/XML'),
  xpath('xpath', 'XPath 网页'),
  tvboxT4('tvbox_t4', 'TVBox T4 远程 API'),
  jsRule('js_rule', 'JS 规则 (DRPY/CatVod)'),
  quarkPanSearch('quark_pan_search', '夸克网盘影视源'),
  alistWebdav('alist_webdav', 'AList / WebDAV'),
  staticCatalog('static_catalog', '内置直连源');

  const PluginEngineType(this.code, this.label);

  final String code;
  final String label;

  static PluginEngineType fromCode(String? code) {
    return PluginEngineType.values.firstWhere(
      (e) => e.code == code,
      orElse: () => PluginEngineType.cmsJson,
    );
  }
}

/// 根据规则名称生成稳定唯一 ID（兼容不含 id 字段的 Kazumi 规则）
String deriveKazumiPluginId(String name) {
  final digest = sha256.convert(utf8.encode('kazumi:${name.trim()}')).toString();
  return 'kazumi_${digest.substring(0, 12)}';
}

/// 根据 JS 规则名称或来源链接生成稳定唯一 ID
String deriveJsRulePluginId(String key) {
  final digest = sha256.convert(utf8.encode('jsrule:${key.trim()}')).toString();
  return 'js_${digest.substring(0, 12)}';
}

/// 单条插件规则描述模型（同时原生兼容星幕规范与 Kazumi JSON 规则格式）
class PluginManifest {
  const PluginManifest({
    required this.id,
    required this.name,
    required this.version,
    required this.apiLevel,
    required this.engine,
    required this.baseUrl,
    this.categories = const <MediaCategory>[
      MediaCategory.movie,
      MediaCategory.tv,
      MediaCategory.anime,
    ],
    this.author = '',
    this.description = '',
    this.enabled = true,
    this.priority = 100,
    this.groups = const <String>[],
    this.headers = const <String, String>{},
    this.playHeaders = const <String, String>{},
    this.config = const <String, dynamic>{},
  });

  final String id;
  final String name;
  final String version;
  final int apiLevel;
  final PluginEngineType engine;
  final String baseUrl;
  final List<MediaCategory> categories;
  final String author;
  final String description;
  final bool enabled;
  final int priority;
  final List<String> groups;
  final Map<String, String> headers;
  final Map<String, String> playHeaders;
  final Map<String, dynamic> config;

  PluginManifest copyWith({
    String? id,
    String? name,
    String? version,
    int? apiLevel,
    PluginEngineType? engine,
    String? baseUrl,
    List<MediaCategory>? categories,
    String? author,
    String? description,
    bool? enabled,
    int? priority,
    List<String>? groups,
    Map<String, String>? headers,
    Map<String, String>? playHeaders,
    Map<String, dynamic>? config,
  }) {
    return PluginManifest(
      id: id ?? this.id,
      name: name ?? this.name,
      version: version ?? this.version,
      apiLevel: apiLevel ?? this.apiLevel,
      engine: engine ?? this.engine,
      baseUrl: baseUrl ?? this.baseUrl,
      categories: categories ?? this.categories,
      author: author ?? this.author,
      description: description ?? this.description,
      enabled: enabled ?? this.enabled,
      priority: priority ?? this.priority,
      groups: groups ?? this.groups,
      headers: headers ?? this.headers,
      playHeaders: playHeaders ?? this.playHeaders,
      config: config ?? this.config,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'version': version,
        'apiLevel': apiLevel,
        'engine': engine.code,
        'categories': categories.map((e) => e.code).toList(),
        'author': author,
        'description': description,
        'baseUrl': baseUrl,
        'enabled': enabled,
        'priority': priority,
        'groups': groups,
        'headers': headers,
        'playHeaders': playHeaders,
        'config': config,
      };

  String toPrettyJson() => const JsonEncoder.withIndent('  ').convert(toJson());

  /// 自动识别星幕标准 JSON 与 Kazumi 原生规则 JSON（baseURL / searchURL / searchList / searchName / chapterResult）
  factory PluginManifest.fromJson(Map<String, dynamic> json) {
    final name = (json['name'] ?? '').toString().trim();
    if (name.isEmpty) {
      throw const FormatException('插件规则缺少必填字段 name');
    }

    final isKazumiFormat = !json.containsKey('engine') &&
        (json.containsKey('searchList') ||
            json.containsKey('searchResult') ||
            json.containsKey('chapterRoads') ||
            json.containsKey('chapterResult'));

    if (isKazumiFormat) {
      return _fromKazumiJson(json, name);
    }

    // 自动兼容单条 TVBox type=4 站点对象粘贴导入
    final rawType = (json['type'] is num)
        ? (json['type'] as num).toInt()
        : int.tryParse(json['type']?.toString() ?? '');
    if (!json.containsKey('engine') && rawType == 4) {
      final apiUrl = (json['api'] ?? json['baseUrl'] ?? '').toString().trim();
      if (apiUrl.startsWith('http://') || apiUrl.startsWith('https://')) {
        final key = (json['key'] ?? name).toString().trim();
        final idHash = sha256.convert(utf8.encode('tvbox_t4:$key:$apiUrl')).toString().substring(0, 10);
        return PluginManifest(
          id: 't4_$idHash',
          name: name,
          version: (json['version'] ?? '1.0.0').toString(),
          apiLevel: 1,
          engine: PluginEngineType.tvboxT4,
          baseUrl: apiUrl,
          categories: const <MediaCategory>[
            MediaCategory.movie,
            MediaCategory.tv,
            MediaCategory.anime,
            MediaCategory.variety,
          ],
          author: (json['author'] ?? 'TVBox T4').toString(),
          description: (json['description'] ?? 'TVBox type=4 远程 API 源').toString(),
          enabled: json['enabled'] is bool ? json['enabled'] as bool : true,
          priority: (json['priority'] is num) ? (json['priority'] as num).toInt() : 100,
          config: <String, dynamic>{
            if (json['ext'] != null && json['ext'].toString().trim().isNotEmpty)
              'ext': json['ext'].toString().trim(),
          },
        );
      }
    }

    final id = (json['id'] ?? '').toString().trim();
    if (id.isEmpty) {
      throw const FormatException('插件规则缺少必填字段 id');
    }

    Map<String, String> parseStringMap(dynamic raw) {
      if (raw is! Map) return const <String, String>{};
      return raw.map((k, v) => MapEntry<String, String>(k.toString(), v.toString()));
    }

    final rawCategories = json['categories'] as List<dynamic>?;
    final categories = rawCategories == null || rawCategories.isEmpty
        ? const <MediaCategory>[MediaCategory.movie, MediaCategory.tv, MediaCategory.anime]
        : rawCategories.map((e) => MediaCategory.fromCode(e.toString())).toList();

    return PluginManifest(
      id: id,
      name: name,
      version: (json['version'] ?? '1.0.0').toString(),
      apiLevel: (json['apiLevel'] is num)
          ? (json['apiLevel'] as num).toInt()
          : int.tryParse(json['api']?.toString() ?? '1') ?? 1,
      engine: PluginEngineType.fromCode(json['engine']?.toString()),
      baseUrl: (json['baseUrl'] ?? json['baseURL'] ?? '').toString().trim(),
      categories: categories,
      author: (json['author'] ?? '').toString(),
      description: (json['description'] ?? '').toString(),
      enabled: json['enabled'] is bool ? json['enabled'] as bool : true,
      priority: (json['priority'] is num) ? (json['priority'] as num).toInt() : 100,
      groups: (json['groups'] as List<dynamic>? ?? const <dynamic>[])
          .map((e) => e.toString().trim())
          .where((e) => e.isNotEmpty)
          .toSet()
          .toList(),
      headers: parseStringMap(json['headers']),
      playHeaders: parseStringMap(json['playHeaders']),
      config: json['config'] is Map<String, dynamic>
          ? Map<String, dynamic>.from(json['config'] as Map<String, dynamic>)
          : const <String, dynamic>{},
    );
  }

  static PluginManifest _fromKazumiJson(Map<String, dynamic> json, String name) {
    final baseUrl = (json['baseURL'] ?? json['baseUrl'] ?? '').toString().trim();
    final referer = (json['referer'] ?? '').toString().trim();
    final userAgent = (json['userAgent'] ?? '').toString().trim();
    final usePost = json['usePost'] == true;

    final reqHeaders = <String, String>{};
    final playHeaders = <String, String>{};
    if (referer.isNotEmpty) {
      reqHeaders['Referer'] = referer;
      playHeaders['Referer'] = referer;
    } else if (baseUrl.isNotEmpty) {
      playHeaders['Referer'] = baseUrl.endsWith('/') ? baseUrl : '$baseUrl/';
    }
    if (userAgent.isNotEmpty) {
      reqHeaders['User-Agent'] = userAgent;
      playHeaders['User-Agent'] = userAgent;
    }

    final typeStr = (json['type'] ?? 'anime').toString().toLowerCase();
    final categories = typeStr == 'anime'
        ? const <MediaCategory>[MediaCategory.anime]
        : const <MediaCategory>[MediaCategory.movie, MediaCategory.tv, MediaCategory.anime];

    return PluginManifest(
      id: (json['id']?.toString().trim().isNotEmpty ?? false)
          ? json['id'].toString().trim()
          : deriveKazumiPluginId(name),
      name: name,
      version: (json['version'] ?? '1.0').toString(),
      apiLevel: 1,
      engine: PluginEngineType.xpath,
      baseUrl: baseUrl,
      categories: categories,
      author: (json['author'] ?? 'KazumiRules').toString(),
      description: (json['description'] ?? 'Kazumi 兼容 XPath 规则').toString(),
      enabled: json['enabled'] is bool ? json['enabled'] as bool : true,
      priority: (json['priority'] is num) ? (json['priority'] as num).toInt() : 100,
      headers: reqHeaders,
      playHeaders: playHeaders,
      config: <String, dynamic>{
        'sourceFormat': 'kazumi',
        'kazumiApi': (json['api'] ?? '1').toString(),
        'searchUrl': (json['searchURL'] ?? json['searchUrl'] ?? '').toString().trim(),
        'searchMethod': usePost ? 'POST' : 'GET',
        'searchList': (json['searchList'] ?? '').toString().trim(),
        'searchTitle': (json['searchName'] ?? json['searchTitle'] ?? './/a/text()').toString().trim(),
        'searchLink': (json['searchResult'] ?? json['searchLink'] ?? './/a/@href').toString().trim(),
        'chapterRoads': (json['chapterRoads'] ?? '').toString().trim(),
        'chapterResult': (json['chapterResult'] ?? '').toString().trim(),
        'useNativePlayer': json['useNativePlayer'] == true,
      },
    );
  }

  /// 从原始 JS 脚本（DRPY `var rule = {...}` 或标准 JS 规则）快速封装为可持久化插件清单
  factory PluginManifest.fromJsScript({
    required String script,
    String? fallbackName,
    String? sourceUrl,
    String? idOverride,
    bool enabled = true,
  }) {
    final trimmed = script.trim();
    if (trimmed.isEmpty) {
      throw const FormatException('JS 规则脚本内容不能为空');
    }

    String extractQuotedField(List<String> keys) {
      for (final key in keys) {
        final match = RegExp(
          '(?:["\']?)$key(?:["\']?)\\s*:\\s*(["\'])(.*?)\\1',
          multiLine: true,
        ).firstMatch(trimmed);
        if (match != null) {
          final value = (match.group(2) ?? '').trim();
          if (value.isNotEmpty) return value;
        }
      }
      return '';
    }

    final parsedTitle = extractQuotedField(const <String>['title', 'name']);
    final parsedHost = extractQuotedField(const <String>['host', 'baseUrl', 'baseURL']);
    final cleanFallback = (fallbackName ?? '')
        .replaceFirst(RegExp(r'\.js$', caseSensitive: false), '')
        .trim();
    final name = parsedTitle.isNotEmpty
        ? parsedTitle
        : (cleanFallback.isNotEmpty ? cleanFallback : '自定义 JS 规则');

    final isDrpy = RegExp(r'\bvar\s+rule\s*=|\brule\s*=\s*\{').hasMatch(trimmed);
    final keySeed = (sourceUrl != null && sourceUrl.trim().isNotEmpty)
        ? sourceUrl.trim()
        : '$name:$parsedHost';

    return PluginManifest(
      id: (idOverride != null && idOverride.trim().isNotEmpty)
          ? idOverride.trim()
          : deriveJsRulePluginId(keySeed),
      name: name,
      version: '1.0.0',
      apiLevel: 1,
      engine: PluginEngineType.jsRule,
      baseUrl: parsedHost,
      categories: const <MediaCategory>[
        MediaCategory.movie,
        MediaCategory.tv,
        MediaCategory.anime,
        MediaCategory.variety,
      ],
      author: isDrpy ? 'DRPY JS' : 'JS 规则',
      description: isDrpy ? '跨平台 DRPY JS 规则' : '跨平台标准 JS 规则',
      enabled: enabled,
      priority: 105,
      playHeaders: parsedHost.isNotEmpty
          ? <String, String>{
              'Referer': parsedHost.endsWith('/') ? parsedHost : '$parsedHost/',
            }
          : const <String, String>{},
      config: <String, dynamic>{
        'jsMode': isDrpy ? 'drpy' : 'standard',
        'script': trimmed,
        if (sourceUrl != null && sourceUrl.trim().isNotEmpty) 'scriptUrl': sourceUrl.trim(),
      },
    );
  }
}

/// 远程规则仓库 index.json 中的单条规则索引
class RemotePluginIndexEntry {
  const RemotePluginIndexEntry({
    required this.id,
    required this.name,
    required this.version,
    required this.apiLevel,
    required this.engine,
    required this.file,
    this.categories = const <String>[],
    this.author = '',
    this.description = '',
    this.sha256 = '',
    this.inlineManifest,
  });

  final String id;
  final String name;
  final String version;
  final int apiLevel;
  final PluginEngineType engine;
  final String file;
  final List<String> categories;
  final String author;
  final String description;
  final String sha256;

  /// 当订阅地址本身就是单条规则 JSON 时直接内联携带，点击安装无需二次下载
  final PluginManifest? inlineManifest;

  factory RemotePluginIndexEntry.fromJson(Map<String, dynamic> json) {
    return RemotePluginIndexEntry(
      id: (json['id'] ?? '').toString().trim(),
      name: (json['name'] ?? '').toString().trim(),
      version: (json['version'] ?? '1.0.0').toString(),
      apiLevel: (json['apiLevel'] is num) ? (json['apiLevel'] as num).toInt() : 1,
      engine: PluginEngineType.fromCode(json['engine']?.toString()),
      file: (json['file'] ?? '').toString().trim(),
      categories: (json['categories'] as List<dynamic>? ?? const <dynamic>[])
          .map((e) => e.toString())
          .toList(),
      author: (json['author'] ?? '').toString(),
      description: (json['description'] ?? '').toString(),
      sha256: (json['sha256'] ?? '').toString().trim().toLowerCase(),
    );
  }

  /// 兼容 KazumiRules 顶层数组中的单条索引（如 { "name": "xxx", "version": "1.2", "api": "5" }）
  factory RemotePluginIndexEntry.fromKazumiIndexJson(Map<String, dynamic> json) {
    final name = (json['name'] ?? '').toString().trim();
    return RemotePluginIndexEntry(
      id: deriveKazumiPluginId(name),
      name: name,
      version: (json['version'] ?? '1.0').toString(),
      apiLevel: 1,
      engine: PluginEngineType.xpath,
      file: '${Uri.encodeComponent(name)}.json',
      categories: const <String>['anime'],
      author: (json['author'] ?? 'KazumiRules').toString(),
      description: 'Kazumi 规则仓库条目 (API ${json['api'] ?? '1'})',
    );
  }
}

/// 远程规则仓库总清单 index.json（同时支持星幕对象格式与 KazumiRules 顶层数组格式）
class RemotePluginIndex {
  const RemotePluginIndex({
    required this.schemaVersion,
    required this.updatedAt,
    required this.plugins,
  });

  final int schemaVersion;
  final String updatedAt;
  final List<RemotePluginIndexEntry> plugins;

  factory RemotePluginIndex.fromDynamic(dynamic decoded) {
    if (decoded is List<dynamic>) {
      // KazumiRules 标准格式：顶层直接是数组
      final entries = decoded
          .whereType<Map<String, dynamic>>()
          .map(RemotePluginIndexEntry.fromKazumiIndexJson)
          .where((e) => e.name.isNotEmpty)
          .toList();
      return RemotePluginIndex(
        schemaVersion: 1,
        updatedAt: '',
        plugins: entries,
      );
    }
    if (decoded is Map<String, dynamic>) {
      // 标准星幕仓库清单：包含 plugins 数组
      if (decoded['plugins'] is List<dynamic>) {
        return RemotePluginIndex.fromJson(decoded);
      }
      // 兼容用户误将单条规则文件 URL（例如 1ANI.json）填入订阅仓库的情况：自动包装为单条目商店
      if ((decoded['name']?.toString().trim().isNotEmpty ?? false) &&
          (decoded.containsKey('engine') ||
              decoded.containsKey('searchList') ||
              decoded.containsKey('baseURL') ||
              decoded.containsKey('baseUrl'))) {
        final manifest = PluginManifest.fromJson(decoded);
        return RemotePluginIndex(
          schemaVersion: 1,
          updatedAt: '',
          plugins: <RemotePluginIndexEntry>[
            RemotePluginIndexEntry(
              id: manifest.id,
              name: manifest.name,
              version: manifest.version,
              apiLevel: manifest.apiLevel,
              engine: manifest.engine,
              file: '',
              categories: manifest.categories.map((e) => e.code).toList(),
              author: manifest.author,
              description: manifest.description.isNotEmpty
                  ? manifest.description
                  : '单条规则文件（自动识别）',
              inlineManifest: manifest,
            ),
          ],
        );
      }
      return RemotePluginIndex.fromJson(decoded);
    }
    throw const FormatException('无法识别的远程 index.json 仓库格式');
  }

  factory RemotePluginIndex.fromJson(Map<String, dynamic> json) {
    final list = (json['plugins'] as List<dynamic>? ?? const <dynamic>[])
        .whereType<Map<String, dynamic>>()
        .map(RemotePluginIndexEntry.fromJson)
        .where((e) => e.id.isNotEmpty && e.file.isNotEmpty)
        .toList();
    return RemotePluginIndex(
      schemaVersion: (json['schemaVersion'] is num) ? (json['schemaVersion'] as num).toInt() : 1,
      updatedAt: (json['updatedAt'] ?? '').toString(),
      plugins: list,
    );
  }
}

/// 远程规则增量检查/热更新结果汇总
class PluginUpdateReport {
  const PluginUpdateReport({
    this.checkedRepos = 0,
    this.updatedIds = const <String>[],
    this.skippedIncompatibleIds = const <String>[],
    this.errors = const <String>[],
  });

  final int checkedRepos;
  final List<String> updatedIds;
  final List<String> skippedIncompatibleIds;
  final List<String> errors;

  bool get hasUpdates => updatedIds.isNotEmpty;
}
