import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/constants/app_constants.dart';
import '../../../core/providers/storage_providers.dart';
import '../../../core/storage/app_settings.dart';
import '../../catalog/providers/catalog_providers.dart';
import '../../plugins/engines/quark_cloud_client.dart';
import '../data/app_update_service.dart';
import '../providers/update_providers.dart';

/// 设置中心：TMDB 反代与元数据配置、热更新与播放偏好、跨端数据快照备份恢复
class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({super.key});

  @override
  ConsumerState<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends ConsumerState<SettingsPage> {
  final _tmdbKeyCtrl = TextEditingController();
  final _tmdbApiBaseCtrl = TextEditingController();
  final _tmdbImgBaseCtrl = TextEditingController();
  final _bgmBaseCtrl = TextEditingController();
  final _updateMirrorCtrl = TextEditingController();
  final _quarkCookieCtrl = TextEditingController();
  final _quarkTempFolderCtrl = TextEditingController();
  bool _initialized = false;
  bool _checkingAppUpdate = false;
  bool _obscureQuarkCookie = true;
  bool _verifyingQuark = false;
  bool _clearingQuarkTemp = false;
  QuarkAccountInfo? _quarkAccountInfo;

  @override
  void dispose() {
    _tmdbKeyCtrl.dispose();
    _tmdbApiBaseCtrl.dispose();
    _tmdbImgBaseCtrl.dispose();
    _bgmBaseCtrl.dispose();
    _updateMirrorCtrl.dispose();
    _quarkCookieCtrl.dispose();
    _quarkTempFolderCtrl.dispose();
    super.dispose();
  }

  void _syncControllers(AppSettings settings) {
    if (_initialized) return;
    _initialized = true;
    _tmdbKeyCtrl.text = settings.tmdbApiKey;
    _tmdbApiBaseCtrl.text = settings.tmdbApiBase;
    _tmdbImgBaseCtrl.text = settings.tmdbImageBase;
    _bgmBaseCtrl.text = settings.bangumiApiBase;
    _updateMirrorCtrl.text = settings.updateMirrorPrefix;
    _quarkCookieCtrl.text = settings.quarkCookie;
    _quarkTempFolderCtrl.text = settings.quarkTempFolder;
  }

  Future<void> _saveQuarkConfig(AppSettings current) async {
    final next = current.copyWith(
      quarkCookie: _quarkCookieCtrl.text.trim(),
      quarkTempFolder: _quarkTempFolderCtrl.text.trim().isEmpty
          ? QuarkCloudClient.defaultTempFolderName
          : _quarkTempFolderCtrl.text.trim(),
    );
    await ref.read(appSettingsProvider.notifier).updateSettings(next);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('夸克网盘直连配置已保存，已自动启用个人盘与分享直解')),
      );
    }
  }

  Future<void> _verifyQuarkAccount(AppSettings current) async {
    final cookie = _quarkCookieCtrl.text.trim();
    if (cookie.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('请先粘贴夸克网盘 Cookie')),
      );
      return;
    }
    setState(() => _verifyingQuark = true);
    try {
      // 校验前先同步保存，确保全局生效
      if (cookie != current.quarkCookie) {
        await ref.read(appSettingsProvider.notifier).updateSettings(
              current.copyWith(
                quarkCookie: cookie,
                quarkTempFolder: _quarkTempFolderCtrl.text.trim().isEmpty
                    ? QuarkCloudClient.defaultTempFolderName
                    : _quarkTempFolderCtrl.text.trim(),
              ),
            );
      }
      final client = QuarkCloudClient(
        dio: ref.read(dioProvider),
        cookie: cookie,
        tempFolderName: _quarkTempFolderCtrl.text.trim().isEmpty
            ? QuarkCloudClient.defaultTempFolderName
            : _quarkTempFolderCtrl.text.trim(),
        maxTempFiles: current.quarkMaxTempFiles,
        preferOriginalStream: current.quarkPreferOriginal,
      );
      final info = await client.verifyAccount();
      if (!mounted) return;
      setState(() {
        _quarkAccountInfo = info;
        _verifyingQuark = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '夸克账号验证成功：${info.nickname}（${info.memberLabel}）'
            '${info.capacitySummary.isNotEmpty ? ' · ${info.capacitySummary}' : ''}',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _verifyingQuark = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('$e')),
      );
    }
  }

  Future<void> _clearQuarkTemp(AppSettings current) async {
    final cookie = _quarkCookieCtrl.text.trim();
    if (cookie.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('请先填写夸克 Cookie')),
      );
      return;
    }
    setState(() => _clearingQuarkTemp = true);
    try {
      final client = QuarkCloudClient(
        dio: ref.read(dioProvider),
        cookie: cookie,
        tempFolderName: _quarkTempFolderCtrl.text.trim().isEmpty
            ? QuarkCloudClient.defaultTempFolderName
            : _quarkTempFolderCtrl.text.trim(),
      );
      final removed = await client.clearTempFolder();
      if (!mounted) return;
      setState(() => _clearingQuarkTemp = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            removed > 0 ? '已清理临时播放目录内 $removed 个缓存文件' : '临时播放目录当前为空',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _clearingQuarkTemp = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('清理失败：$e')),
      );
    }
  }

  Future<void> _saveUpdateMirror(AppSettings current) async {
    await ref.read(appSettingsProvider.notifier).updateSettings(
          current.copyWith(updateMirrorPrefix: _updateMirrorCtrl.text.trim()),
        );
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('更新下载加速镜像已保存')),
      );
    }
  }

  Future<void> _checkAppUpdate(AppSettings settings) async {
    setState(() => _checkingAppUpdate = true);
    try {
      final info = await ref
          .read(appUpdateServiceProvider)
          .checkForUpdate(dio: ref.read(dioProvider))
          .timeout(const Duration(seconds: 15));
      ref.read(availableAppUpdateProvider.notifier).setRelease(info.hasUpdate ? info : null);
      if (!mounted) return;
      setState(() => _checkingAppUpdate = false);
      if (!info.hasUpdate) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('当前已是最新版本（v${info.currentVersion}）')),
        );
        return;
      }
      await showDialog<void>(
        context: context,
        barrierDismissible: true,
        builder: (_) => _AppUpdateDialog(
          release: info,
          mirrorPrefix: _updateMirrorCtrl.text.trim().isNotEmpty
              ? _updateMirrorCtrl.text.trim()
              : settings.updateMirrorPrefix,
        ),
      );
    } catch (e) {
      if (mounted) {
        setState(() => _checkingAppUpdate = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('检查更新失败：$e')),
        );
      }
    } finally {
      if (mounted && _checkingAppUpdate) setState(() => _checkingAppUpdate = false);
    }
  }

  Future<void> _saveMetadataConfig(AppSettings current) async {
    final next = current.copyWith(
      tmdbApiKey: _tmdbKeyCtrl.text.trim(),
      tmdbApiBase: _tmdbApiBaseCtrl.text.trim().isEmpty
          ? AppConstants.defaultTmdbApiBase
          : _tmdbApiBaseCtrl.text.trim(),
      tmdbImageBase: _tmdbImgBaseCtrl.text.trim().isEmpty
          ? AppConstants.defaultTmdbImageBase
          : _tmdbImgBaseCtrl.text.trim(),
      bangumiApiBase: _bgmBaseCtrl.text.trim().isEmpty
          ? AppConstants.defaultBangumiApiBase
          : _bgmBaseCtrl.text.trim(),
    );
    await ref.read(appSettingsProvider.notifier).updateSettings(next);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('元数据与镜像配置已保存，发现页将自动生效')),
      );
    }
  }

  Future<void> _exportBackup() async {
    final json = await ref.read(appDatabaseProvider).exportSnapshotJson();
    await Clipboard.setData(ClipboardData(text: json));
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('已复制备份快照 JSON 到剪贴板'),
        content: SizedBox(
          width: 520,
          height: 320,
          child: SingleChildScrollView(child: SelectableText(json)),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  Future<void> _importBackup() async {
    final rawJson = await showDialog<String>(
      context: context,
      builder: (_) => const _BackupImportDialog(),
    );
    if (rawJson == null || rawJson.trim().isEmpty) return;
    try {
      final merged = await ref.read(appDatabaseProvider).importSnapshotJson(rawJson);
      ref.invalidate(watchHistoryProvider);
      ref.invalidate(favoritesProvider);
      ref.invalidate(subscriptionsProvider);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('快照导入成功，合并 $merged 条记录')),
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

  @override
  Widget build(BuildContext context) {
    final settingsAsync = ref.watch(appSettingsProvider);
    final availableUpdate = ref.watch(availableAppUpdateProvider);

    return Scaffold(
      appBar: AppBar(title: const Text('设置中心')),
      body: settingsAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, _) => Center(child: Text('读取设置失败：$err')),
        data: (settings) {
          _syncControllers(settings);
          return ListView(
            padding: const EdgeInsets.all(16),
            children: <Widget>[
              // 1. 元数据与国内反代镜像配置
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        '元数据中心（豆瓣直连 + TMDB + Bangumi）',
                        style: Theme.of(context)
                            .textTheme
                            .titleMedium
                            ?.copyWith(fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '默认支持国内免代理直连豆瓣全品类影视榜单；配置 TMDB Key 后可在「智能 / 豆瓣直连 / TMDB」间自由切换，TMDB 超时时自动回退豆瓣。',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                      const SizedBox(height: 12),
                      SizedBox(
                        width: double.infinity,
                        child: SegmentedButton<String>(
                          key: const Key('metadata_source_selector'),
                          segments: const <ButtonSegment<String>>[
                            ButtonSegment<String>(
                              value: 'auto',
                              label: Text('智能回退'),
                            ),
                            ButtonSegment<String>(
                              value: 'douban',
                              label: Text('豆瓣直连'),
                            ),
                            ButtonSegment<String>(
                              value: 'tmdb',
                              label: Text('TMDB 优先'),
                            ),
                          ],
                          selected: <String>{
                            const <String>{'auto', 'douban', 'tmdb'}
                                    .contains(settings.metadataSource)
                                ? settings.metadataSource
                                : 'auto',
                          },
                          onSelectionChanged: (sel) {
                            if (sel.isEmpty) return;
                            ref
                                .read(appSettingsProvider.notifier)
                                .updateSettings(settings.copyWith(metadataSource: sel.first));
                          },
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: _tmdbKeyCtrl,
                        decoration: const InputDecoration(
                          labelText: 'TMDB API Key (v3，可选)',
                          hintText: '留空时自动使用国内免代理豆瓣影视榜单',
                        ),
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: _tmdbApiBaseCtrl,
                        decoration: const InputDecoration(
                          labelText: 'TMDB API 地址 / 反代镜像',
                        ),
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: _tmdbImgBaseCtrl,
                        decoration: const InputDecoration(
                          labelText: 'TMDB 海报图片地址 / 反代镜像',
                        ),
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: _bgmBaseCtrl,
                        decoration: const InputDecoration(
                          labelText: 'Bangumi API 地址',
                        ),
                      ),
                      const SizedBox(height: 14),
                      Wrap(
                        spacing: 10,
                        children: <Widget>[
                          FilledButton.icon(
                            onPressed: () => _saveMetadataConfig(settings),
                            icon: const Icon(Icons.save_rounded),
                            label: const Text('保存配置'),
                          ),
                          OutlinedButton(
                            onPressed: () {
                              _tmdbApiBaseCtrl.text = AppConstants.defaultTmdbApiBase;
                              _tmdbImgBaseCtrl.text = AppConstants.defaultTmdbImageBase;
                              _bgmBaseCtrl.text = AppConstants.defaultBangumiApiBase;
                            },
                            child: const Text('恢复默认地址'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),

              const SizedBox(height: 14),

              // 1.5 夸克网盘直连（VIP 原画 4K / 个人盘搜索 / 网盘影视分享直解）
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          const Icon(Icons.cloud_done_rounded, color: Color(0xFF22D3EE)),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              '夸克网盘直连（VIP 原画 4K / 网盘搜片）',
                              style: Theme.of(context)
                                  .textTheme
                                  .titleMedium
                                  ?.copyWith(fontWeight: FontWeight.w700),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '填入夸克 Cookie 后，Windows 与 Android 双端直接免服务器解锁：① 个人夸克网盘置顶搜片原画播放；② 所有插件/JS/T4 源返回的夸克分享链接自动展开分集并转存原画秒播；③ 片库粘贴任意夸克分享链接即点即看。',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                      if (_quarkAccountInfo != null) ...<Widget>[
                        const SizedBox(height: 10),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                          decoration: BoxDecoration(
                            color: Theme.of(context).colorScheme.primaryContainer.withAlpha(80),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            '已连接：${_quarkAccountInfo!.nickname} · ${_quarkAccountInfo!.memberLabel}'
                            '${_quarkAccountInfo!.capacitySummary.isNotEmpty ? ' · ${_quarkAccountInfo!.capacitySummary}' : ''}',
                            style: Theme.of(context)
                                .textTheme
                                .bodySmall
                                ?.copyWith(fontWeight: FontWeight.w600),
                          ),
                        ),
                      ],
                      const SizedBox(height: 12),
                      TextField(
                        key: const Key('quark_cookie_field'),
                        controller: _quarkCookieCtrl,
                        obscureText: _obscureQuarkCookie,
                        maxLines: 1,
                        decoration: InputDecoration(
                          labelText: '夸克网盘 Cookie',
                          hintText: '浏览器打开 pan.quark.cn 登录后从开发者工具复制 Cookie',
                          suffixIcon: IconButton(
                            tooltip: _obscureQuarkCookie ? '显示 Cookie' : '隐藏 Cookie',
                            icon: Icon(
                              _obscureQuarkCookie
                                  ? Icons.visibility_off_outlined
                                  : Icons.visibility_outlined,
                            ),
                            onPressed: () =>
                                setState(() => _obscureQuarkCookie = !_obscureQuarkCookie),
                          ),
                        ),
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: _quarkTempFolderCtrl,
                        decoration: const InputDecoration(
                          labelText: '分享播放专属临时目录名',
                          hintText: 'LuminaPlay临时播放',
                        ),
                      ),
                      const SizedBox(height: 6),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('优先 VIP 满速原画直链'),
                        subtitle: const Text('开启直连原画文件（4K/杜比/多音轨），受限时自动回退转码流'),
                        value: settings.quarkPreferOriginal,
                        onChanged: (v) {
                          ref
                              .read(appSettingsProvider.notifier)
                              .updateSettings(settings.copyWith(quarkPreferOriginal: v));
                        },
                      ),
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('临时目录自动清理上限'),
                        subtitle: const Text('超出上限自动删除最旧缓存文件，避免占用网盘空间'),
                        trailing: DropdownButton<int>(
                          value: const <int>[5, 10, 15, 30].contains(settings.quarkMaxTempFiles)
                              ? settings.quarkMaxTempFiles
                              : 15,
                          items: const <int>[5, 10, 15, 30]
                              .map((n) => DropdownMenuItem<int>(value: n, child: Text('$n 个文件')))
                              .toList(),
                          onChanged: (v) {
                            if (v != null) {
                              ref
                                  .read(appSettingsProvider.notifier)
                                  .updateSettings(settings.copyWith(quarkMaxTempFiles: v));
                            }
                          },
                        ),
                      ),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 10,
                        runSpacing: 8,
                        children: <Widget>[
                          FilledButton.icon(
                            key: const Key('save_quark_config_button'),
                            onPressed: () => _saveQuarkConfig(settings),
                            icon: const Icon(Icons.save_rounded),
                            label: const Text('保存夸克配置'),
                          ),
                          FilledButton.tonalIcon(
                            key: const Key('verify_quark_account_button'),
                            onPressed: _verifyingQuark ? null : () => _verifyQuarkAccount(settings),
                            icon: _verifyingQuark
                                ? const SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(strokeWidth: 2),
                                  )
                                : const Icon(Icons.verified_user_outlined),
                            label: Text(_verifyingQuark ? '验证中...' : '验证账号 / VIP'),
                          ),
                          OutlinedButton.icon(
                            key: const Key('clear_quark_temp_button'),
                            onPressed: _clearingQuarkTemp ? null : () => _clearQuarkTemp(settings),
                            icon: const Icon(Icons.cleaning_services_outlined),
                            label: Text(_clearingQuarkTemp ? '清理中...' : '清空临时目录'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),

              const SizedBox(height: 14),

              // 2. 规则更新与播放偏好
              Card(
                child: Column(
                  children: <Widget>[
                    SwitchListTile(
                      title: const Text('启动时自动检查远程规则热更新'),
                      subtitle: const Text('拉取订阅仓库的 index.json，自动增量升级本地已安装规则'),
                      value: settings.autoUpdatePlugins,
                      onChanged: (v) {
                        ref
                            .read(appSettingsProvider.notifier)
                            .updateSettings(settings.copyWith(autoUpdatePlugins: v));
                      },
                    ),
                    const Divider(height: 1),
                    SwitchListTile(
                      title: const Text('当前集播完自动连播下一集'),
                      value: settings.autoPlayNextEpisode,
                      onChanged: (v) {
                        ref
                            .read(appSettingsProvider.notifier)
                            .updateSettings(settings.copyWith(autoPlayNextEpisode: v));
                      },
                    ),
                    const Divider(height: 1),
                    SwitchListTile(
                      title: const Text('深色影院主题'),
                      value: settings.darkMode,
                      onChanged: (v) {
                        ref
                            .read(appSettingsProvider.notifier)
                            .updateSettings(settings.copyWith(darkMode: v));
                      },
                    ),
                    const Divider(height: 1),
                    ListTile(
                      title: const Text('默认播放倍速'),
                      trailing: DropdownButton<double>(
                        value: settings.defaultPlaybackSpeed,
                        items: const <double>[0.75, 1.0, 1.25, 1.5, 2.0]
                            .map((s) => DropdownMenuItem<double>(value: s, child: Text('${s}x')))
                            .toList(),
                        onChanged: (v) {
                          if (v != null) {
                            ref
                                .read(appSettingsProvider.notifier)
                                .updateSettings(settings.copyWith(defaultPlaybackSpeed: v));
                          }
                        },
                      ),
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 14),

              // 3. 跨端数据备份与同步（Windows <-> Android）
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        '数据备份与双端合并（Windows ↔ Android）',
                        style: Theme.of(context)
                            .textTheme
                            .titleMedium
                            ?.copyWith(fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '导出观看历史、追剧收藏与规则订阅为 JSON 快照（默认脱敏网盘密钥），导入另一台设备时按最新观看时间戳智能合并。',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 10,
                        children: <Widget>[
                          FilledButton.tonalIcon(
                            onPressed: _exportBackup,
                            icon: const Icon(Icons.upload_rounded),
                            label: const Text('导出 JSON 快照'),
                          ),
                          OutlinedButton.icon(
                            onPressed: _importBackup,
                            icon: const Icon(Icons.download_rounded),
                            label: const Text('导入合并快照'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),

              const SizedBox(height: 14),

              // 4. 客户端版本与一键自动升级（GitHub Releases）
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          const Icon(Icons.system_update_rounded),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[
                                Text(
                                  '${AppConstants.appDisplayName} v${AppConstants.appVersion}',
                                  style: Theme.of(context)
                                      .textTheme
                                      .titleMedium
                                      ?.copyWith(fontWeight: FontWeight.w700),
                                ),
                                Text(
                                  availableUpdate != null && availableUpdate.hasUpdate
                                      ? '发现新版本 ${availableUpdate.tagName}，支持 Windows 自动覆盖重启 / Android 一键安装'
                                      : '插件引擎 API Level ${AppConstants.currentPluginApiLevel} · GitHub Releases 自动升级',
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('启动时自动检查客户端新版本'),
                        value: settings.autoCheckAppUpdate,
                        onChanged: (v) {
                          ref
                              .read(appSettingsProvider.notifier)
                              .updateSettings(settings.copyWith(autoCheckAppUpdate: v));
                        },
                      ),
                      const SizedBox(height: 6),
                      Row(
                        children: <Widget>[
                          Expanded(
                            child: TextField(
                              controller: _updateMirrorCtrl,
                              decoration: const InputDecoration(
                                labelText: '安装包下载加速镜像前缀（可选）',
                                hintText: '例如 https://gh-proxy.org/',
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          OutlinedButton(
                            onPressed: () => _saveUpdateMirror(settings),
                            child: const Text('保存'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 10,
                        runSpacing: 8,
                        children: <Widget>[
                          FilledButton.icon(
                            key: const Key('check_app_update_button'),
                            onPressed: _checkingAppUpdate
                                ? null
                                : () => _checkAppUpdate(settings),
                            icon: _checkingAppUpdate
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(strokeWidth: 2),
                                  )
                                : const Icon(Icons.cloud_download_outlined),
                            label: Text(
                              _checkingAppUpdate
                                  ? '正在检查...'
                                  : (availableUpdate != null && availableUpdate.hasUpdate
                                      ? '立即升级 ${availableUpdate.tagName}'
                                      : '检查客户端更新'),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _BackupImportDialog extends StatefulWidget {
  const _BackupImportDialog();

  @override
  State<_BackupImportDialog> createState() => _BackupImportDialogState();
}

class _BackupImportDialogState extends State<_BackupImportDialog> {
  final _ctrl = TextEditingController();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('导入跨端备份快照 JSON'),
      content: SizedBox(
        width: 520,
        child: TextField(
          controller: _ctrl,
          maxLines: 10,
          decoration: const InputDecoration(
            hintText: '粘贴由另一台设备（Windows 或 Android）导出的 JSON 快照，观看历史将按最新时间自动合并...',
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
          child: const Text('开始合并'),
        ),
      ],
    );
  }
}

/// 客户端一键下载与安装更新弹窗（实时进度条 + 取消下载 + 自动拉起系统安装/覆盖重启）
class _AppUpdateDialog extends ConsumerStatefulWidget {
  const _AppUpdateDialog({
    required this.release,
    required this.mirrorPrefix,
  });

  final AppReleaseInfo release;
  final String mirrorPrefix;

  @override
  ConsumerState<_AppUpdateDialog> createState() => _AppUpdateDialogState();
}

class _AppUpdateDialogState extends ConsumerState<_AppUpdateDialog> {
  bool _downloading = false;
  bool _installing = false;
  int _received = 0;
  int _total = 0;
  String? _statusMessage;
  String? _error;
  CancelToken? _cancelToken;

  @override
  void dispose() {
    _cancelToken?.cancel('dialog_closed');
    super.dispose();
  }

  Future<void> _startDownloadAndInstall() async {
    final asset = widget.release.matchedAsset;
    if (asset == null) {
      setState(() => _error = '当前 Release 中未找到适配本设备平台的安装包，请前往 GitHub Releases 手动下载。');
      return;
    }

    final token = CancelToken();
    setState(() {
      _downloading = true;
      _installing = false;
      _received = 0;
      _total = asset.sizeBytes;
      _error = null;
      _statusMessage = '正在下载 ${asset.name}...';
      _cancelToken = token;
    });

    try {
      final service = ref.read(appUpdateServiceProvider);
      final file = await service.downloadAsset(
        dio: ref.read(dioProvider),
        asset: asset,
        mirrorPrefix: widget.mirrorPrefix,
        cancelToken: token,
        onProgress: (received, total) {
          if (!mounted) return;
          setState(() {
            _received = received;
            if (total > 0) _total = total;
          });
        },
      );

      if (!mounted) return;
      setState(() {
        _downloading = false;
        _installing = true;
        _statusMessage = '下载完成，正在准备安装...';
      });

      final installMsg = await service.installDownloadedPackage(file);
      if (!mounted) return;
      setState(() {
        _installing = false;
        _statusMessage = installMsg;
      });
    } catch (e) {
      if (!mounted) return;
      if (e is DioException && CancelToken.isCancel(e)) {
        setState(() {
          _downloading = false;
          _installing = false;
          _statusMessage = '已取消下载';
        });
      } else {
        setState(() {
          _downloading = false;
          _installing = false;
          _error = '$e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final release = widget.release;
    final asset = release.matchedAsset;
    final ratio = (_total > 0) ? (_received / _total).clamp(0.0, 1.0) : null;
    final receivedMb = (_received / (1024 * 1024)).toStringAsFixed(1);
    final totalMb = _total > 0 ? (_total / (1024 * 1024)).toStringAsFixed(1) : '?';

    return AlertDialog(
      title: Text('发现新版本 ${release.tagName}'),
      content: SizedBox(
        width: 500,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                '当前版本：v${release.currentVersion} → 最新版本：v${release.version}',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              if (asset != null) ...<Widget>[
                const SizedBox(height: 6),
                Text(
                  '适配安装包：${asset.name}（${asset.formattedSize}）',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
              if (release.releaseNotes.isNotEmpty) ...<Widget>[
                const SizedBox(height: 12),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    release.releaseNotes,
                    style: const TextStyle(fontSize: 12.5),
                  ),
                ),
              ],
              if (_downloading || _installing) ...<Widget>[
                const SizedBox(height: 14),
                LinearProgressIndicator(value: _installing ? null : ratio),
                const SizedBox(height: 6),
                Text(
                  _installing
                      ? (_statusMessage ?? '正在启动安装...')
                      : '已下载 $receivedMb MB / $totalMb MB'
                          '${ratio != null ? ' (${(ratio * 100).toStringAsFixed(0)}%)' : ''}',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ] else if (_statusMessage != null) ...<Widget>[
                const SizedBox(height: 12),
                Text(
                  _statusMessage!,
                  style: const TextStyle(color: Colors.greenAccent, fontWeight: FontWeight.w600),
                ),
              ],
              if (_error != null) ...<Widget>[
                const SizedBox(height: 10),
                Text(
                  '更新失败：$_error',
                  style: const TextStyle(color: Colors.redAccent),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () {
            _cancelToken?.cancel('user_cancelled');
            Navigator.of(context).pop();
          },
          child: Text(_downloading ? '取消下载' : '稍后'),
        ),
        FilledButton.icon(
          key: const Key('confirm_download_update_button'),
          onPressed: (_downloading || _installing || asset == null)
              ? null
              : _startDownloadAndInstall,
          icon: const Icon(Icons.download_rounded, size: 18),
          label: Text(_downloading ? '下载中...' : (_installing ? '安装中...' : '立即下载并升级')),
        ),
      ],
    );
  }
}
