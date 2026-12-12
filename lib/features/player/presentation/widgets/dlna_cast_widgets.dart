import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../../core/utils/formatters.dart';
import '../../cast/dlna_cast_service.dart';

/// 投屏设备选择结果
class DlnaCastSelection {
  const DlnaCastSelection({
    required this.device,
    required this.useProxy,
  });

  final DlnaDevice device;
  final bool useProxy;
}

/// 局域网 DLNA 电视设备扫描与选择底部弹窗
class DlnaDevicePickerSheet extends StatefulWidget {
  const DlnaDevicePickerSheet({
    super.key,
    required this.castService,
    required this.initialUseProxy,
    required this.proxyRecommended,
    this.connectedDevice,
  });

  final DlnaCastService castService;
  final bool initialUseProxy;
  final bool proxyRecommended;
  final DlnaDevice? connectedDevice;

  @override
  State<DlnaDevicePickerSheet> createState() => _DlnaDevicePickerSheetState();
}

class _DlnaDevicePickerSheetState extends State<DlnaDevicePickerSheet> {
  final List<DlnaDevice> _devices = <DlnaDevice>[];
  late bool _useProxy;
  bool _scanning = true;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    _useProxy = widget.initialUseProxy;
    if (widget.connectedDevice != null) {
      _devices.add(widget.connectedDevice!);
    }
    unawaited(_scanDevices());
  }

  Future<void> _scanDevices() async {
    setState(() {
      _scanning = true;
      _errorText = null;
      _devices.clear();
      if (widget.connectedDevice != null) {
        _devices.add(widget.connectedDevice!);
      }
    });

    try {
      final found = await widget.castService.discoverDevices(
        timeout: const Duration(seconds: 4),
        onDeviceFound: (device) {
          if (!mounted) return;
          final exists = _devices.any(
            (d) => d.avTransportControlUrl == device.avTransportControlUrl,
          );
          if (!exists) {
            setState(() => _devices.add(device));
          }
        },
      );
      if (!mounted) return;
      for (final d in found) {
        if (!_devices.any((e) => e.avTransportControlUrl == d.avTransportControlUrl)) {
          _devices.add(d);
        }
      }
      setState(() => _scanning = false);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _scanning = false;
        _errorText = '扫描局域网设备失败：$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                const Icon(Icons.cast_rounded, color: Color(0xFF22D3EE)),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '投屏到电视 (DLNA)',
                    style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                  ),
                ),
                TextButton.icon(
                  onPressed: _scanning ? null : _scanDevices,
                  icon: _scanning
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.refresh_rounded, size: 18),
                  label: Text(_scanning ? '扫描中...' : '重新扫描'),
                ),
              ],
            ),
            const SizedBox(height: 6),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: const Text('本机局域网代理中转'),
              subtitle: Text(
                widget.proxyRecommended
                    ? '当前片源含夸克 Cookie 或防盗链头，已自动开启代理确保电视可播'
                    : '开启后由本机转发视频流并重写 m3u8；电视黑屏或 403 时请开启',
                style: theme.textTheme.bodySmall,
              ),
              value: _useProxy,
              onChanged: (v) => setState(() => _useProxy = v),
            ),
            const Divider(height: 16),
            if (_errorText != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Text(
                  _errorText!,
                  style: TextStyle(color: theme.colorScheme.error, fontSize: 13),
                ),
              ),
            if (_devices.isEmpty && _scanning)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 28),
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      CircularProgressIndicator(),
                      SizedBox(height: 12),
                      Text('正在搜索同一 Wi-Fi 下的智能电视 / 盒子...'),
                    ],
                  ),
                ),
              )
            else if (_devices.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 20),
                child: Column(
                  children: <Widget>[
                    const Icon(Icons.tv_off_rounded, size: 40, color: Colors.white54),
                    const SizedBox(height: 8),
                    const Text(
                      '未发现可用的 DLNA 投屏设备',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '请确认：① 手机与电视连接同一个 Wi-Fi；② 电视已开启投屏/DLNA（或打开乐播投屏）；③ 路由器未开启 AP 隔离。',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ),
              )
            else
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 280),
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: _devices.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 4),
                  itemBuilder: (context, index) {
                    final d = _devices[index];
                    final isConnected = widget.connectedDevice?.avTransportControlUrl ==
                        d.avTransportControlUrl;
                    return ListTile(
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      leading: Icon(
                        Icons.tv_rounded,
                        color: isConnected ? const Color(0xFF22D3EE) : null,
                      ),
                      title: Text(
                        d.friendlyName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      subtitle: d.subtitle.isNotEmpty
                          ? Text(
                              d.subtitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            )
                          : null,
                      trailing: isConnected
                          ? const Chip(label: Text('已连接'))
                          : const Icon(Icons.chevron_right_rounded),
                      onTap: () {
                        Navigator.of(context).pop(
                          DlnaCastSelection(device: d, useProxy: _useProxy),
                        );
                      },
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 正在投屏时的全屏电视遥控面板（覆盖在播放画布上，手机息屏前可随时调进度、切集与退回手机续播）
class DlnaCastControlOverlay extends StatelessWidget {
  const DlnaCastControlOverlay({
    super.key,
    required this.device,
    required this.mediaTitle,
    required this.episodeTitle,
    required this.providerLabel,
    required this.usingProxy,
    required this.isPlaying,
    required this.statusText,
    required this.position,
    required this.duration,
    required this.hasNextEpisode,
    required this.onBack,
    required this.onPlayPause,
    required this.onSeek,
    required this.onSeekDeltaSeconds,
    required this.onNextEpisode,
    required this.onSwitchDevice,
    required this.onShowEpisodes,
    required this.onShowSources,
    required this.onExitCast,
    this.onVolumeDelta,
  });

  final DlnaDevice device;
  final String mediaTitle;
  final String episodeTitle;
  final String providerLabel;
  final bool usingProxy;
  final bool isPlaying;
  final String statusText;
  final Duration position;
  final Duration duration;
  final bool hasNextEpisode;
  final VoidCallback onBack;
  final VoidCallback onPlayPause;
  final ValueChanged<Duration> onSeek;
  final ValueChanged<int> onSeekDeltaSeconds;
  final VoidCallback onNextEpisode;
  final VoidCallback onSwitchDevice;
  final VoidCallback onShowEpisodes;
  final VoidCallback onShowSources;
  final VoidCallback onExitCast;
  final ValueChanged<int>? onVolumeDelta;

  @override
  Widget build(BuildContext context) {
    final maxMs = duration.inMilliseconds > 0 ? duration.inMilliseconds.toDouble() : 1.0;
    final currentMs = position.inMilliseconds.toDouble().clamp(0.0, maxMs);

    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[
            Color(0xFF0E1726),
            Color(0xFF090D16),
          ],
        ),
      ),
      child: SafeArea(
        child: Column(
          children: <Widget>[
            // 顶部栏
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              child: Row(
                children: <Widget>[
                  IconButton(
                    icon: const Icon(Icons.arrow_back_rounded, color: Colors.white),
                    onPressed: onBack,
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          '$mediaTitle · $episodeTitle',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Text(
                          providerLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Colors.white60, fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                  TextButton.icon(
                    onPressed: onExitCast,
                    icon: const Icon(Icons.cast_connected_rounded, color: Color(0xFF22D3EE), size: 18),
                    label: const Text('退出投屏', style: TextStyle(color: Color(0xFF22D3EE))),
                  ),
                ],
              ),
            ),

            // 中央状态卡片
            Expanded(
              child: Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Container(
                        width: 72,
                        height: 72,
                        decoration: BoxDecoration(
                          color: const Color(0xFF22D3EE).withAlpha(28),
                          shape: BoxShape.circle,
                          border: Border.all(color: const Color(0xFF22D3EE).withAlpha(90)),
                        ),
                        child: const Icon(
                          Icons.tv_rounded,
                          size: 36,
                          color: Color(0xFF22D3EE),
                        ),
                      ),
                      const SizedBox(height: 14),
                      Text(
                        '正在投屏至：${device.friendlyName}',
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        alignment: WrapAlignment.center,
                        children: <Widget>[
                          _StatusPill(
                            label: statusText,
                            color: const Color(0xFF22C55E),
                          ),
                          _StatusPill(
                            label: usingProxy ? '本机代理中转（支持夸克/防盗链）' : '电视直连模式',
                            color: const Color(0xFF22D3EE),
                          ),
                        ],
                      ),
                      if (usingProxy) ...<Widget>[
                        const SizedBox(height: 8),
                        const Text(
                          '代理中转模式下请保持星幕在前台或后台运行，避免断流',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: Colors.white54, fontSize: 12),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),

            // 底部遥控进度与按钮区
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 4, 18, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Slider(
                    value: currentMs,
                    min: 0,
                    max: maxMs,
                    onChanged: (_) {},
                    onChangeEnd: (v) => onSeek(Duration(milliseconds: v.round())),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    child: Row(
                      children: <Widget>[
                        Text(
                          formatDurationMs(position.inMilliseconds),
                          style: const TextStyle(color: Colors.white70, fontSize: 12),
                        ),
                        const Spacer(),
                        Text(
                          formatDurationMs(duration.inMilliseconds),
                          style: const TextStyle(color: Colors.white70, fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: <Widget>[
                      IconButton(
                        tooltip: '快退 15 秒',
                        iconSize: 30,
                        color: Colors.white,
                        icon: const Icon(Icons.replay_10_rounded),
                        onPressed: () => onSeekDeltaSeconds(-15),
                      ),
                      const SizedBox(width: 14),
                      FilledButton(
                        style: FilledButton.styleFrom(
                          shape: const CircleBorder(),
                          padding: const EdgeInsets.all(16),
                        ),
                        onPressed: onPlayPause,
                        child: Icon(
                          isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                          size: 32,
                        ),
                      ),
                      const SizedBox(width: 14),
                      IconButton(
                        tooltip: '快进 15 秒',
                        iconSize: 30,
                        color: Colors.white,
                        icon: const Icon(Icons.forward_10_rounded),
                        onPressed: () => onSeekDeltaSeconds(15),
                      ),
                      if (hasNextEpisode) ...<Widget>[
                        const SizedBox(width: 10),
                        IconButton(
                          tooltip: '下一集',
                          iconSize: 28,
                          color: Colors.white,
                          icon: const Icon(Icons.skip_next_rounded),
                          onPressed: onNextEpisode,
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 14),
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    alignment: WrapAlignment.center,
                    children: <Widget>[
                      OutlinedButton.icon(
                        onPressed: onSwitchDevice,
                        icon: const Icon(Icons.tv_rounded, size: 16),
                        label: const Text('换电视'),
                      ),
                      OutlinedButton.icon(
                        onPressed: onShowEpisodes,
                        icon: const Icon(Icons.playlist_play_rounded, size: 16),
                        label: const Text('选集'),
                      ),
                      OutlinedButton.icon(
                        onPressed: onShowSources,
                        icon: const Icon(Icons.swap_horiz_rounded, size: 16),
                        label: const Text('换源'),
                      ),
                      if (onVolumeDelta != null && device.renderingControlUrl.isNotEmpty) ...<Widget>[
                        OutlinedButton.icon(
                          onPressed: () => onVolumeDelta!(-10),
                          icon: const Icon(Icons.volume_down_rounded, size: 16),
                          label: const Text('音量-'),
                        ),
                        OutlinedButton.icon(
                          onPressed: () => onVolumeDelta!(10),
                          icon: const Icon(Icons.volume_up_rounded, size: 16),
                          label: const Text('音量+'),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withAlpha(32),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: color.withAlpha(90)),
      ),
      child: Text(
        label,
        style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w600),
      ),
    );
  }
}
