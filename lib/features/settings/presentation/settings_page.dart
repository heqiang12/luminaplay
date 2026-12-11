import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/constants/app_constants.dart';
import '../../../core/providers/storage_providers.dart';
import '../../../core/storage/app_settings.dart';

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
  bool _initialized = false;

  @override
  void dispose() {
    _tmdbKeyCtrl.dispose();
    _tmdbApiBaseCtrl.dispose();
    _tmdbImgBaseCtrl.dispose();
    _bgmBaseCtrl.dispose();
    super.dispose();
  }

  void _syncControllers(AppSettings settings) {
    if (_initialized) return;
    _initialized = true;
    _tmdbKeyCtrl.text = settings.tmdbApiKey;
    _tmdbApiBaseCtrl.text = settings.tmdbApiBase;
    _tmdbImgBaseCtrl.text = settings.tmdbImageBase;
    _bgmBaseCtrl.text = settings.bangumiApiBase;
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
                        '元数据中心（TMDB + Bangumi）',
                        style: Theme.of(context)
                            .textTheme
                            .titleMedium
                            ?.copyWith(fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '填写免费的 TMDB v3 API Key 解锁全品类电影/剧集/综艺榜单；如国内直连缓慢，可直接填写自定义反代域名。',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: _tmdbKeyCtrl,
                        decoration: const InputDecoration(
                          labelText: 'TMDB API Key (v3)',
                          hintText: '留空时将免 Key 使用 Bangumi 放送表',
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

              // 4. 关于信息
              const Card(
                child: ListTile(
                  leading: Icon(Icons.info_outline_rounded),
                  title: Text('${AppConstants.appDisplayName} v${AppConstants.appVersion}'),
                  subtitle: Text(
                    '插件引擎 API Level ${AppConstants.currentPluginApiLevel} · Windows + Android 跨平台开源架构',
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
