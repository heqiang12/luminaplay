import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/models/media_models.dart';
import '../../../core/providers/storage_providers.dart';
import '../../../core/utils/formatters.dart';
import '../../catalog/presentation/widgets/media_poster_card.dart';
import '../../catalog/providers/catalog_providers.dart';
import '../../detail/presentation/media_detail_page.dart';
import '../../plugins/engines/quark_cloud_client.dart';
import '../../plugins/engines/quark_drive_provider.dart';
import '../../plugins/engines/webdav_alist_provider.dart';
import '../../plugins/providers/plugin_providers.dart';

/// 片库与网盘页面：观看历史 / 追剧收藏 / AList & WebDAV 网盘挂载兼容管理
class LibraryPage extends ConsumerWidget {
  const LibraryPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return DefaultTabController(
      length: 3,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('片库与网盘'),
          bottom: const TabBar(
            tabs: <Tab>[
              Tab(text: '观看历史'),
              Tab(text: '追剧收藏'),
              Tab(text: '网盘挂载'),
            ],
          ),
        ),
        body: const TabBarView(
          children: <Widget>[
            _HistoryTab(),
            _FavoritesTab(),
            _CloudMountsTab(),
          ],
        ),
      ),
    );
  }
}

class _HistoryTab extends ConsumerWidget {
  const _HistoryTab();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final historyAsync = ref.watch(watchHistoryProvider);
    return historyAsync.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (err, _) => Center(child: Text('加载历史失败：$err')),
      data: (entries) {
        if (entries.isEmpty) {
          return const Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(Icons.history_rounded, size: 48),
                SizedBox(height: 10),
                Text('暂无观看记录，播放任意影视后将自动记录当前源、集数与进度'),
              ],
            ),
          );
        }
        return Column(
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
              child: Row(
                children: <Widget>[
                  Text('共 ${entries.length} 条记录'),
                  const Spacer(),
                  TextButton.icon(
                    onPressed: () => ref.read(watchHistoryProvider.notifier).clearAll(),
                    icon: const Icon(Icons.delete_sweep_outlined, size: 18),
                    label: const Text('清空历史'),
                  ),
                ],
              ),
            ),
            Expanded(
              child: ListView.separated(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
                itemCount: entries.length,
                separatorBuilder: (_, _) => const SizedBox(height: 10),
                itemBuilder: (context, index) {
                  final e = entries[index];
                  return Card(
                    child: ListTile(
                      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                      leading: CircleAvatar(
                        child: Text(e.mediaType.label.substring(0, 1)),
                      ),
                      title: Text(
                        e.mediaTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      subtitle: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          const SizedBox(height: 4),
                          Text(
                            '源：${e.providerName}${e.routeName.isNotEmpty ? ' (${e.routeName})' : ''} · '
                            '${e.episodeTitle.isNotEmpty ? e.episodeTitle : '第${e.episodeIndex}集'} · '
                            '${formatDurationMs(e.positionMs)} / ${formatDurationMs(e.durationMs)}'
                            '${e.isCompleted ? ' · 已看完' : ''}',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 6),
                          ClipRRect(
                            borderRadius: BorderRadius.circular(4),
                            child: LinearProgressIndicator(
                              value: e.progressRatio,
                              minHeight: 4,
                            ),
                          ),
                        ],
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          FilledButton.tonal(
                            style: FilledButton.styleFrom(
                              padding: const EdgeInsets.symmetric(horizontal: 10),
                              visualDensity: VisualDensity.compact,
                            ),
                            onPressed: () => context.push('/detail', extra: e.toMediaItem()),
                            child: const Text('继续看'),
                          ),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            tooltip: '删除记录',
                            icon: const Icon(Icons.close_rounded, size: 18),
                            onPressed: () {
                              ref.read(watchHistoryProvider.notifier).remove(e.mediaUid);
                            },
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
    );
  }
}

class _FavoritesTab extends ConsumerWidget {
  const _FavoritesTab();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final favAsync = ref.watch(favoritesProvider);
    return favAsync.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (err, _) => Center(child: Text('加载收藏失败：$err')),
      data: (items) {
        if (items.isEmpty) {
          return const Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(Icons.bookmark_border_rounded, size: 48),
                SizedBox(height: 10),
                Text('暂未收藏追剧，在任意影视详情页点击「加入追剧」即可收藏'),
              ],
            ),
          );
        }
        final width = MediaQuery.sizeOf(context).width;
        final cols = width >= 1200
            ? 6
            : width >= 840
                ? 4
                : 2;
        return GridView.builder(
          padding: const EdgeInsets.all(16),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: cols,
            mainAxisSpacing: 14,
            crossAxisSpacing: 14,
            childAspectRatio: 0.62,
          ),
          itemCount: items.length,
          itemBuilder: (context, i) {
            final fav = items[i];
            return MediaPosterCard(
              item: fav.toMediaItem(),
              onTap: () => context.push('/detail', extra: fav.toMediaItem()),
            );
          },
        );
      },
    );
  }
}

class _CloudMountsTab extends ConsumerStatefulWidget {
  const _CloudMountsTab();

  @override
  ConsumerState<_CloudMountsTab> createState() => _CloudMountsTabState();
}

class _CloudMountsTabState extends ConsumerState<_CloudMountsTab> {
  final _shareUrlCtrl = TextEditingController();
  bool _resolvingShare = false;

  @override
  void dispose() {
    _shareUrlCtrl.dispose();
    super.dispose();
  }

  Future<void> _showMountDialog(
    BuildContext context,
    WidgetRef ref, {
    CloudMountConfig? existing,
  }) async {
    final config = await showDialog<CloudMountConfig>(
      context: context,
      builder: (_) => _CloudMountFormDialog(existing: existing),
    );
    if (config != null) {
      await ref.read(cloudMountsProvider.notifier).upsert(config);
    }
  }

  Future<void> _openQuarkShare() async {
    final raw = _shareUrlCtrl.text.trim();
    final parsedRef = QuarkCloudClient.parseShareUrl(raw);
    if (parsedRef == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('请粘贴有效的夸克分享链接（含 pan.quark.cn/s/...）')),
      );
      return;
    }

    final client = ref.read(quarkCloudClientProvider);
    if (!client.hasCookie) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('请先到「设置中心 → 夸克网盘直连」填入夸克 Cookie')),
      );
      return;
    }

    setState(() => _resolvingShare = true);
    try {
      final detail = await client.resolveShareFiles(
        parsedRef.canonicalUrl,
        passcode: parsedRef.passcode,
      );
      final routes = await client.expandShareToRoutes(
        parsedRef.canonicalUrl,
        passcode: parsedRef.passcode,
      );
      if (!mounted) return;
      setState(() => _resolvingShare = false);

      if (routes.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('该夸克分享中未找到可播放视频文件')),
        );
        return;
      }

      final title = detail.title.isNotEmpty ? detail.title : '夸克分享 (${parsedRef.pwdId})';
      final media = MediaItem(
        uid: 'quark:share:${parsedRef.pwdId}',
        category: MediaCategory.tv,
        title: title,
        overview: '来自夸克网盘分享直连：${parsedRef.canonicalUrl}',
        metadataSource: 'quark_share',
        directProviderId: QuarkShareDirectProvider.providerId,
        directProviderItemId: parsedRef.canonicalUrl,
      );
      final match = ProviderMediaMatch(
        providerId: QuarkShareDirectProvider.providerId,
        providerName: '夸克分享直连',
        providerKind: ProviderKind.cloudDrive,
        itemId: parsedRef.canonicalUrl,
        title: title,
        remarks: '夸克原画 · ${detail.videoFiles.length} 个视频',
        routes: routes,
      );

      unawaited(
        context.push(
          '/detail',
          extra: MediaDetailRouteArgs(media: media, initialMatch: match),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _resolvingShare = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('$e')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final mountsAsync = ref.watch(cloudMountsProvider);
    final quarkClient = ref.watch(quarkCloudClientProvider);
    return mountsAsync.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (err, _) => Center(child: Text('加载网盘配置失败：$err')),
      data: (mounts) {
        return ListView(
          padding: const EdgeInsets.all(16),
          children: <Widget>[
            // 1. 夸克分享链接直看卡片
            Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        const Icon(Icons.bolt_rounded, color: Color(0xFF22D3EE)),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            '夸克分享链接直看（原画 4K）',
                            style: Theme.of(context)
                                .textTheme
                                .titleSmall
                                ?.copyWith(fontWeight: FontWeight.w700),
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: (quarkClient.hasCookie
                                    ? const Color(0xFF22C55E)
                                    : const Color(0xFFF59E0B))
                                .withAlpha(36),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Text(
                            quarkClient.hasCookie ? '已配置 Cookie' : '未配置 Cookie',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: quarkClient.hasCookie
                                  ? const Color(0xFF22C55E)
                                  : const Color(0xFFF59E0B),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '粘贴任意夸克网盘分享链接（可带提取码），自动展开全部分集并转存原画播放，支持精确断点续播。',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      key: const Key('quark_share_url_field'),
                      controller: _shareUrlCtrl,
                      decoration: const InputDecoration(
                        labelText: '夸克分享链接 / 分享口令',
                        hintText: 'https://pan.quark.cn/s/xxxxxxxxxxxx',
                      ),
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 10,
                      runSpacing: 8,
                      children: <Widget>[
                        FilledButton.icon(
                          key: const Key('open_quark_share_button'),
                          onPressed: _resolvingShare ? null : _openQuarkShare,
                          icon: _resolvingShare
                              ? const SizedBox(
                                  width: 14,
                                  height: 14,
                                  child: CircularProgressIndicator(strokeWidth: 2),
                                )
                              : const Icon(Icons.play_arrow_rounded),
                          label: Text(_resolvingShare ? '解析中...' : '立即解析播放'),
                        ),
                        if (!quarkClient.hasCookie)
                          OutlinedButton.icon(
                            onPressed: () => context.go('/settings'),
                            icon: const Icon(Icons.settings_outlined, size: 16),
                            label: const Text('去设置 Cookie'),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            // 2. 网盘挂载管理卡片
            Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    const Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Icon(Icons.cloud_queue_rounded, color: Color(0xFF22D3EE)),
                        SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            '已原生支持夸克网盘直连、AList / OpenList 与标准 WebDAV。接入后，详情页将自动置顶搜索网盘文件、识别季集并提供原画播放。',
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    FilledButton.icon(
                      key: const Key('add_cloud_mount_button'),
                      onPressed: () => _showMountDialog(context, ref),
                      icon: const Icon(Icons.add_rounded),
                      label: const Text('添加挂载'),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            if (mounts.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 40),
                child: Center(child: Text('暂未配置网盘挂载（后续有 AList 或 WebDAV 服务器时随时点击右上添加即可）')),
              ),
            ...mounts.map((m) {
              return Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Card(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(14, 12, 10, 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Row(
                          children: <Widget>[
                            const Icon(Icons.cloud_done_rounded, color: Color(0xFF22D3EE)),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  Text(
                                    '${m.name} (${m.protocol.label})',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontWeight: FontWeight.w600),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    '${m.baseUrl} · 根目录：${m.rootPath}',
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: Theme.of(context).textTheme.bodySmall,
                                  ),
                                ],
                              ),
                            ),
                            Switch(
                              value: m.enabled,
                              onChanged: (v) {
                                ref
                                    .read(cloudMountsProvider.notifier)
                                    .upsert(m.copyWith(enabled: v));
                              },
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: <Widget>[
                            TextButton(
                              onPressed: () async {
                                if (m.protocol == CloudMountProtocol.quarkNative) {
                                  try {
                                    final cookie = m.secretToken.trim().isNotEmpty
                                        ? m.secretToken.trim()
                                        : ref.read(quarkCloudClientProvider).cookie;
                                    final info = await QuarkCloudClient(
                                      dio: ref.read(dioProvider),
                                      cookie: cookie,
                                    ).verifyAccount();
                                    if (context.mounted) {
                                      ScaffoldMessenger.of(context).showSnackBar(
                                        SnackBar(
                                          content: Text(
                                            '夸克直连成功：${info.nickname}（${info.memberLabel}）',
                                          ),
                                        ),
                                      );
                                    }
                                  } catch (e) {
                                    if (context.mounted) {
                                      ScaffoldMessenger.of(context).showSnackBar(
                                        SnackBar(content: Text('夸克测通失败：$e')),
                                      );
                                    }
                                  }
                                  return;
                                }
                                final ok = await WebDavAlistProvider(
                                  mount: m,
                                  dio: ref.read(dioProvider),
                                ).testConnection();
                                if (context.mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content:
                                          Text(ok ? '连接成功：${m.name}' : '连接失败，请检查地址与鉴权信息'),
                                    ),
                                  );
                                }
                              },
                              child: const Text('测通'),
                            ),
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              tooltip: '删除挂载',
                              icon: const Icon(Icons.delete_outline_rounded),
                              onPressed: () => ref.read(cloudMountsProvider.notifier).remove(m.id),
                            ),
                          ],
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
    );
  }
}

class _CloudMountFormDialog extends StatefulWidget {
  const _CloudMountFormDialog({this.existing});

  final CloudMountConfig? existing;

  @override
  State<_CloudMountFormDialog> createState() => _CloudMountFormDialogState();
}

class _CloudMountFormDialogState extends State<_CloudMountFormDialog> {
  late final TextEditingController _nameCtrl;
  late final TextEditingController _urlCtrl;
  late final TextEditingController _rootCtrl;
  late final TextEditingController _userCtrl;
  late final TextEditingController _tokenCtrl;
  late CloudMountProtocol _protocol;

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    _nameCtrl = TextEditingController(text: existing?.name ?? '');
    _urlCtrl = TextEditingController(text: existing?.baseUrl ?? '');
    _rootCtrl = TextEditingController(text: existing?.rootPath ?? '/');
    _userCtrl = TextEditingController(text: existing?.username ?? '');
    _tokenCtrl = TextEditingController(text: existing?.secretToken ?? '');
    _protocol = existing?.protocol ?? CloudMountProtocol.alistApi;
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _urlCtrl.dispose();
    _rootCtrl.dispose();
    _userCtrl.dispose();
    _tokenCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final existing = widget.existing;
    return AlertDialog(
      title: Text(existing == null ? '添加网盘挂载 (AList / WebDAV)' : '编辑网盘挂载'),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              DropdownButtonFormField<CloudMountProtocol>(
                initialValue: _protocol,
                decoration: const InputDecoration(labelText: '协议类型'),
                items: CloudMountProtocol.values
                    .map(
                      (p) => DropdownMenuItem<CloudMountProtocol>(
                        value: p,
                        child: Text(p.label),
                      ),
                    )
                    .toList(),
                onChanged: (v) {
                  if (v != null) setState(() => _protocol = v);
                },
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _nameCtrl,
                decoration: InputDecoration(
                  labelText: '挂载名称',
                  hintText: _protocol == CloudMountProtocol.quarkNative
                      ? '如：我的夸克网盘'
                      : '如：我的夸克 (AList)',
                ),
              ),
              if (_protocol != CloudMountProtocol.quarkNative) ...<Widget>[
                const SizedBox(height: 10),
                TextField(
                  controller: _urlCtrl,
                  decoration: InputDecoration(
                    labelText: '服务地址',
                    hintText: _protocol == CloudMountProtocol.alistApi
                        ? 'http://192.168.1.2:5244'
                        : 'https://dav.example.com/dav',
                  ),
                ),
              ],
              const SizedBox(height: 10),
              TextField(
                controller: _rootCtrl,
                decoration: InputDecoration(
                  labelText: _protocol == CloudMountProtocol.quarkNative
                      ? '起始目录 FID（默认 0 为根目录）'
                      : '影视根目录路径',
                  hintText: _protocol == CloudMountProtocol.quarkNative ? '0' : '/quark/影视',
                ),
              ),
              if (_protocol == CloudMountProtocol.webdav) ...<Widget>[
                const SizedBox(height: 10),
                TextField(
                  controller: _userCtrl,
                  decoration: const InputDecoration(labelText: '用户名（可选）'),
                ),
              ],
              const SizedBox(height: 10),
              TextField(
                controller: _tokenCtrl,
                obscureText: true,
                decoration: InputDecoration(
                  labelText: _protocol == CloudMountProtocol.quarkNative
                      ? '夸克 Cookie（留空则复用设置中心全局 Cookie）'
                      : (_protocol == CloudMountProtocol.alistApi
                          ? 'AList Token（可选）'
                          : '密码 / Cookie（可选）'),
                ),
              ),
            ],
          ),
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
            final url = _protocol == CloudMountProtocol.quarkNative
                ? QuarkCloudClient.defaultDriveApiBase
                : _urlCtrl.text.trim();
            if (name.isEmpty || url.isEmpty) return;
            Navigator.of(context).pop(
              CloudMountConfig(
                id: existing?.id ?? 'mount_${DateTime.now().millisecondsSinceEpoch}',
                name: name,
                protocol: _protocol,
                baseUrl: url,
                rootPath: _rootCtrl.text.trim().isEmpty
                    ? (_protocol == CloudMountProtocol.quarkNative ? '0' : '/')
                    : _rootCtrl.text.trim(),
                username: _userCtrl.text.trim(),
                secretToken: _tokenCtrl.text.trim(),
                enabled: existing?.enabled ?? true,
                createdAt: existing?.createdAt ?? DateTime.now().millisecondsSinceEpoch,
              ),
            );
          },
          child: const Text('保存挂载'),
        ),
      ],
    );
  }
}
