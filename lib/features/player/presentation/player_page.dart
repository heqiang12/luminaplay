import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../../core/models/media_models.dart';
import '../../../core/providers/storage_providers.dart';
import '../../../core/storage/app_settings.dart';
import '../../../core/utils/formatters.dart';
import '../../history/data/history_repository.dart';
import '../../plugins/domain/media_provider.dart';
import '../../plugins/providers/plugin_providers.dart';
import '../domain/playback_session.dart';

/// 跨端视频播放页（Windows + Android）：
/// - 基于 media_kit (libmpv)，透传自定义 HTTP Headers（防盗链/网盘鉴权）
/// - 修复退出 dispose 落盘安全（直接持有 HistoryRepository + ProviderContainer，绝不丢进度）
/// - 支持缓冲提示、音轨/字幕轨切换、倍速、静音、线路/选集切换、播放内懒加载换源对齐、桌面快捷键与安卓沉浸横屏
class PlayerPage extends ConsumerStatefulWidget {
  const PlayerPage({super.key, required this.args});

  final PlayerLaunchArgs args;

  @override
  ConsumerState<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends ConsumerState<PlayerPage> {
  late final Player _player;
  late final VideoController _videoController;
  late final PlaybackSessionCoordinator _session;
  late final HistoryRepository _historyRepo;
  ProviderContainer? _container;
  final FocusNode _keyboardFocusNode = FocusNode();

  final List<StreamSubscription<dynamic>> _subscriptions = <StreamSubscription<dynamic>>[];

  bool _loadingStream = true;
  bool _isBuffering = false;
  String? _errorMessage;
  bool _showControls = true;
  bool _isPlaying = false;
  bool _isLandscape = false;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  double _volume = 100.0;
  double _volumeBeforeMute = 100.0;
  double _speed = 1.0;
  int _pendingSeekMs = 0;
  bool _initialSeekApplied = false;
  Tracks _tracks = const Tracks();
  Track _activeTrack = const Track();
  Timer? _hideControlsTimer;

  // 手势快进临时预览
  double? _dragSeekDeltaSec;

  static const List<double> _speedOptions = <double>[0.75, 1.0, 1.25, 1.5, 2.0, 3.0];

  bool get _isMobilePlatform => !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  @override
  void initState() {
    super.initState();
    final settings = ref.read(appSettingsProvider).asData?.value ?? const AppSettings();
    _speed = settings.defaultPlaybackSpeed;
    _historyRepo = ref.read(historyRepositoryProvider);

    _player = Player();
    _videoController = VideoController(_player);
    _pendingSeekMs = widget.args.startPositionMs;

    _session = PlaybackSessionCoordinator(
      media: widget.args.media,
      allMatches: widget.args.allMatches,
      currentMatch: widget.args.currentMatch,
      currentRoute: widget.args.currentRoute,
      currentEpisode: widget.args.currentEpisode,
      initialPositionMs: widget.args.startPositionMs,
      onSaveHistory: _safePersistHistory,
    );

    if (_isMobilePlatform) {
      unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky));
    }

    _bindPlayerStreams();
    _loadAndPlayCurrentEpisode(seekMs: widget.args.startPositionMs);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 提前捕获 ProviderContainer，保证 dispose 退出落盘后也能安全刷新全局观看历史状态
    _container ??= ProviderScope.containerOf(context, listen: false);
  }

  Future<void> _safePersistHistory(WatchHistoryEntry entry) async {
    await _historyRepo.upsertHistory(entry);
    try {
      _container?.invalidate(watchHistoryProvider);
    } catch (_) {
      // 容器已销毁时静默忽略
    }
  }

  void _bindPlayerStreams() {
    _subscriptions.add(
      _player.stream.playing.listen((playing) {
        if (!mounted) return;
        setState(() => _isPlaying = playing);
        if (!playing) {
          unawaited(_session.persistNow());
        }
      }),
    );

    _subscriptions.add(
      _player.stream.buffering.listen((buffering) {
        if (!mounted) return;
        setState(() => _isBuffering = buffering);
      }),
    );

    _subscriptions.add(
      _player.stream.position.listen((pos) {
        if (!mounted) return;
        setState(() => _position = pos);

        // 若个别封装格式忽略了 Media.start，在真正起播且时长就绪后做一次安全兜底 seek
        if (!_initialSeekApplied &&
            _pendingSeekMs > 1500 &&
            _duration.inMilliseconds > 0 &&
            _isPlaying &&
            !_isBuffering &&
            pos.inMilliseconds > 200) {
          _initialSeekApplied = true;
          if (pos.inMilliseconds < _pendingSeekMs - 4000) {
            final maxSeek =
                _duration.inMilliseconds > 1500 ? _duration.inMilliseconds - 1000 : _duration.inMilliseconds;
            final targetMs = _pendingSeekMs.clamp(0, maxSeek);
            if (targetMs > 0) {
              unawaited(_player.seek(Duration(milliseconds: targetMs)));
              return;
            }
          }
        }

        // 防止拉流/起播初始化阶段的 00:00 覆盖已保存的历史续播进度
        if (_loadingStream || _duration.inMilliseconds <= 0) return;
        if (_pendingSeekMs > 1500 && !_initialSeekApplied && pos.inMilliseconds < 1000) return;

        unawaited(
          _session.onProgressTick(
            positionMs: pos.inMilliseconds,
            durationMs: _duration.inMilliseconds,
          ),
        );
      }),
    );

    _subscriptions.add(
      _player.stream.duration.listen((dur) {
        if (!mounted) return;
        setState(() => _duration = dur);
      }),
    );

    _subscriptions.add(
      _player.stream.tracks.listen((tracks) {
        if (!mounted) return;
        setState(() => _tracks = tracks);
      }),
    );

    _subscriptions.add(
      _player.stream.track.listen((track) {
        if (!mounted) return;
        setState(() => _activeTrack = track);
      }),
    );

    _subscriptions.add(
      _player.stream.completed.listen((completed) async {
        if (!completed || !mounted) return;
        await _session.persistNow();
        final settings = ref.read(appSettingsProvider).asData?.value ?? const AppSettings();
        if (settings.autoPlayNextEpisode) {
          final nextEp = _session.peekNextEpisode();
          if (nextEp != null) {
            await _switchEpisode(_session.currentRoute, nextEp);
          }
        }
      }),
    );

    _subscriptions.add(
      _player.stream.error.listen((err) {
        if (!mounted || err.trim().isEmpty) return;
        setState(() => _errorMessage = '播放器错误：$err');
      }),
    );
  }

  MediaProvider? _findProviderById(String providerId) {
    final providers = ref.read(activeMediaProvidersProvider);
    for (final p in providers) {
      if (p.id == providerId) return p;
    }
    return null;
  }

  Future<void> _loadAndPlayCurrentEpisode({int seekMs = 0}) async {
    setState(() {
      _loadingStream = true;
      _errorMessage = null;
      _pendingSeekMs = seekMs;
      _initialSeekApplied = false;
      _position = Duration(milliseconds: seekMs);
      _duration = Duration.zero;
    });

    try {
      final provider = _findProviderById(_session.currentMatch.providerId);

      PlayStream stream;
      if (provider != null) {
        stream = await provider.resolvePlayStream(
          _session.currentEpisode,
          match: _session.currentMatch,
        );
      } else if (_session.currentEpisode.playUrl.isNotEmpty) {
        stream = PlayStream(
          url: _session.currentEpisode.playUrl,
          title: _session.currentEpisode.title,
        );
      } else {
        throw Exception('未找到对应的播放源插件：${_session.currentMatch.providerName}');
      }

      await _player.open(
        Media(
          stream.url,
          httpHeaders: stream.headers,
          start: seekMs > 1500 ? Duration(milliseconds: seekMs) : null,
        ),
        play: true,
      );
      await _player.setRate(_speed);
      await _player.setVolume(_volume);

      if (!mounted) return;
      setState(() => _loadingStream = false);
      _scheduleHideControls();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingStream = false;
        _errorMessage = '解析播放流失败：$e';
      });
    }
  }

  Future<void> _switchEpisode(PlayRoute route, EpisodeItem episode) async {
    await _session.switchEpisode(route, episode);
    await _loadAndPlayCurrentEpisode(seekMs: 0);
  }

  Future<void> _switchSource(ProviderMediaMatch rawMatch) async {
    var match = rawMatch;
    // 修复：若目标备用源（如 XPath 源）尚未拉取分集详情，先实时补全再无缝对齐
    if (match.routes.isEmpty) {
      setState(() => _loadingStream = true);
      final provider = _findProviderById(match.providerId);
      if (provider != null) {
        try {
          match = await provider.getDetail(match).timeout(const Duration(seconds: 12));
          _session.replaceMatch(match);
        } catch (_) {
          // 交由下方兜底提示
        }
      }
      if (!mounted) return;
    }

    final aligned = await _session.switchSource(match);
    if (aligned == null) {
      if (mounted) {
        setState(() => _loadingStream = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('源「${match.providerName}」暂无可播分集')),
        );
      }
      return;
    }
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '已切换至「${aligned.match.providerName}」· ${aligned.episode.title} (${formatDurationMs(aligned.startPositionMs)})',
          ),
        ),
      );
    }
    await _loadAndPlayCurrentEpisode(seekMs: aligned.startPositionMs);
  }

  void _scheduleHideControls() {
    _hideControlsTimer?.cancel();
    _hideControlsTimer = Timer(const Duration(seconds: 4), () {
      if (mounted && _isPlaying) {
        setState(() => _showControls = false);
      }
    });
  }

  void _toggleControls() {
    setState(() => _showControls = !_showControls);
    if (_showControls) _scheduleHideControls();
  }

  void _revealControlsTemporarily() {
    if (!_showControls) {
      setState(() => _showControls = true);
    }
    _scheduleHideControls();
  }

  Future<void> _seekBySeconds(int deltaSeconds) async {
    final targetMs = (_position.inMilliseconds + deltaSeconds * 1000)
        .clamp(0, _duration.inMilliseconds > 0 ? _duration.inMilliseconds : 1 << 30);
    setState(() => _position = Duration(milliseconds: targetMs));
    _session.syncPosition(targetMs, durationMs: _duration.inMilliseconds);
    await _player.seek(Duration(milliseconds: targetMs));
    await _session.persistNow();
    _scheduleHideControls();
  }

  Future<void> _adjustVolume(double delta) async {
    final next = (_volume + delta).clamp(0.0, 100.0);
    setState(() {
      _volume = next;
      if (next > 0) _volumeBeforeMute = next;
    });
    await _player.setVolume(next);
  }

  Future<void> _toggleMute() async {
    if (_volume > 0) {
      _volumeBeforeMute = _volume;
      setState(() => _volume = 0);
      await _player.setVolume(0);
    } else {
      final restored = _volumeBeforeMute > 0 ? _volumeBeforeMute : 80.0;
      setState(() => _volume = restored);
      await _player.setVolume(restored);
    }
  }

  Future<void> _toggleMobileOrientation() async {
    if (!_isMobilePlatform) return;
    final nextLandscape = !_isLandscape;
    setState(() => _isLandscape = nextLandscape);
    if (nextLandscape) {
      await SystemChrome.setPreferredOrientations(<DeviceOrientation>[
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
    } else {
      await SystemChrome.setPreferredOrientations(<DeviceOrientation>[
        DeviceOrientation.portraitUp,
      ]);
    }
  }

  void _showTracksSheet() {
    final audioTracks = _tracks.audio;
    final subtitleTracks = _tracks.subtitle;

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    '音轨与字幕轨 (libmpv)',
                    style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                  ),
                  const SizedBox(height: 12),
                  const Text('音轨', style: TextStyle(fontWeight: FontWeight.w600)),
                  const SizedBox(height: 6),
                  if (audioTracks.isEmpty)
                    const Text('当前视频仅包含默认音轨')
                  else
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: audioTracks.map((t) {
                        final label = t.title ?? t.language ?? t.id;
                        return ChoiceChip(
                          label: Text(label),
                          selected: _activeTrack.audio.id == t.id,
                          onSelected: (_) async {
                            await _player.setAudioTrack(t);
                            if (ctx.mounted) Navigator.of(ctx).pop();
                          },
                        );
                      }).toList(),
                    ),
                  const SizedBox(height: 14),
                  const Text('字幕轨', style: TextStyle(fontWeight: FontWeight.w600)),
                  const SizedBox(height: 6),
                  if (subtitleTracks.isEmpty)
                    const Text('当前视频未检测到内封字幕轨')
                  else
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: subtitleTracks.map((t) {
                        final label = t.id == 'no'
                            ? '关闭字幕'
                            : (t.title ?? t.language ?? '字幕 ${t.id}');
                        return ChoiceChip(
                          label: Text(label),
                          selected: _activeTrack.subtitle.id == t.id,
                          onSelected: (_) async {
                            await _player.setSubtitleTrack(t);
                            if (ctx.mounted) Navigator.of(ctx).pop();
                          },
                        );
                      }).toList(),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  void _showEpisodesSheet() {
    var viewingRoute = _session.currentRoute;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            return SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      '选集与线路 · ${_session.currentMatch.providerName}',
                      style:
                          Theme.of(ctx).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                    ),
                    if (_session.currentMatch.routes.length > 1) ...<Widget>[
                      const SizedBox(height: 10),
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: _session.currentMatch.routes.map((r) {
                            return Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: FilterChip(
                                label: Text('${r.name} (${r.episodes.length})'),
                                selected: r.name == viewingRoute.name,
                                onSelected: (_) => setSheetState(() => viewingRoute = r),
                              ),
                            );
                          }).toList(),
                        ),
                      ),
                    ],
                    const SizedBox(height: 12),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 360),
                      child: SingleChildScrollView(
                        child: Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: viewingRoute.episodes.map((ep) {
                            final selected = viewingRoute.name == _session.currentRoute.name &&
                                ep.id == _session.currentEpisode.id;
                            return ChoiceChip(
                              label: Text(ep.title),
                              selected: selected,
                              onSelected: (_) {
                                Navigator.of(ctx).pop();
                                _switchEpisode(viewingRoute, ep);
                              },
                            );
                          }).toList(),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  void _showSwitchSourceSheet() {
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) {
        return SafeArea(
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.all(16),
            children: <Widget>[
              Text(
                '切换播放源（自动对齐第 ${_session.currentEpisode.index} 集与当前进度）',
                style: Theme.of(ctx).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 10),
              ..._session.allMatches.map((m) {
                final isCurrent = m.providerId == _session.currentMatch.providerId &&
                    m.itemId == _session.currentMatch.itemId;
                return ListTile(
                  leading: Icon(
                    m.providerKind == ProviderKind.cloudDrive
                        ? Icons.cloud_done_rounded
                        : Icons.play_circle_outline_rounded,
                  ),
                  title: Text('${m.providerName} · ${m.title}'),
                  subtitle: Text(
                    m.totalEpisodesCount > 0
                        ? '${m.providerKind.label} · ${m.totalEpisodesCount} 集'
                        : '${m.providerKind.label} · 点击实时加载分集',
                  ),
                  trailing: isCurrent ? const Icon(Icons.check_circle_rounded) : null,
                  onTap: () {
                    Navigator.of(ctx).pop();
                    if (!isCurrent) _switchSource(m);
                  },
                );
              }),
            ],
          ),
        );
      },
    );
  }

  @override
  void dispose() {
    _hideControlsTimer?.cancel();
    // 退出前强制安全落盘最后进度（直接写 SQLite + 刷新容器，不依赖已销毁的 ref）
    unawaited(_session.persistNow());
    for (final s in _subscriptions) {
      unawaited(s.cancel());
    }
    if (_isMobilePlatform) {
      unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
      unawaited(SystemChrome.setPreferredOrientations(DeviceOrientation.values));
    }
    _keyboardFocusNode.dispose();
    unawaited(_player.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final maxMs = _duration.inMilliseconds > 0 ? _duration.inMilliseconds.toDouble() : 1.0;
    final sliderVal = _position.inMilliseconds.toDouble().clamp(0.0, maxMs);
    final nextEp = _session.peekNextEpisode();

    return KeyboardListener(
      focusNode: _keyboardFocusNode,
      autofocus: true,
      onKeyEvent: (event) {
        if (event is! KeyDownEvent) return;
        if (event.logicalKey == LogicalKeyboardKey.space) {
          _player.playOrPause();
        } else if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
          _seekBySeconds(10);
        } else if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
          _seekBySeconds(-10);
        } else if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
          _adjustVolume(10);
        } else if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
          _adjustVolume(-10);
        } else if (event.logicalKey == LogicalKeyboardKey.keyM) {
          _toggleMute();
        } else if (event.logicalKey == LogicalKeyboardKey.escape) {
          Navigator.of(context).maybePop();
        }
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            // 1. 视频画面渲染层（桌面端支持鼠标移动唤醒播控条，移动端支持点击/双击/横滑快进）
            MouseRegion(
              onHover: (_) => _revealControlsTemporarily(),
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _toggleControls,
                onDoubleTap: () => _player.playOrPause(),
                onHorizontalDragStart: (_) => setState(() => _dragSeekDeltaSec = 0),
                onHorizontalDragUpdate: (details) {
                  setState(() {
                    _dragSeekDeltaSec = (_dragSeekDeltaSec ?? 0) + details.delta.dx * 0.25;
                  });
                },
                onHorizontalDragEnd: (_) {
                  final delta = _dragSeekDeltaSec?.round() ?? 0;
                  setState(() => _dragSeekDeltaSec = null);
                  if (delta.abs() >= 1) {
                    _seekBySeconds(delta);
                  }
                },
                child: Center(
                  child: Video(
                    controller: _videoController,
                    controls: NoVideoControls,
                  ),
                ),
              ),
            ),

            // 2. 滑动快进预览徽章
            if (_dragSeekDeltaSec != null)
              Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.75),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    '${_dragSeekDeltaSec! >= 0 ? '+' : ''}${_dragSeekDeltaSec!.round()} 秒',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),

            // 3. 解析中 / 缓冲中 / 异常遮罩
            if (_loadingStream || (_isBuffering && _errorMessage == null))
              Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    const CircularProgressIndicator(),
                    const SizedBox(height: 12),
                    Text(
                      _loadingStream ? '正在解析播放地址...' : '正在缓冲...',
                      style: const TextStyle(color: Colors.white70),
                    ),
                  ],
                ),
              ),
            if (_errorMessage != null)
              Center(
                child: Container(
                  constraints: const BoxConstraints(maxWidth: 460),
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.85),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      const Icon(Icons.error_outline_rounded, color: Colors.redAccent, size: 42),
                      const SizedBox(height: 10),
                      Text(
                        _errorMessage!,
                        key: const Key('player_error_text'),
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: Colors.white),
                      ),
                      const SizedBox(height: 14),
                      Wrap(
                        spacing: 10,
                        children: <Widget>[
                          FilledButton(
                            onPressed: () => _loadAndPlayCurrentEpisode(
                              seekMs: _session.positionMs,
                            ),
                            child: const Text('重试'),
                          ),
                          if (_session.allMatches.length > 1)
                            FilledButton.tonal(
                              onPressed: _showSwitchSourceSheet,
                              child: const Text('切换播放源'),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),

            // 4. 上下播控叠加层
            if (_showControls) ...<Widget>[
              // 顶部栏
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: Container(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: <Color>[
                        Colors.black.withValues(alpha: 0.82),
                        Colors.transparent,
                      ],
                    ),
                  ),
                  child: SafeArea(
                    bottom: false,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                      child: Row(
                        children: <Widget>[
                          IconButton(
                            icon: const Icon(Icons.arrow_back_rounded, color: Colors.white),
                            onPressed: () => Navigator.of(context).pop(),
                          ),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[
                                Text(
                                  '${_session.media.title} · ${_session.currentEpisode.title}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 15,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                Text(
                                  '${_session.currentMatch.providerName} · ${_session.currentRoute.name}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(color: Colors.white70, fontSize: 12),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            tooltip: '音轨与字幕轨',
                            icon: const Icon(Icons.subtitles_outlined, color: Colors.white),
                            onPressed: _showTracksSheet,
                          ),
                          PopupMenuButton<double>(
                            tooltip: '倍速调节',
                            initialValue: _speed,
                            onSelected: (v) async {
                              setState(() => _speed = v);
                              await _player.setRate(v);
                            },
                            itemBuilder: (_) => _speedOptions
                                .map(
                                  (s) => PopupMenuItem<double>(
                                    value: s,
                                    child: Text('${s}x'),
                                  ),
                                )
                                .toList(),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
                              child: Text(
                                '${_speed}x',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ),
                          if (MediaQuery.sizeOf(context).width < 560) ...<Widget>[
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              tooltip: '切换播放源',
                              icon: const Icon(Icons.swap_horiz_rounded, color: Colors.white),
                              onPressed: _showSwitchSourceSheet,
                            ),
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              tooltip: '选集与线路',
                              icon: const Icon(Icons.playlist_play_rounded, color: Colors.white),
                              onPressed: _showEpisodesSheet,
                            ),
                          ] else ...<Widget>[
                            TextButton.icon(
                              onPressed: _showSwitchSourceSheet,
                              icon: const Icon(
                                Icons.swap_horiz_rounded,
                                color: Colors.white,
                                size: 18,
                              ),
                              label: const Text('换源', style: TextStyle(color: Colors.white)),
                            ),
                            TextButton.icon(
                              onPressed: _showEpisodesSheet,
                              icon: const Icon(
                                Icons.playlist_play_rounded,
                                color: Colors.white,
                                size: 18,
                              ),
                              label: const Text('选集', style: TextStyle(color: Colors.white)),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),

              // 底部播控条
              Positioned(
                bottom: 0,
                left: 0,
                right: 0,
                child: Container(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.bottomCenter,
                      end: Alignment.topCenter,
                      colors: <Color>[
                        Colors.black.withValues(alpha: 0.86),
                        Colors.transparent,
                      ],
                    ),
                  ),
                  child: SafeArea(
                    top: false,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Slider(
                            value: sliderVal,
                            min: 0,
                            max: maxMs,
                            onChanged: (v) {
                              setState(() => _position = Duration(milliseconds: v.round()));
                            },
                            onChangeEnd: (v) async {
                              final targetMs = v.round();
                              _session.syncPosition(targetMs, durationMs: _duration.inMilliseconds);
                              await _player.seek(Duration(milliseconds: targetMs));
                              await _session.persistNow();
                              _scheduleHideControls();
                            },
                          ),
                          Row(
                            children: <Widget>[
                              IconButton(
                                icon: Icon(
                                  _isPlaying
                                      ? Icons.pause_rounded
                                      : Icons.play_arrow_rounded,
                                  color: Colors.white,
                                ),
                                onPressed: () => _player.playOrPause(),
                              ),
                              if (nextEp != null)
                                IconButton(
                                  tooltip: '下一集：${nextEp.title}',
                                  icon: const Icon(Icons.skip_next_rounded, color: Colors.white),
                                  onPressed: () => _switchEpisode(_session.currentRoute, nextEp),
                                ),
                              const SizedBox(width: 8),
                              Text(
                                '${formatDurationMs(_position.inMilliseconds)} / ${formatDurationMs(_duration.inMilliseconds)}',
                                key: const Key('player_time_label'),
                                style: const TextStyle(color: Colors.white, fontSize: 12.5),
                              ),
                              const Spacer(),
                              IconButton(
                                visualDensity: VisualDensity.compact,
                                tooltip: _volume == 0 ? '取消静音 (M)' : '静音 (M)',
                                icon: Icon(
                                  _volume == 0
                                      ? Icons.volume_off_rounded
                                      : Icons.volume_up_rounded,
                                  color: Colors.white70,
                                  size: 20,
                                ),
                                onPressed: _toggleMute,
                              ),
                              if (MediaQuery.sizeOf(context).width >= 520)
                                SizedBox(
                                  width: 96,
                                  child: Slider(
                                    value: _volume,
                                    min: 0,
                                    max: 100,
                                    onChanged: (v) async {
                                      setState(() {
                                        _volume = v;
                                        if (v > 0) _volumeBeforeMute = v;
                                      });
                                      await _player.setVolume(v);
                                    },
                                  ),
                                ),
                              if (_isMobilePlatform)
                                IconButton(
                                  tooltip: _isLandscape ? '切换竖屏' : '横屏全屏',
                                  icon: Icon(
                                    _isLandscape
                                        ? Icons.screen_rotation_rounded
                                        : Icons.fullscreen_rounded,
                                    color: Colors.white,
                                  ),
                                  onPressed: _toggleMobileOrientation,
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
