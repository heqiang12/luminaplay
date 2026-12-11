import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/constants/app_constants.dart';
import '../../../core/models/media_models.dart';
import '../../../core/providers/storage_providers.dart';
import '../../catalog/providers/catalog_providers.dart';
import '../data/github_repo_importer.dart';
import '../data/plugin_health_checker.dart';
import '../data/plugin_update_manager.dart';
import '../data/tvbox_config_importer.dart';
import '../domain/media_provider.dart';
import '../domain/plugin_models.dart';
import '../engines/cms_json_engine.dart';
import '../engines/js_rule_engine.dart';
import '../engines/quark_cloud_client.dart';
import '../engines/quark_pan_search_engine.dart';
import '../engines/static_catalog_engine.dart';
import '../engines/tvbox_t4_engine.dart';
import '../engines/webdav_alist_provider.dart';
import '../engines/webview_media_sniffer.dart';
import '../engines/xpath_engine.dart';
import '../providers/plugin_providers.dart';

/// 插件规则与远程 index.json 订阅仓库管理页（含应用内规则编辑、实时调试器、TVBox 导入与安全防卡死商店弹窗）
class PluginsPage extends ConsumerStatefulWidget {
  const PluginsPage({super.key});

  @override
  ConsumerState<PluginsPage> createState() => _PluginsPageState();
}

class _PluginsPageState extends ConsumerState<PluginsPage> {
  bool _checkingUpdates = false;

  /// null 表示全部；'' 表示未分组；非空字符串表示指定分组名
  String? _selectedGroupFilter;

  Future<void> _runUpdateCheck() async {
    setState(() => _checkingUpdates = true);
    try {
      final report = await ref.read(installedPluginsProvider.notifier).checkAndUpdateAll();
      if (!mounted) return;
      final summary = report.checkedRepos == 0
          ? '尚未配置已启用的远程订阅仓库'
          : '已检查 ${report.checkedRepos} 个仓库：更新 ${report.updatedIds.length} 条，跳过不兼容 ${report.skippedIncompatibleIds.length} 条'
              '${report.errors.isNotEmpty ? '，异常 ${report.errors.length} 项' : ''}';
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(summary)));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('检查更新失败：$e')));
    } finally {
      if (mounted) setState(() => _checkingUpdates = false);
    }
  }

  /// 一键批量导入任意 GitHub 规则仓库（自动探测 index.json 或扫描目录全部 *.json，并可选自动保存热更新订阅）
  Future<void> _showGitHubBatchImportDialog() async {
    await showDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (_) => const _GitHubBatchImportDialog(),
    );
  }

  /// 支持粘贴 JSON / JS 规则原文，或直接粘贴 `.json` / `.js` 规则链接（自动处理 GitHub /blob/ 转 Raw）
  Future<void> _showImportOrEditDialog({PluginManifest? existing}) async {
    final rawInput = await showDialog<String>(
      context: context,
      builder: (_) => _PluginJsonDialog(existing: existing),
    );
    if (rawInput == null || rawInput.trim().isEmpty) return;

    try {
      var text = rawInput.trim();
      String? fetchedUrl;
      if (text.startsWith('http://') || text.startsWith('https://')) {
        final targetUrl = PluginUpdateManager.normalizeRemoteUrl(text);
        fetchedUrl = targetUrl;
        final res = await ref.read(dioProvider).get<String>(
              targetUrl,
              options: Options(responseType: ResponseType.plain),
            );
        if (res.statusCode != 200 || res.data == null) {
          throw Exception('拉取规则链接失败 (HTTP ${res.statusCode})');
        }
        text = res.data!;
      }

      final trimmedBody = text.trimLeft();
      final looksLikeJs = (fetchedUrl != null &&
              fetchedUrl.toLowerCase().split('?').first.endsWith('.js')) ||
          (!trimmedBody.startsWith('{') &&
              !trimmedBody.startsWith('[') &&
              (trimmedBody.contains('var rule') ||
                  trimmedBody.contains('function search') ||
                  trimmedBody.contains('async function search')));

      final int count;
      if (looksLikeJs) {
        final fallbackName = fetchedUrl != null
            ? Uri.decodeComponent(Uri.tryParse(fetchedUrl)?.pathSegments.lastOrNull ?? 'JS 规则')
            : existing?.name;
        final manifest = PluginManifest.fromJsScript(
          script: text,
          fallbackName: fallbackName,
          sourceUrl: fetchedUrl,
          idOverride: existing?.id,
        );
        count = await ref.read(installedPluginsProvider.notifier).importManifests(
          <PluginManifest>[manifest],
        );
      } else {
        count = await ref.read(installedPluginsProvider.notifier).importFromJson(text);
      }

      if (count > 0 && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(existing == null ? '规则导入成功（$count 条）' : '规则修改已保存')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('导入失败：$e')),
        );
      }
    }
  }

  Future<void> _showTvBoxImportDialog() async {
    final input = await showDialog<String>(
      context: context,
      builder: (_) => const _TvBoxImportDialog(),
    );
    if (input == null || input.trim().isEmpty) return;

    const importer = TvBoxConfigImporter();
    try {
      final trimmed = input.trim();
      final result = (trimmed.startsWith('http://') || trimmed.startsWith('https://'))
          ? await importer.fetchAndParseFromUrl(
              ref.read(dioProvider),
              PluginUpdateManager.normalizeRemoteUrl(trimmed),
            )
          : importer.parseJsonText(trimmed);

      final count = await ref.read(installedPluginsProvider.notifier).importManifests(result.plugins);
      if (!mounted) return;
      final detailParts = <String>[
        if (result.cmsCount > 0) 'CMS ${result.cmsCount}',
        if (result.t4Count > 0) 'T4 ${result.t4Count}',
        if (result.jsCount > 0) 'JS ${result.jsCount}',
      ];
      final detailText = detailParts.isNotEmpty ? '（${detailParts.join(' · ')}）' : '';
      final extra = result.skippedJarCount > 0
          ? '，跳过 ${result.skippedJarCount} 个安卓 JAR 站点'
          : '';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('TVBox 配置导入完成：共 $count 条$detailText$extra')),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('TVBox 导入失败：$e')),
        );
      }
    }
  }

  Future<void> _showEditGroupsDialog(
    PluginManifest manifest,
    List<String> allGroups,
  ) async {
    final updated = await showDialog<List<String>>(
      context: context,
      builder: (_) => _EditPluginGroupsDialog(
        pluginName: manifest.name,
        currentGroups: manifest.groups,
        allExistingGroups: allGroups,
      ),
    );
    if (updated != null) {
      await ref.read(installedPluginsProvider.notifier).updateGroups(manifest.id, updated);
    }
  }

  Future<void> _showBatchHealthCheckDialog(List<PluginManifest> targets) async {
    if (targets.isEmpty) return;
    await showDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (_) => _BatchHealthCheckDialog(targets: targets),
    );
  }

  Future<void> _showRuleTesterDialog(PluginManifest manifest) async {
    await showDialog<void>(
      context: context,
      builder: (_) => _RuleTesterDialog(
        manifest: manifest,
        dio: ref.read(dioProvider),
        sniffer: ref.read(mediaStreamSnifferProvider),
      ),
    );
  }

  Future<void> _showSubscriptionDialog({PluginSubscription? existing}) async {
    final sub = await showDialog<PluginSubscription>(
      context: context,
      builder: (_) => _AddSubscriptionDialog(existing: existing),
    );
    if (sub != null) {
      await ref.read(subscriptionsProvider.notifier).upsert(sub);
    }
  }

  /// 安全自托管商店弹窗：彻底消除嵌套路由下 Navigator.pop 误关闭页面导致的黑屏卡死问题
  Future<void> _browseRemoteRepo(PluginSubscription sub) async {
    await showDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (_) => _RemoteRepoStoreDialog(subscription: sub),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pluginsAsync = ref.watch(installedPluginsProvider);
    final subsAsync = ref.watch(subscriptionsProvider);
    final allGroups = ref.watch(pluginGroupNamesProvider);
    final healthMap = ref.watch(pluginHealthMapProvider);

    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: Text(
            MediaQuery.sizeOf(context).width < 500 ? '插件仓库' : '插件与规则仓库',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          actions: <Widget>[
            IconButton(
              key: const Key('github_batch_import_button'),
              tooltip: '一键导入 GitHub 规则仓库',
              icon: const Icon(Icons.cloud_download_outlined),
              onPressed: _showGitHubBatchImportDialog,
            ),
            IconButton(
              tooltip: '导入 TVBox JSON 配置',
              icon: const Icon(Icons.tv_rounded),
              onPressed: _showTvBoxImportDialog,
            ),
            IconButton(
              tooltip: '导入规则 JSON 或链接（支持星幕 / Kazumi 格式）',
              icon: const Icon(Icons.add_circle_outline_rounded),
              onPressed: () => _showImportOrEditDialog(),
            ),
            IconButton(
              tooltip: '检查规则热更新',
              icon: _checkingUpdates
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.system_update_alt_rounded),
              onPressed: _checkingUpdates ? null : _runUpdateCheck,
            ),
            const SizedBox(width: 8),
          ],
          bottom: const TabBar(
            tabs: <Tab>[
              Tab(text: '已安装规则'),
              Tab(text: '远程订阅仓库'),
            ],
          ),
        ),
        body: TabBarView(
          children: <Widget>[
            // Tab 1: 已安装本地规则
            pluginsAsync.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (err, _) => Center(child: Text('加载规则失败：$err')),
              data: (plugins) {
                if (plugins.isEmpty) {
                  return Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        const Icon(Icons.extension_off_outlined, size: 48),
                        const SizedBox(height: 12),
                        const Text('尚未安装播放源规则'),
                        const SizedBox(height: 12),
                        Wrap(
                          spacing: 10,
                          runSpacing: 8,
                          alignment: WrapAlignment.center,
                          children: <Widget>[
                            FilledButton.icon(
                              onPressed: _showGitHubBatchImportDialog,
                              icon: const Icon(Icons.cloud_download_outlined),
                              label: const Text('一键导入 GitHub 仓库'),
                            ),
                            OutlinedButton.icon(
                              onPressed: () => _showImportOrEditDialog(),
                              icon: const Icon(Icons.upload_file_rounded),
                              label: const Text('粘贴导入 JSON 规则'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  );
                }
                // 按当前选中分组过滤展示列表
                final activeGroupFilter = (_selectedGroupFilter != null &&
                        _selectedGroupFilter!.isNotEmpty &&
                        !allGroups.contains(_selectedGroupFilter))
                    ? null
                    : _selectedGroupFilter;

                final filteredPlugins = plugins.where((p) {
                  if (activeGroupFilter == null) return true;
                  if (activeGroupFilter.isEmpty) return p.groups.isEmpty;
                  return p.groups.contains(activeGroupFilter);
                }).toList();

                final ungroupedCount = plugins.where((p) => p.groups.isEmpty).length;

                return Column(
                  children: <Widget>[
                    // 分组筛选 + 批量启停 + 一键批量测活工具条
                    Container(
                      padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
                      decoration: BoxDecoration(
                        border: Border(
                          bottom: BorderSide(
                            color: Theme.of(context).colorScheme.outlineVariant.withValues(alpha: 0.4),
                          ),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          SizedBox(
                            height: 36,
                            child: ListView(
                              scrollDirection: Axis.horizontal,
                              children: <Widget>[
                                Padding(
                                  padding: const EdgeInsets.only(right: 6),
                                  child: ChoiceChip(
                                    visualDensity: VisualDensity.compact,
                                    showCheckmark: false,
                                    label: Text('全部 (${plugins.length})'),
                                    selected: activeGroupFilter == null,
                                    onSelected: (_) =>
                                        setState(() => _selectedGroupFilter = null),
                                  ),
                                ),
                                ...allGroups.map((g) {
                                  final cnt = plugins.where((p) => p.groups.contains(g)).length;
                                  return Padding(
                                    padding: const EdgeInsets.only(right: 6),
                                    child: ChoiceChip(
                                      visualDensity: VisualDensity.compact,
                                      showCheckmark: false,
                                      avatar: const Icon(Icons.folder_outlined, size: 15),
                                      label: Text('$g ($cnt)'),
                                      selected: activeGroupFilter == g,
                                      onSelected: (_) =>
                                          setState(() => _selectedGroupFilter = g),
                                    ),
                                  );
                                }),
                                if (allGroups.isNotEmpty)
                                  Padding(
                                    padding: const EdgeInsets.only(right: 6),
                                    child: ChoiceChip(
                                      visualDensity: VisualDensity.compact,
                                      showCheckmark: false,
                                      label: Text('未分组 ($ungroupedCount)'),
                                      selected: activeGroupFilter == '',
                                      onSelected: (_) =>
                                          setState(() => _selectedGroupFilter = ''),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 8,
                            runSpacing: 6,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: <Widget>[
                              FilledButton.tonalIcon(
                                key: const Key('batch_health_check_button'),
                                onPressed: filteredPlugins.isEmpty
                                    ? null
                                    : () => _showBatchHealthCheckDialog(filteredPlugins),
                                icon: const Icon(Icons.speed_rounded, size: 17),
                                label: Text(
                                  activeGroupFilter == null
                                      ? '一键批量测活 (${filteredPlugins.length})'
                                      : '测活本组 (${filteredPlugins.length})',
                                ),
                              ),
                              OutlinedButton.icon(
                                key: const Key('group_enable_all_button'),
                                onPressed: filteredPlugins.isEmpty
                                    ? null
                                    : () async {
                                        await ref
                                            .read(installedPluginsProvider.notifier)
                                            .setEnabledBatch(
                                              filteredPlugins.map((e) => e.id),
                                              true,
                                            );
                                      },
                                icon: const Icon(Icons.check_circle_outline_rounded, size: 17),
                                label: const Text('本组全开'),
                              ),
                              OutlinedButton.icon(
                                key: const Key('group_disable_all_button'),
                                onPressed: filteredPlugins.isEmpty
                                    ? null
                                    : () async {
                                        await ref
                                            .read(installedPluginsProvider.notifier)
                                            .setEnabledBatch(
                                              filteredPlugins.map((e) => e.id),
                                              false,
                                            );
                                      },
                                icon: const Icon(Icons.pause_circle_outline_rounded, size: 17),
                                label: const Text('本组全关'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    Expanded(
                      child: ListView.separated(
                        padding: const EdgeInsets.all(16),
                        itemCount: filteredPlugins.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 10),
                        itemBuilder: (context, index) {
                          final p = filteredPlugins[index];
                          final health = healthMap[p.id];
                          final engineTag = switch (p.engine) {
                            PluginEngineType.xpath => 'XP',
                            PluginEngineType.tvboxT4 => 'T4',
                            PluginEngineType.jsRule => 'JS',
                            PluginEngineType.quarkPanSearch => '夸克',
                            PluginEngineType.staticCatalog => 'CC',
                            PluginEngineType.alistWebdav => '网盘',
                            PluginEngineType.cmsJson => 'CMS',
                          };
                          return Card(
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(14, 12, 10, 8),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  Row(
                                    crossAxisAlignment: CrossAxisAlignment.center,
                                    children: <Widget>[
                                      CircleAvatar(
                                        radius: 19,
                                        child: Text(
                                          engineTag,
                                          style: const TextStyle(
                                            fontSize: 11.5,
                                            fontWeight: FontWeight.w700,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: <Widget>[
                                            Text(
                                              p.name,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: const TextStyle(
                                                fontSize: 15,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                            const SizedBox(height: 2),
                                            Text(
                                              health != null
                                                  ? '${health.message} · ${p.description.isNotEmpty ? p.description : p.baseUrl}'
                                                  : (p.description.isNotEmpty
                                                      ? p.description
                                                      : p.baseUrl),
                                              maxLines: 2,
                                              overflow: TextOverflow.ellipsis,
                                              style: Theme.of(context)
                                                  .textTheme
                                                  .bodySmall
                                                  ?.copyWith(
                                                    color: Theme.of(context)
                                                        .colorScheme
                                                        .onSurfaceVariant,
                                                  ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      Switch(
                                        value: p.enabled,
                                        onChanged: (v) {
                                          ref
                                              .read(installedPluginsProvider.notifier)
                                              .toggleEnabled(p.id, v);
                                        },
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 8),
                                  Row(
                                    children: <Widget>[
                                      Expanded(
                                        child: Wrap(
                                          spacing: 6,
                                          runSpacing: 4,
                                          crossAxisAlignment: WrapCrossAlignment.center,
                                          children: <Widget>[
                                            Container(
                                              padding: const EdgeInsets.symmetric(
                                                horizontal: 7,
                                                vertical: 2,
                                              ),
                                              decoration: BoxDecoration(
                                                color: Theme.of(context)
                                                    .colorScheme
                                                    .surfaceContainerHighest,
                                                borderRadius: BorderRadius.circular(6),
                                              ),
                                              child: Text(
                                                'v${p.version} · ${p.engine.label}',
                                                style: const TextStyle(fontSize: 11),
                                              ),
                                            ),
                                            if (health != null)
                                              Container(
                                                padding: const EdgeInsets.symmetric(
                                                  horizontal: 6,
                                                  vertical: 2,
                                                ),
                                                decoration: BoxDecoration(
                                                  color: switch (health.status) {
                                                    PluginHealthStatus.healthy =>
                                                      Colors.green.withValues(alpha: 0.18),
                                                    PluginHealthStatus.empty =>
                                                      Colors.amber.withValues(alpha: 0.18),
                                                    PluginHealthStatus.timeout ||
                                                    PluginHealthStatus.error =>
                                                      Colors.redAccent.withValues(alpha: 0.18),
                                                  },
                                                  borderRadius: BorderRadius.circular(6),
                                                ),
                                                child: Text(
                                                  health.status == PluginHealthStatus.healthy
                                                      ? '${health.latencyMs}ms'
                                                      : health.status.label,
                                                  style: TextStyle(
                                                    fontSize: 10.5,
                                                    fontWeight: FontWeight.w600,
                                                    color: switch (health.status) {
                                                      PluginHealthStatus.healthy =>
                                                        Colors.greenAccent,
                                                      PluginHealthStatus.empty => Colors.amber,
                                                      PluginHealthStatus.timeout ||
                                                      PluginHealthStatus.error =>
                                                        Colors.redAccent,
                                                    },
                                                  ),
                                                ),
                                              ),
                                            ...p.groups.map(
                                              (g) => Container(
                                                padding: const EdgeInsets.symmetric(
                                                  horizontal: 7,
                                                  vertical: 2,
                                                ),
                                                decoration: BoxDecoration(
                                                  color: Theme.of(context)
                                                      .colorScheme
                                                      .primaryContainer
                                                      .withValues(alpha: 0.4),
                                                  borderRadius: BorderRadius.circular(6),
                                                ),
                                                child: Text(
                                                  g,
                                                  style: const TextStyle(fontSize: 11),
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      IconButton(
                                        visualDensity: VisualDensity.compact,
                                        tooltip: '设置分组',
                                        icon: const Icon(Icons.label_outline_rounded, size: 19),
                                        onPressed: () => _showEditGroupsDialog(p, allGroups),
                                      ),
                                      IconButton(
                                        visualDensity: VisualDensity.compact,
                                        tooltip: '实时自测规则',
                                        icon: const Icon(Icons.bug_report_outlined, size: 19),
                                        onPressed: () => _showRuleTesterDialog(p),
                                      ),
                                      IconButton(
                                        visualDensity: VisualDensity.compact,
                                        tooltip: '编辑规则 JSON',
                                        icon: const Icon(Icons.edit_outlined, size: 19),
                                        onPressed: () => _showImportOrEditDialog(existing: p),
                                      ),
                                      IconButton(
                                        visualDensity: VisualDensity.compact,
                                        tooltip: '删除规则',
                                        icon: const Icon(Icons.delete_outline_rounded, size: 19),
                                        onPressed: () {
                                          ref
                                              .read(installedPluginsProvider.notifier)
                                              .deletePlugin(p.id);
                                        },
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                );
              },
            ),

            // Tab 2: 远程订阅仓库
            subsAsync.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (err, _) => Center(child: Text('加载订阅仓库失败：$err')),
              data: (subs) {
                return ListView(
                  padding: const EdgeInsets.all(16),
                  children: <Widget>[
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            const Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[
                                Icon(Icons.cloud_sync_rounded),
                                SizedBox(width: 10),
                                Expanded(
                                  child: Text(
                                    '订阅远程 index.json 规则仓库（自动兼容星幕/Kazumi 格式、GitHub 网页链接与单条规则链接），或直接使用「一键导入仓库」批量拉取全部 JSON / JS 规则。',
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 12),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: <Widget>[
                                FilledButton.tonalIcon(
                                  onPressed: _showGitHubBatchImportDialog,
                                  icon: const Icon(Icons.cloud_download_outlined, size: 18),
                                  label: const Text('一键导入仓库'),
                                ),
                                FilledButton.icon(
                                  onPressed: () => _showSubscriptionDialog(),
                                  icon: const Icon(Icons.add_rounded),
                                  label: const Text('添加订阅'),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    if (subs.isEmpty)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 48),
                        child: Center(child: Text('暂未添加远程规则仓库，点击右上「添加订阅」即可接入')),
                      ),
                    ...subs.map((sub) {
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: Card(
                          child: ListTile(
                            title: Text(
                              sub.name,
                              style: const TextStyle(fontWeight: FontWeight.w600),
                            ),
                            subtitle: Text(
                              '${sub.indexUrl}'
                              '${sub.mirrorPrefix.isNotEmpty ? '\n镜像：${sub.mirrorPrefix}' : ''}',
                            ),
                            trailing: Wrap(
                              spacing: 4,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: <Widget>[
                                FilledButton.tonal(
                                  onPressed: () => _browseRemoteRepo(sub),
                                  child: const Text('浏览商店'),
                                ),
                                IconButton(
                                  tooltip: '编辑订阅',
                                  icon: const Icon(Icons.edit_outlined, size: 20),
                                  onPressed: () => _showSubscriptionDialog(existing: sub),
                                ),
                                IconButton(
                                  tooltip: '删除订阅',
                                  icon: const Icon(Icons.delete_outline_rounded, size: 20),
                                  onPressed: () {
                                    ref.read(subscriptionsProvider.notifier).remove(sub.id);
                                  },
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                    }),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

/// 自托管远程规则仓库商店弹窗（内置加载态、错误态、搜索过滤、单条安装与一键全部安装，彻底防黑屏卡死）
class _RemoteRepoStoreDialog extends ConsumerStatefulWidget {
  const _RemoteRepoStoreDialog({required this.subscription});

  final PluginSubscription subscription;

  @override
  ConsumerState<_RemoteRepoStoreDialog> createState() => _RemoteRepoStoreDialogState();
}

class _RemoteRepoStoreDialogState extends ConsumerState<_RemoteRepoStoreDialog> {
  final _filterCtrl = TextEditingController();
  bool _loading = true;
  bool _batchInstalling = false;
  String? _error;
  RemotePluginIndex? _index;
  final Set<String> _installingIds = <String>{};

  @override
  void initState() {
    super.initState();
    Future<void>.microtask(_loadRemoteIndex);
  }

  @override
  void dispose() {
    _filterCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadRemoteIndex() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final manager = await ref.read(pluginUpdateManagerProvider.future);
      final idx = await manager.fetchRemoteIndex(widget.subscription);
      if (!mounted) return;
      setState(() {
        _index = idx;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  Future<void> _installEntry(RemotePluginIndexEntry entry) async {
    setState(() => _installingIds.add(entry.id));
    try {
      final manager = await ref.read(pluginUpdateManagerProvider.future);
      await manager.installRemoteEntry(
        widget.subscription,
        entry,
        preserveLocalState: false,
      );
      await ref.read(installedPluginsProvider.notifier).reload();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('已安装规则：${entry.name}（现可在「已安装规则」与详情页中使用）')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('安装「${entry.name}」失败：$e')),
        );
      }
    } finally {
      if (mounted) setState(() => _installingIds.remove(entry.id));
    }
  }

  Future<void> _installAll(List<RemotePluginIndexEntry> entries) async {
    setState(() => _batchInstalling = true);
    var okCount = 0;
    var failCount = 0;
    try {
      final manager = await ref.read(pluginUpdateManagerProvider.future);
      for (final entry in entries) {
        if (entry.apiLevel > AppConstants.currentPluginApiLevel) continue;
        try {
          await manager.installRemoteEntry(
            widget.subscription,
            entry,
            preserveLocalState: false,
          );
          okCount++;
        } catch (_) {
          failCount++;
        }
      }
      await ref.read(installedPluginsProvider.notifier).reload();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('批量安装完成：成功 $okCount 条，失败 $failCount 条')),
        );
      }
    } finally {
      if (mounted) setState(() => _batchInstalling = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final installedList =
        ref.watch(installedPluginsProvider).asData?.value ?? const <PluginManifest>[];
    final installedMap = <String, PluginManifest>{for (final p in installedList) p.id: p};

    final query = _filterCtrl.text.trim().toLowerCase();
    final filtered = (_index?.plugins ?? const <RemotePluginIndexEntry>[]).where((e) {
      if (query.isEmpty) return true;
      return e.name.toLowerCase().contains(query) ||
          e.description.toLowerCase().contains(query);
    }).toList();

    return AlertDialog(
      title: Row(
        children: <Widget>[
          Expanded(
            child: Text(
              '仓库商店 · ${widget.subscription.name}',
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (!_loading && filtered.isNotEmpty)
            TextButton.icon(
              onPressed: _batchInstalling ? null : () => _installAll(filtered),
              icon: _batchInstalling
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.download_for_offline_outlined, size: 18),
              label: Text(_batchInstalling ? '安装中...' : '全部安装 (${filtered.length})'),
            ),
        ],
      ),
      content: SizedBox(
        width: 560,
        height: 440,
        child: _loading
            ? const Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    CircularProgressIndicator(),
                    SizedBox(height: 12),
                    Text('正在拉取远程规则清单...'),
                  ],
                ),
              )
            : _error != null
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          const Icon(Icons.error_outline_rounded, color: Colors.redAccent, size: 42),
                          const SizedBox(height: 10),
                          Text(
                            '读取远程规则失败：\n$_error',
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: 14),
                          FilledButton.tonalIcon(
                            onPressed: _loadRemoteIndex,
                            icon: const Icon(Icons.refresh_rounded),
                            label: const Text('重试'),
                          ),
                        ],
                      ),
                    ),
                  )
                : Column(
                    children: <Widget>[
                      if ((_index?.plugins.length ?? 0) > 5) ...<Widget>[
                        TextField(
                          controller: _filterCtrl,
                          onChanged: (_) => setState(() {}),
                          decoration: const InputDecoration(
                            hintText: '搜索仓库内的规则名称...',
                            prefixIcon: Icon(Icons.search_rounded),
                            isDense: true,
                          ),
                        ),
                        const SizedBox(height: 10),
                      ],
                      Expanded(
                        child: filtered.isEmpty
                            ? const Center(child: Text('未找到匹配规则'))
                            : ListView.separated(
                                itemCount: filtered.length,
                                separatorBuilder: (_, _) => const Divider(height: 1),
                                itemBuilder: (_, i) {
                                  final entry = filtered[i];
                                  final incompatible =
                                      entry.apiLevel > AppConstants.currentPluginApiLevel;
                                  final local = installedMap[entry.id];
                                  final busy = _installingIds.contains(entry.id);
                                  return ListTile(
                                    title: Text('${entry.name} (v${entry.version})'),
                                    subtitle: Text(
                                      '${entry.engine.label} · API v${entry.apiLevel}'
                                      '${local != null ? ' · 已安装 v${local.version}' : ''}'
                                      '${entry.description.isNotEmpty ? '\n${entry.description}' : ''}',
                                    ),
                                    trailing: FilledButton.tonal(
                                      onPressed: (incompatible || busy)
                                          ? null
                                          : () => _installEntry(entry),
                                      child: Text(
                                        incompatible
                                            ? '需升级客户端'
                                            : busy
                                                ? '安装中...'
                                                : (local != null ? '重装/更新' : '安装'),
                                      ),
                                    ),
                                  );
                                },
                              ),
                      ),
                    ],
                  ),
      ),
      actions: <Widget>[
        TextButton(
          key: const Key('close_repo_store_button'),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}

class _PluginJsonDialog extends StatefulWidget {
  const _PluginJsonDialog({this.existing});

  final PluginManifest? existing;

  @override
  State<_PluginJsonDialog> createState() => _PluginJsonDialogState();
}

class _PluginJsonDialogState extends State<_PluginJsonDialog> {
  late final TextEditingController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController(
      text: widget.existing != null ? widget.existing!.toPrettyJson() : '',
    );
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final existing = widget.existing;
    return AlertDialog(
      title: Text(existing == null ? '导入规则（JSON / JS 或链接）' : '编辑规则：${existing.name}'),
      content: SizedBox(
        width: 560,
        child: TextField(
          controller: _ctrl,
          maxLines: 16,
          style: const TextStyle(fontFamily: 'monospace', fontSize: 12.5),
          decoration: const InputDecoration(
            hintText:
                '支持粘贴 .json / .js 规则直链（自动转 GitHub Raw），或直接粘贴星幕 / Kazumi JSON、TVBox T4 对象、DRPY / 标准 JS 规则脚本...',
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_ctrl.text),
          child: Text(existing == null ? '确认导入' : '保存修改'),
        ),
      ],
    );
  }
}

class _AddSubscriptionDialog extends StatefulWidget {
  const _AddSubscriptionDialog({this.existing});

  final PluginSubscription? existing;

  @override
  State<_AddSubscriptionDialog> createState() => _AddSubscriptionDialogState();
}

class _AddSubscriptionDialogState extends State<_AddSubscriptionDialog> {
  late final TextEditingController _nameCtrl;
  late final TextEditingController _urlCtrl;
  late final TextEditingController _mirrorCtrl;

  @override
  void initState() {
    super.initState();
    _nameCtrl = TextEditingController(text: widget.existing?.name ?? '');
    _urlCtrl = TextEditingController(text: widget.existing?.indexUrl ?? '');
    _mirrorCtrl = TextEditingController(text: widget.existing?.mirrorPrefix ?? '');
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _urlCtrl.dispose();
    _mirrorCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final existing = widget.existing;
    return AlertDialog(
      title: Text(existing == null ? '添加远程规则仓库 (index.json)' : '编辑订阅仓库'),
      content: SizedBox(
        width: 480,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            TextField(
              controller: _nameCtrl,
              decoration: const InputDecoration(labelText: '仓库名称（如：自用规则库）'),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _urlCtrl,
              decoration: const InputDecoration(
                labelText: '仓库主页 / index.json / 单规则链接',
                hintText: '支持 github.com 仓库链接、blob 链接或 raw index.json 链接',
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _mirrorCtrl,
              decoration: const InputDecoration(
                labelText: '国内加速镜像前缀（可选）',
                hintText: '例如 https://gh-proxy.org/',
              ),
            ),
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () {
            final name = _nameCtrl.text.trim();
            final url = _urlCtrl.text.trim();
            if (name.isEmpty || url.isEmpty) return;
            Navigator.of(context).pop(
              PluginSubscription(
                id: existing?.id ?? 'sub_${DateTime.now().millisecondsSinceEpoch}',
                name: name,
                indexUrl: url,
                mirrorPrefix: _mirrorCtrl.text.trim(),
                enabled: existing?.enabled ?? true,
                lastSyncedAt: existing?.lastSyncedAt ?? 0,
              ),
            );
          },
          child: const Text('保存订阅'),
        ),
      ],
    );
  }
}

class _RuleTesterDialog extends StatefulWidget {
  const _RuleTesterDialog({
    required this.manifest,
    required this.dio,
    required this.sniffer,
  });

  final PluginManifest manifest;
  final Dio dio;
  final MediaStreamSniffer? sniffer;

  @override
  State<_RuleTesterDialog> createState() => _RuleTesterDialogState();
}

class _RuleTesterDialogState extends State<_RuleTesterDialog> {
  final _keywordCtrl = TextEditingController(text: '大雄兔');
  bool _testing = false;
  String _logText = '输入测试片名后点击「开始测试」，将实时验证搜索、选集与视频流解析（支持无头 WebView 嗅探）。';

  @override
  void dispose() {
    _keywordCtrl.dispose();
    super.dispose();
  }

  MediaProvider _buildEngine() {
    final manifest = widget.manifest;
    switch (manifest.engine) {
      case PluginEngineType.cmsJson:
        return CmsJsonPluginEngine(manifest: manifest, dio: widget.dio);
      case PluginEngineType.xpath:
        return XPathPluginEngine(
          manifest: manifest,
          dio: widget.dio,
          sniffer: widget.sniffer,
        );
      case PluginEngineType.tvboxT4:
        return TvBoxT4PluginEngine(
          manifest: manifest,
          dio: widget.dio,
          sniffer: widget.sniffer,
        );
      case PluginEngineType.jsRule:
        return JsRulePluginEngine(
          manifest: manifest,
          dio: widget.dio,
          sniffer: widget.sniffer,
        );
      case PluginEngineType.quarkPanSearch:
        return QuarkPanSearchPluginEngine(
          manifest: manifest,
          dio: widget.dio,
          quarkClient: QuarkCloudClient(dio: widget.dio, cookie: ''),
        );
      case PluginEngineType.staticCatalog:
        return StaticCatalogPluginEngine(manifest: manifest);
      case PluginEngineType.alistWebdav:
        return WebDavAlistProvider(
          mount: CloudMountConfig(
            id: manifest.id,
            name: manifest.name,
            protocol: CloudMountProtocol.fromCode(manifest.config['protocol']?.toString()),
            baseUrl: manifest.baseUrl,
            rootPath: (manifest.config['rootPath'] ?? '/').toString(),
            username: (manifest.config['username'] ?? '').toString(),
            secretToken: (manifest.config['secretToken'] ?? '').toString(),
            createdAt: 0,
          ),
          dio: widget.dio,
        );
    }
  }

  Future<void> _runTest() async {
    final kw = _keywordCtrl.text.trim();
    if (kw.isEmpty) return;
    setState(() {
      _testing = true;
      _logText = '正在请求 ${widget.manifest.baseUrl} 搜索「$kw」...';
    });
    final sw = Stopwatch()..start();
    final buf = StringBuffer();
    try {
      final engine = _buildEngine();
      final matches = await engine.search(kw).timeout(const Duration(seconds: 15));
      buf.writeln('搜索耗时：${sw.elapsedMilliseconds} ms');
      buf.writeln('命中条目数：${matches.length}');
      if (matches.isEmpty) {
        buf.writeln('提示：未搜到条目，请检查 baseUrl、searchPath/searchUrl 或 XPath 表达式。');
      } else {
        final first = matches.first;
        buf.writeln('首条片名：${first.title}');
        final detailed = first.routes.isNotEmpty
            ? first
            : await engine.getDetail(first).timeout(const Duration(seconds: 15));
        buf.writeln('解析线路数：${detailed.routes.length}');
        for (final r in detailed.routes.take(3)) {
          buf.writeln('  · 线路「${r.name}」：共 ${r.episodes.length} 集');
        }
        if (detailed.routes.isNotEmpty && detailed.routes.first.episodes.isNotEmpty) {
          final ep1 = detailed.routes.first.episodes.first;
          final stream = await engine
              .resolvePlayStream(ep1, match: detailed)
              .timeout(const Duration(seconds: 22));
          buf.writeln('首集可播流解析成功：${stream.url}');
        }
      }
    } catch (e) {
      buf.writeln('测试失败（${sw.elapsedMilliseconds} ms）：$e');
    }
    if (mounted) {
      setState(() {
        _testing = false;
        _logText = buf.toString().trim();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('规则自测 · ${widget.manifest.name}'),
      content: SizedBox(
        width: 520,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: TextField(
                    controller: _keywordCtrl,
                    decoration: const InputDecoration(labelText: '测试关键词'),
                    onSubmitted: (_) => _runTest(),
                  ),
                ),
                const SizedBox(width: 10),
                FilledButton(
                  key: const Key('run_rule_test_button'),
                  onPressed: _testing ? null : _runTest,
                  child: Text(_testing ? '测试中...' : '开始测试'),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Container(
              constraints: const BoxConstraints(minHeight: 120, maxHeight: 260),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(10),
              ),
              child: SingleChildScrollView(
                child: SelectableText(
                  _logText,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                ),
              ),
            ),
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}

class _TvBoxImportDialog extends StatefulWidget {
  const _TvBoxImportDialog();

  @override
  State<_TvBoxImportDialog> createState() => _TvBoxImportDialogState();
}

class _TvBoxImportDialogState extends State<_TvBoxImportDialog> {
  final _ctrl = TextEditingController();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('导入 TVBox 标准配置'),
      content: SizedBox(
        width: 540,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            const Text(
              '支持粘贴标准 TVBox 配置链接（https://...）或 JSON 原文，自动导入 type=0/1 (CMS)、type=4 (T4 远程 API) 与跨平台 DRPY/JS 站点；仅限安卓 JVM 的 JAR 爬虫会自动安全跳过。',
              style: TextStyle(fontSize: 12.5),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _ctrl,
              maxLines: 8,
              decoration: const InputDecoration(
                hintText: '输入配置 URL 或粘贴包含 "sites" 数组的 TVBox JSON...',
              ),
            ),
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_ctrl.text),
          child: const Text('解析并导入'),
        ),
      ],
    );
  }
}

/// 通用 GitHub 规则仓库一键批量导入弹窗（带实时进度、可选保存热更新订阅、安全关闭）
class _GitHubBatchImportDialog extends ConsumerStatefulWidget {
  const _GitHubBatchImportDialog();

  @override
  ConsumerState<_GitHubBatchImportDialog> createState() => _GitHubBatchImportDialogState();
}

class _GitHubBatchImportDialogState extends ConsumerState<_GitHubBatchImportDialog> {
  final _urlCtrl = TextEditingController();
  final _mirrorCtrl = TextEditingController();
  bool _enableImported = true;
  bool _saveAsSubscription = true;
  bool _running = false;
  GitHubImportProgress? _progress;
  GitHubImportResult? _result;
  String? _error;

  @override
  void dispose() {
    _urlCtrl.dispose();
    _mirrorCtrl.dispose();
    super.dispose();
  }

  Future<void> _startImport() async {
    final repoUrl = _urlCtrl.text.trim();
    if (repoUrl.isEmpty) return;

    setState(() {
      _running = true;
      _error = null;
      _result = null;
      _progress = const GitHubImportProgress(stage: '正在连接仓库...');
    });

    try {
      final importer = ref.read(githubRepoImporterProvider);
      final res = await importer.importFromUrl(
        dio: ref.read(dioProvider),
        repoUrl: repoUrl,
        mirrorPrefix: _mirrorCtrl.text.trim(),
        enableImported: _enableImported,
        onProgress: (p) {
          if (mounted) setState(() => _progress = p);
        },
      );

      if (res.manifests.isNotEmpty) {
        await ref.read(installedPluginsProvider.notifier).importManifests(res.manifests);
      }

      if (_saveAsSubscription && res.resolvedIndexUrl != null) {
        await ref.read(subscriptionsProvider.notifier).upsert(
              PluginSubscription(
                id: 'gh_${res.suggestedRepoName}_${DateTime.now().millisecondsSinceEpoch}',
                name: res.suggestedRepoName.isNotEmpty ? res.suggestedRepoName : 'GitHub 规则库',
                indexUrl: res.resolvedIndexUrl!,
                mirrorPrefix: _mirrorCtrl.text.trim(),
                lastSyncedAt: DateTime.now().millisecondsSinceEpoch,
              ),
            );
      }

      if (!mounted) return;
      setState(() {
        _running = false;
        _result = res;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _running = false;
        _error = '$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final res = _result;
    return AlertDialog(
      title: const Text('一键导入 GitHub 规则仓库'),
      content: SizedBox(
        width: 540,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              const Text(
                '直接粘贴 GitHub 仓库主页（如 https://github.com/作者/仓库）、子目录或 index.json / .js 链接，自动扫描并批量导入全部星幕 / Kazumi (.json) 与 DRPY / 标准 JS (.js) 规则。',
                style: TextStyle(fontSize: 12.5),
              ),
              const SizedBox(height: 12),
              TextField(
                key: const Key('github_repo_url_field'),
                controller: _urlCtrl,
                enabled: !_running,
                decoration: const InputDecoration(
                  labelText: 'GitHub 仓库地址',
                  hintText: 'https://github.com/owner/rules-repo',
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _mirrorCtrl,
                enabled: !_running,
                decoration: const InputDecoration(
                  labelText: '国内加速镜像前缀（可选，国内访问慢时建议填写）',
                  hintText: '例如 https://gh-proxy.org/',
                ),
              ),
              const SizedBox(height: 6),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: const Text('导入后默认启用全部规则'),
                value: _enableImported,
                onChanged: _running ? null : (v) => setState(() => _enableImported = v ?? true),
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: const Text('同时保存为远程订阅（下次启动自动检查热更新）'),
                value: _saveAsSubscription,
                onChanged: _running ? null : (v) => setState(() => _saveAsSubscription = v ?? true),
              ),
              if (_running && _progress != null) ...<Widget>[
                const SizedBox(height: 10),
                LinearProgressIndicator(value: _progress!.ratio),
                const SizedBox(height: 6),
                Text(
                  '${_progress!.stage}'
                  '${_progress!.total > 0 ? '（成功 ${_progress!.successCount} · 失败 ${_progress!.failedCount}）' : ''}',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
              if (_error != null) ...<Widget>[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.redAccent.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text('导入失败：$_error', style: const TextStyle(color: Colors.redAccent)),
                ),
              ],
              if (res != null) ...<Widget>[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.green.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        '导入完成：成功导入 ${res.manifests.length} 条规则'
                        '${res.skippedIncompatibleCount > 0 ? '，跳过不兼容 ${res.skippedIncompatibleCount} 条' : ''}'
                        '${res.failedItems.isNotEmpty ? '，失败 ${res.failedItems.length} 条' : ''}。',
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      if (res.failedItems.isNotEmpty) ...<Widget>[
                        const SizedBox(height: 6),
                        Text(
                          res.failedItems.take(5).join('\n'),
                          style: const TextStyle(fontSize: 11.5),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(res != null ? '完成' : '关闭'),
        ),
        FilledButton.icon(
          key: const Key('start_github_import_button'),
          onPressed: _running ? null : _startImport,
          icon: const Icon(Icons.download_rounded, size: 18),
          label: Text(_running ? '正在导入...' : '开始一键导入'),
        ),
      ],
    );
  }
}

/// 编辑单条播放源所属分组弹窗（支持勾选已有分组 + 即时创建新分组标签）
class _EditPluginGroupsDialog extends StatefulWidget {
  const _EditPluginGroupsDialog({
    required this.pluginName,
    required this.currentGroups,
    required this.allExistingGroups,
  });

  final String pluginName;
  final List<String> currentGroups;
  final List<String> allExistingGroups;

  @override
  State<_EditPluginGroupsDialog> createState() => _EditPluginGroupsDialogState();
}

class _EditPluginGroupsDialogState extends State<_EditPluginGroupsDialog> {
  final _newGroupCtrl = TextEditingController();
  late final Set<String> _selected;
  late final List<String> _available;

  @override
  void initState() {
    super.initState();
    _selected = widget.currentGroups.toSet();
    _available = <String>{
      '主力影视',
      '追剧常用',
      '动漫专线',
      '备用源',
      ...widget.allExistingGroups,
      ...widget.currentGroups,
    }.toList();
  }

  @override
  void dispose() {
    _newGroupCtrl.dispose();
    super.dispose();
  }

  void _addCustomGroup() {
    final name = _newGroupCtrl.text.trim();
    if (name.isEmpty) return;
    setState(() {
      if (!_available.contains(name)) _available.add(name);
      _selected.add(name);
      _newGroupCtrl.clear();
    });
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('设置分组：${widget.pluginName}'),
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            const Text(
              '一个播放源可同时归属多个分组；在「发现 → 片源直览」中可直接按分组只看你挑选的好源。',
              style: TextStyle(fontSize: 12.5),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: _available.map((g) {
                final checked = _selected.contains(g);
                return FilterChip(
                  label: Text(g),
                  selected: checked,
                  onSelected: (v) {
                    setState(() {
                      if (v) {
                        _selected.add(g);
                      } else {
                        _selected.remove(g);
                      }
                    });
                  },
                );
              }).toList(),
            ),
            const SizedBox(height: 14),
            Row(
              children: <Widget>[
                Expanded(
                  child: TextField(
                    key: const Key('new_group_name_field'),
                    controller: _newGroupCtrl,
                    decoration: const InputDecoration(
                      labelText: '新建分组名',
                      hintText: '例如：高清无广、国漫专用',
                    ),
                    onSubmitted: (_) => _addCustomGroup(),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton.tonal(
                  onPressed: _addCustomGroup,
                  child: const Text('添加'),
                ),
              ],
            ),
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const Key('save_plugin_groups_button'),
          onPressed: () => Navigator.of(context).pop(_selected.toList()),
          child: const Text('保存分组'),
        ),
      ],
    );
  }
}

/// 一键批量并发测活弹窗（实时显示进度、延迟与状态，支持一键禁用全部失效/超时源）
class _BatchHealthCheckDialog extends ConsumerStatefulWidget {
  const _BatchHealthCheckDialog({required this.targets});

  final List<PluginManifest> targets;

  @override
  ConsumerState<_BatchHealthCheckDialog> createState() => _BatchHealthCheckDialogState();
}

class _BatchHealthCheckDialogState extends ConsumerState<_BatchHealthCheckDialog> {
  bool _running = true;
  PluginHealthProgress? _progress;
  List<PluginHealthReport> _reports = const <PluginHealthReport>[];

  @override
  void initState() {
    super.initState();
    Future<void>.microtask(_runCheck);
  }

  Future<void> _runCheck() async {
    final checker = ref.read(pluginHealthCheckerProvider);
    final reports = await checker.checkBatch(
      widget.targets,
      dio: ref.read(dioProvider),
      sniffer: ref.read(mediaStreamSnifferProvider),
      onProgress: (p) {
        if (mounted) {
          setState(() => _progress = p);
        }
      },
    );

    ref.read(pluginHealthMapProvider.notifier).putAll(reports);
    if (!mounted) return;
    setState(() {
      _running = false;
      _reports = reports;
    });
  }

  Future<void> _disableFailedSources() async {
    final failedIds = _reports
        .where((r) => r.status.isFailure)
        .map((r) => r.pluginId)
        .toList();
    if (failedIds.isEmpty) return;
    await ref.read(installedPluginsProvider.notifier).setEnabledBatch(failedIds, false);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('已自动禁用 ${failedIds.length} 条超时/异常播放源')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final healthyCount = _reports.where((r) => r.status == PluginHealthStatus.healthy).length;
    final failedCount = _reports.where((r) => r.status.isFailure).length;

    return AlertDialog(
      title: Text('批量测活（共 ${widget.targets.length} 条源）'),
      content: SizedBox(
        width: 560,
        height: (MediaQuery.sizeOf(context).height * 0.56).clamp(180.0, 420.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            if (_running) ...<Widget>[
              LinearProgressIndicator(value: _progress?.ratio),
              const SizedBox(height: 8),
              Text(
                _progress == null
                    ? '正在并发探测播放源响应速度与分类...'
                    : '已测 ${_progress!.completed} / ${_progress!.total} · 可用 ${_progress!.healthyCount} · 异常 ${_progress!.failedCount}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 12),
            ] else ...<Widget>[
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  '测活完成：可用 $healthyCount 条 · 无结果 ${_reports.length - healthyCount - failedCount} 条 · 超时/异常 $failedCount 条（已按响应速度排序）',
                  style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12.5),
                ),
              ),
              const SizedBox(height: 10),
            ],
            Expanded(
              child: _reports.isEmpty && _running
                  ? const Center(child: CircularProgressIndicator())
                  : ListView.separated(
                      itemCount: _reports.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (context, index) {
                        final r = _reports[index];
                        final statusColor = switch (r.status) {
                          PluginHealthStatus.healthy => Colors.greenAccent,
                          PluginHealthStatus.empty => Colors.amber,
                          PluginHealthStatus.timeout || PluginHealthStatus.error =>
                            Colors.redAccent,
                        };
                        return ListTile(
                          dense: true,
                          leading: Icon(
                            r.status == PluginHealthStatus.healthy
                                ? Icons.check_circle_rounded
                                : r.status == PluginHealthStatus.empty
                                    ? Icons.help_outline_rounded
                                    : Icons.error_outline_rounded,
                            color: statusColor,
                            size: 20,
                          ),
                          title: Text(
                            r.pluginName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            r.message,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: Text(
                            '${r.latencyMs} ms',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: statusColor,
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
      actions: <Widget>[
        if (!_running && failedCount > 0)
          FilledButton.tonalIcon(
            key: const Key('disable_failed_sources_button'),
            onPressed: _disableFailedSources,
            icon: const Icon(Icons.block_rounded, size: 18),
            label: Text('一键禁用异常源 ($failedCount)'),
          ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(_running ? '后台运行并关闭' : '完成'),
        ),
      ],
    );
  }
}
