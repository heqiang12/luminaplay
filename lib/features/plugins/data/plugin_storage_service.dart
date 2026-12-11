import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../../core/constants/app_constants.dart';
import '../domain/plugin_models.dart';

typedef SeedAssetLoader = Future<List<String>> Function();

/// 插件规则本地持久化服务（沿用 Kazumi 架构：首次从只读 assets 释放至可读写 plugins/v2/plugins.json）
class PluginStorageService {
  PluginStorageService({
    required this.storageDirectory,
    SeedAssetLoader? seedLoader,
  }) : _seedLoader = seedLoader ?? _defaultAssetSeedLoader;

  final Directory storageDirectory;
  final SeedAssetLoader _seedLoader;

  /// 使用应用默认支持目录创建持久化服务
  static Future<PluginStorageService> openDefault() async {
    final appDir = await getApplicationSupportDirectory();
    return PluginStorageService(storageDirectory: appDir);
  }

  File get pluginsFile => File(p.join(storageDirectory.path, 'plugins', 'v2', 'plugins.json'));

  /// 初始化并加载本地全部插件（首次启动时自动释放 assets/plugins 种子模板）
  Future<List<PluginManifest>> loadAll() async {
    final file = pluginsFile;
    if (!await file.exists()) {
      final seeds = await _loadBuiltInSeeds();
      await saveAll(seeds);
      return seeds;
    }

    try {
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) return const <PluginManifest>[];
      final decoded = jsonDecode(raw);
      if (decoded is! List<dynamic>) return const <PluginManifest>[];
      final list = decoded
          .whereType<Map<String, dynamic>>()
          .map(PluginManifest.fromJson)
          .toList()
        ..sort((a, b) => a.priority.compareTo(b.priority));
      return list;
    } catch (_) {
      return const <PluginManifest>[];
    }
  }

  /// 原子写入全部插件（先写临时文件再替换，避免写一半崩溃损坏规则文件）
  Future<void> saveAll(List<PluginManifest> plugins) async {
    final file = pluginsFile;
    if (!await file.parent.exists()) {
      await file.parent.create(recursive: true);
    }
    final sorted = List<PluginManifest>.from(plugins)
      ..sort((a, b) => a.priority.compareTo(b.priority));
    final payload = const JsonEncoder.withIndent('  ').convert(
      sorted.map((e) => e.toJson()).toList(),
    );

    final tmpFile = File('${file.path}.tmp');
    await tmpFile.writeAsString(payload, flush: true);
    if (await file.exists()) {
      await file.delete();
    }
    await tmpFile.rename(file.path);
  }

  /// 新增或覆盖单条规则（同 id 更新时默认保留用户现有开关状态）
  Future<List<PluginManifest>> upsertPlugin(
    PluginManifest incoming, {
    bool preserveLocalState = false,
  }) async {
    final current = await loadAll();
    final idx = current.indexWhere((e) => e.id == incoming.id);
    if (idx >= 0) {
      final existing = current[idx];
      current[idx] = preserveLocalState
          ? incoming.copyWith(
              enabled: existing.enabled,
              priority: existing.priority,
              groups: existing.groups,
            )
          : incoming;
    } else {
      current.add(incoming);
    }
    await saveAll(current);
    return current;
  }

  /// 从 JSON 文本导入单条或多条规则（支持单个对象、规则数组，以及 Kazumi 原生规则 JSON）
  Future<int> importFromJsonText(String rawJson) async {
    final decoded = jsonDecode(rawJson.trim());
    final toImport = <PluginManifest>[];
    if (decoded is Map<String, dynamic>) {
      toImport.add(PluginManifest.fromJson(decoded));
    } else if (decoded is List<dynamic>) {
      for (final item in decoded) {
        if (item is Map<String, dynamic>) {
          toImport.add(PluginManifest.fromJson(item));
        }
      }
    } else {
      throw const FormatException('JSON 顶层必须是规则对象或规则数组');
    }

    return importManifests(toImport);
  }

  /// 批量写入解析完成的规则列表（同 id 覆盖，新 id 追加）
  Future<int> importManifests(List<PluginManifest> toImport) async {
    if (toImport.isEmpty) return 0;
    final current = await loadAll();
    for (final incoming in toImport) {
      final idx = current.indexWhere((e) => e.id == incoming.id);
      if (idx >= 0) {
        final existing = current[idx];
        current[idx] = incoming.groups.isEmpty && existing.groups.isNotEmpty
            ? incoming.copyWith(groups: existing.groups)
            : incoming;
      } else {
        current.add(incoming);
      }
    }
    await saveAll(current);
    return toImport.length;
  }

  Future<List<PluginManifest>> toggleEnabled(String pluginId, bool enabled) async {
    final current = await loadAll();
    final updated = current
        .map((e) => e.id == pluginId ? e.copyWith(enabled: enabled) : e)
        .toList();
    await saveAll(updated);
    return updated;
  }

  /// 批量启停指定插件集合（用于按分组一键启用/禁用、一键禁用测活失败源）
  Future<List<PluginManifest>> setEnabledBatch(
    Iterable<String> pluginIds,
    bool enabled,
  ) async {
    final targetSet = pluginIds.toSet();
    final current = await loadAll();
    final updated = current
        .map((e) => targetSet.contains(e.id) ? e.copyWith(enabled: enabled) : e)
        .toList();
    await saveAll(updated);
    return updated;
  }

  /// 更新单条规则的自定义分组标签列表（自动去重清洗）
  Future<List<PluginManifest>> updateGroups(
    String pluginId,
    List<String> groups,
  ) async {
    final cleaned = groups.map((e) => e.trim()).where((e) => e.isNotEmpty).toSet().toList();
    final current = await loadAll();
    final updated = current
        .map((e) => e.id == pluginId ? e.copyWith(groups: cleaned) : e)
        .toList();
    await saveAll(updated);
    return updated;
  }

  /// 从所有规则中移除某个自定义分组标签（不删除规则本身）
  Future<List<PluginManifest>> removeGroupTag(String groupName) async {
    final target = groupName.trim();
    final current = await loadAll();
    final updated = current
        .map(
          (e) => e.groups.contains(target)
              ? e.copyWith(groups: e.groups.where((g) => g != target).toList())
              : e,
        )
        .toList();
    await saveAll(updated);
    return updated;
  }

  Future<List<PluginManifest>> deletePlugin(String pluginId) async {
    final current = await loadAll();
    current.removeWhere((e) => e.id == pluginId);
    await saveAll(current);
    return current;
  }

  Future<List<PluginManifest>> _loadBuiltInSeeds() async {
    final rawStrings = await _seedLoader();
    final list = <PluginManifest>[];
    for (final raw in rawStrings) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          list.add(PluginManifest.fromJson(decoded));
        }
      } catch (_) {
        // 忽略格式异常的种子文件，保证启动安全
      }
    }
    return list;
  }

  static Future<List<String>> _defaultAssetSeedLoader() async {
    final results = <String>[];
    for (final assetPath in AppConstants.builtInPluginAssets) {
      try {
        results.add(await rootBundle.loadString(assetPath));
      } catch (_) {
        // 测试或无资源环境下允许安全跳过
      }
    }
    return results;
  }
}

/// 纯内存插件存储实现（专供 Widget 测试与无盘环境使用，避免 FakeAsync 异步文件阻塞）
class InMemoryPluginStorageService extends PluginStorageService {
  InMemoryPluginStorageService([List<PluginManifest>? initial])
      : _items = List<PluginManifest>.from(initial ?? const <PluginManifest>[]),
        super(storageDirectory: Directory.systemTemp);

  final List<PluginManifest> _items;

  @override
  Future<List<PluginManifest>> loadAll() async {
    final sorted = List<PluginManifest>.from(_items)
      ..sort((a, b) => a.priority.compareTo(b.priority));
    return sorted;
  }

  @override
  Future<void> saveAll(List<PluginManifest> plugins) async {
    _items
      ..clear()
      ..addAll(plugins);
  }
}
