import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/media_models.dart';
import '../../../core/providers/storage_providers.dart';
import '../../../core/storage/app_settings.dart';
import '../../catalog/providers/catalog_providers.dart';
import '../data/github_repo_importer.dart';
import '../data/plugin_health_checker.dart';
import '../data/plugin_storage_service.dart';
import '../data/plugin_update_manager.dart';
import '../domain/media_provider.dart';
import '../domain/plugin_models.dart';
import '../engines/cms_json_engine.dart';
import '../engines/js_rule_engine.dart';
import '../engines/quark_cloud_client.dart';
import '../engines/quark_drive_provider.dart';
import '../engines/quark_pan_search_engine.dart';
import '../engines/static_catalog_engine.dart';
import '../engines/tvbox_t4_engine.dart';
import '../engines/webdav_alist_provider.dart';
import '../engines/webview_media_sniffer.dart';
import '../engines/xpath_engine.dart';

/// 全局原生夸克网盘直连客户端 Provider（自动读取设置中心 Cookie 与临时目录策略）
final quarkCloudClientProvider = Provider<QuarkCloudClient>((ref) {
  final dio = ref.watch(dioProvider);
  final settings = ref.watch(appSettingsProvider).asData?.value ?? const AppSettings();
  final settingsNotifier = ref.read(appSettingsProvider.notifier);
  return QuarkCloudClient(
    dio: dio,
    cookie: settings.quarkCookie,
    tempFolderName: settings.quarkTempFolder,
    maxTempFiles: settings.quarkMaxTempFiles,
    preferOriginalStream: settings.quarkPreferOriginal,
    onCookieUpdated: (updated) {
      final current = ref.read(appSettingsProvider).asData?.value;
      if (current != null && updated.trim().isNotEmpty && updated != current.quarkCookie) {
        settingsNotifier.updateSettings(current.copyWith(quarkCookie: updated));
      }
    },
  );
});

/// 全局 GitHub 规则仓库一键导入引擎 Provider（支持测试注入）
final githubRepoImporterProvider = Provider<GitHubRepoRuleImporter>(
  (ref) => const GitHubRepoRuleImporter(),
);

/// 全局插件批量测活器 Provider（支持测试注入）
final pluginHealthCheckerProvider = Provider<PluginHealthChecker>(
  (ref) => const PluginHealthChecker(),
);

/// 会话级插件测活结果缓存（供插件卡片展示实时延迟与健康状态）
class PluginHealthMapNotifier extends Notifier<Map<String, PluginHealthReport>> {
  @override
  Map<String, PluginHealthReport> build() => const <String, PluginHealthReport>{};

  void putAll(List<PluginHealthReport> reports) {
    final next = Map<String, PluginHealthReport>.from(state);
    for (final r in reports) {
      next[r.pluginId] = r;
    }
    state = next;
  }

  void clear() => state = const <String, PluginHealthReport>{};
}

final pluginHealthMapProvider =
    NotifierProvider<PluginHealthMapNotifier, Map<String, PluginHealthReport>>(
  PluginHealthMapNotifier.new,
);

/// 全局无头 WebView 媒体流嗅探器 Provider（支持测试替换）
final mediaStreamSnifferProvider = Provider<MediaStreamSniffer>(
  (ref) => const InAppWebViewMediaSniffer(),
);

/// 插件持久化服务 Provider（支持测试注入临时目录）
final pluginStorageServiceProvider = FutureProvider<PluginStorageService>((ref) async {
  return PluginStorageService.openDefault();
});

/// 已安装插件列表响应式管理
class InstalledPluginsNotifier extends AsyncNotifier<List<PluginManifest>> {
  @override
  Future<List<PluginManifest>> build() async {
    final storage = await ref.watch(pluginStorageServiceProvider.future);
    return storage.loadAll();
  }

  Future<void> reload() async {
    final storage = await ref.read(pluginStorageServiceProvider.future);
    state = AsyncData<List<PluginManifest>>(await storage.loadAll());
  }

  Future<void> toggleEnabled(String id, bool enabled) async {
    final storage = await ref.read(pluginStorageServiceProvider.future);
    final next = await storage.toggleEnabled(id, enabled);
    state = AsyncData<List<PluginManifest>>(next);
  }

  Future<void> setEnabledBatch(Iterable<String> ids, bool enabled) async {
    final storage = await ref.read(pluginStorageServiceProvider.future);
    final next = await storage.setEnabledBatch(ids, enabled);
    state = AsyncData<List<PluginManifest>>(next);
  }

  Future<void> updateGroups(String id, List<String> groups) async {
    final storage = await ref.read(pluginStorageServiceProvider.future);
    final next = await storage.updateGroups(id, groups);
    state = AsyncData<List<PluginManifest>>(next);
  }

  Future<void> removeGroupTag(String groupName) async {
    final storage = await ref.read(pluginStorageServiceProvider.future);
    final next = await storage.removeGroupTag(groupName);
    state = AsyncData<List<PluginManifest>>(next);
  }

  Future<void> deletePlugin(String id) async {
    final storage = await ref.read(pluginStorageServiceProvider.future);
    final next = await storage.deletePlugin(id);
    state = AsyncData<List<PluginManifest>>(next);
  }

  Future<int> importFromJson(String rawJson) async {
    final storage = await ref.read(pluginStorageServiceProvider.future);
    final count = await storage.importFromJsonText(rawJson);
    state = AsyncData<List<PluginManifest>>(await storage.loadAll());
    return count;
  }

  Future<int> importManifests(List<PluginManifest> manifests) async {
    final storage = await ref.read(pluginStorageServiceProvider.future);
    final count = await storage.importManifests(manifests);
    state = AsyncData<List<PluginManifest>>(await storage.loadAll());
    return count;
  }

  Future<PluginUpdateReport> checkAndUpdateAll() async {
    final manager = await ref.read(pluginUpdateManagerProvider.future);
    final report = await manager.checkAndUpdateInstalled();
    await reload();
    ref.invalidate(subscriptionsProvider);
    return report;
  }
}

final installedPluginsProvider =
    AsyncNotifierProvider<InstalledPluginsNotifier, List<PluginManifest>>(
  InstalledPluginsNotifier.new,
);

/// 远程规则热更新管理器 Provider
final pluginUpdateManagerProvider = FutureProvider<PluginUpdateManager>((ref) async {
  final storage = await ref.watch(pluginStorageServiceProvider.future);
  final dio = ref.watch(dioProvider);
  final subRepo = ref.watch(subscriptionRepositoryProvider);
  return PluginUpdateManager(
    dio: dio,
    storage: storage,
    subscriptionRepo: subRepo,
  );
});

/// 汇总所有当前激活的 MediaProvider（网盘挂载优先置顶 + 已启用在线规则插件按 priority 排序）
final activeMediaProvidersProvider = Provider<List<MediaProvider>>((ref) {
  final dio = ref.watch(dioProvider);
  final sniffer = ref.watch(mediaStreamSnifferProvider);
  final quarkClient = ref.watch(quarkCloudClientProvider);
  final plugins = ref.watch(installedPluginsProvider).asData?.value ?? const <PluginManifest>[];
  final mounts = ref.watch(cloudMountsProvider).asData?.value ?? const <CloudMountConfig>[];

  final providers = <MediaProvider>[];
  var hasQuarkPersonalDrive = false;

  // 1. 已启用的网盘/AList/WebDAV/原生夸克挂载源置顶
  for (final mount in mounts.where((m) => m.enabled)) {
    if (mount.protocol == CloudMountProtocol.quarkNative) {
      final effectiveClient = mount.secretToken.trim().isNotEmpty
          ? QuarkCloudClient(
              dio: dio,
              cookie: mount.secretToken.trim(),
              tempFolderName: quarkClient.tempFolderName,
              maxTempFiles: quarkClient.maxTempFiles,
              preferOriginalStream: quarkClient.preferOriginalStream,
            )
          : quarkClient;
      providers.add(
        QuarkDriveProvider(
          client: effectiveClient,
          mountId: mount.id,
          mountName: mount.name,
          rootFolderFid: mount.rootPath.trim().isEmpty || mount.rootPath.trim() == '/'
              ? '0'
              : mount.rootPath.trim(),
        ),
      );
      hasQuarkPersonalDrive = true;
    } else {
      providers.add(WebDavAlistProvider(mount: mount, dio: dio));
    }
  }

  // 若用户在设置中心配置了夸克 Cookie 且尚未手动添加夸克挂载，自动启用默认个人夸克网盘直连源
  if (!hasQuarkPersonalDrive && quarkClient.hasCookie) {
    providers.add(QuarkDriveProvider(client: quarkClient));
  }

  // 始终注册夸克分享直连源（不参与搜索，仅服务于粘贴分享链接直看与观看历史续播）
  providers.add(QuarkShareDirectProvider(client: quarkClient));

  // 全引擎共用的夸克分享链接展开与原画播放钩子
  Future<List<PlayRoute>> quarkExpander(String shareUrl) {
    return quarkClient.expandShareToRoutes(shareUrl);
  }

  Future<PlayStream?> quarkPlayer(EpisodeItem ep) async {
    return quarkClient.resolveEpisodePlayStream(ep);
  }

  // 2. 已启用的在线插件规则
  for (final plugin in plugins.where((p) => p.enabled)) {
    switch (plugin.engine) {
      case PluginEngineType.cmsJson:
        providers.add(CmsJsonPluginEngine(manifest: plugin, dio: dio));
      case PluginEngineType.xpath:
        providers.add(XPathPluginEngine(manifest: plugin, dio: dio, sniffer: sniffer));
      case PluginEngineType.tvboxT4:
        providers.add(
          TvBoxT4PluginEngine(
            manifest: plugin,
            dio: dio,
            sniffer: sniffer,
            quarkShareExpander: quarkClient.hasCookie ? quarkExpander : null,
            quarkSharePlayer: quarkClient.hasCookie ? quarkPlayer : null,
          ),
        );
      case PluginEngineType.jsRule:
        providers.add(
          JsRulePluginEngine(
            manifest: plugin,
            dio: dio,
            sniffer: sniffer,
            quarkShareExpander: quarkClient.hasCookie ? quarkExpander : null,
            quarkSharePlayer: quarkClient.hasCookie ? quarkPlayer : null,
          ),
        );
      case PluginEngineType.quarkPanSearch:
        providers.add(
          QuarkPanSearchPluginEngine(
            manifest: plugin,
            dio: dio,
            quarkClient: quarkClient,
          ),
        );
      case PluginEngineType.staticCatalog:
        providers.add(StaticCatalogPluginEngine(manifest: plugin));
      case PluginEngineType.alistWebdav:
        providers.add(
          WebDavAlistProvider(
            mount: CloudMountConfig(
              id: plugin.id,
              name: plugin.name,
              protocol: CloudMountProtocol.fromCode(plugin.config['protocol']?.toString()),
              baseUrl: plugin.baseUrl,
              rootPath: (plugin.config['rootPath'] ?? '/').toString(),
              username: (plugin.config['username'] ?? '').toString(),
              secretToken: (plugin.config['secretToken'] ?? '').toString(),
              enabled: plugin.enabled,
              createdAt: 0,
            ),
            dio: dio,
          ),
        );
    }
  }

  providers.sort((a, b) => a.priority.compareTo(b.priority));
  return providers;
});

/// 所有已创建的自定义插件分组名称列表（按名称去重排序）
final pluginGroupNamesProvider = Provider<List<String>>((ref) {
  final plugins = ref.watch(installedPluginsProvider).asData?.value ?? const <PluginManifest>[];
  final set = <String>{};
  for (final p in plugins) {
    for (final g in p.groups) {
      final trimmed = g.trim();
      if (trimmed.isNotEmpty) set.add(trimmed);
    }
  }
  final list = set.toList()..sort();
  return list;
});

/// 支持「片源直览」的已启用源及其所属分组元数据
class BrowsableSourceInfo {
  const BrowsableSourceInfo({
    required this.provider,
    required this.groups,
  });

  final BrowsableMediaProvider provider;
  final List<String> groups;
}

final browsableSourcesProvider = Provider<List<BrowsableSourceInfo>>((ref) {
  final plugins = ref.watch(installedPluginsProvider).asData?.value ?? const <PluginManifest>[];
  final providers = ref.watch(activeMediaProvidersProvider);
  final groupMap = <String, List<String>>{
    for (final p in plugins) p.id: p.groups,
  };

  return providers
      .whereType<BrowsableMediaProvider>()
      .map(
        (p) => BrowsableSourceInfo(
          provider: p,
          groups: groupMap[p.id] ?? const <String>[],
        ),
      )
      .toList();
});

/// 并发调度所有已激活播放源进行关键词直搜（供详情页多源匹配与搜索页直搜共用）
final directProviderSearchProvider =
    FutureProvider.family<List<ProviderMediaMatch>, String>((ref, keyword) async {
  final trimmed = keyword.trim();
  if (trimmed.isEmpty) return const <ProviderMediaMatch>[];
  final providers = ref.watch(activeMediaProvidersProvider);
  if (providers.isEmpty) return const <ProviderMediaMatch>[];

  final futures = providers.map((provider) async {
    try {
      return await provider.search(trimmed);
    } catch (_) {
      return const <ProviderMediaMatch>[];
    }
  });

  final batches = await Future.wait(futures);
  final merged = <ProviderMediaMatch>[];
  for (final list in batches) {
    merged.addAll(list);
  }
  return merged;
});
