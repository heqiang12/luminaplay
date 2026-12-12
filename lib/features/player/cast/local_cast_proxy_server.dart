import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../../core/models/media_models.dart';

/// 局域网本地 HTTP 投屏中转代理服务器：
/// 专为解决两大智能电视 DLNA 痛点设计：
/// 1. 夸克网盘 VIP 原画直链（需携带 `Cookie` + `quark-cloud-drive` UA + `Referer`）
/// 2. 带防盗链 `Referer`/`User-Agent` 的在线 `.m3u8` 切片流（自动重写主/子 m3u8 清单、`#EXT-X-KEY` 与 `#EXT-X-MAP`）
///
/// 采用零内存缓冲流式转发，完整透传 `HEAD` 与 `Range` 字节断点请求，确保电视流畅播放 4K 原盘且支持随意拖动进度条。
class LocalCastProxyServer {
  LocalCastProxyServer({this.overrideHostIp});

  static const MethodChannel _castChannel = MethodChannel('com.luminaplay.app/cast');

  /// 测试时可注入 `127.0.0.1`
  final String? overrideHostIp;

  HttpServer? _server;
  HttpClient? _httpClient;
  String? _lanIp;
  final Map<String, PlayStream> _streams = <String, PlayStream>{};
  final Random _random = Random();

  bool get isRunning => _server != null;
  int get port => _server?.port ?? 0;
  String get hostIp => _lanIp ?? '127.0.0.1';

  /// 智能判断某条流是否强烈建议启用本机代理中转
  static bool shouldRecommendProxy(PlayStream stream) {
    final lowerUrl = stream.url.toLowerCase();
    if (lowerUrl.contains('quark.cn') || lowerUrl.contains('uc.cn')) return true;
    for (final k in stream.headers.keys) {
      final lk = k.toLowerCase();
      if (lk == 'cookie' ||
          lk == 'authorization' ||
          lk == 'referer' ||
          lk == 'origin' ||
          lk == 'user-agent') {
        if ((stream.headers[k] ?? '').trim().isNotEmpty) return true;
      }
    }
    return false;
  }

  /// 启动局域网代理服务（幂等，已启动时直接复用）
  Future<void> start() async {
    if (_server != null) return;
    _lanIp = overrideHostIp ?? await resolveLanIpv4();
    _httpClient = HttpClient()
      ..autoUncompress = false
      ..connectionTimeout = const Duration(seconds: 12)
      ..badCertificateCallback = (_, _, _) => true;

    _server = await HttpServer.bind(InternetAddress.anyIPv4, 0, shared: true);
    _server!.listen(
      _handleRequest,
      onError: (_) {},
      cancelOnError: false,
    );
  }

  /// 注册一条待投屏流并返回局域网电视可直接访问的代理地址
  Future<String> registerStream(PlayStream stream) async {
    await start();
    final token = _nextToken();
    _streams[token] = stream;
    // 只保留最近 8 条会话，防止长期运行残留
    while (_streams.length > 8) {
      _streams.remove(_streams.keys.first);
    }

    final ext = _guessFileName(stream.url);
    return 'http://$hostIp:$port/stream/$token/$ext';
  }

  /// 关闭代理服务并释放端口与连接池
  Future<void> stop() async {
    _streams.clear();
    final srv = _server;
    _server = null;
    if (srv != null) {
      try {
        await srv.close(force: true);
      } catch (_) {}
    }
    final client = _httpClient;
    _httpClient = null;
    client?.close(force: true);
  }

  Future<void> _handleRequest(HttpRequest req) async {
    try {
      // 跨域与基础响应头
      req.response.headers.set('Access-Control-Allow-Origin', '*');
      req.response.headers.set('Accept-Ranges', 'bytes');

      final segments = req.uri.pathSegments;
      if (segments.length < 2) {
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
        return;
      }

      final routeType = segments[0];
      final token = segments[1];
      final stream = _streams[token];
      if (stream == null) {
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
        return;
      }

      String targetUrl;
      if (routeType == 'stream') {
        targetUrl = stream.url;
      } else if (routeType == 'seg') {
        final encoded = req.uri.queryParameters['u'] ?? '';
        if (encoded.isEmpty) {
          req.response.statusCode = HttpStatus.badRequest;
          await req.response.close();
          return;
        }
        targetUrl = utf8.decode(base64Url.decode(base64Url.normalize(encoded)));
      } else {
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
        return;
      }

      await _relayUpstream(req, token: token, targetUrl: targetUrl, headers: stream.headers);
    } catch (_) {
      try {
        await req.response.close();
      } catch (_) {}
    }
  }

  Future<void> _relayUpstream(
    HttpRequest clientReq, {
    required String token,
    required String targetUrl,
    required Map<String, String> headers,
  }) async {
    final client = _httpClient;
    if (client == null) {
      clientReq.response.statusCode = HttpStatus.serviceUnavailable;
      await clientReq.response.close();
      return;
    }

    final method = clientReq.method.toUpperCase() == 'HEAD' ? 'HEAD' : 'GET';
    final upstreamUri = Uri.parse(targetUrl);
    final upReq = await client.openUrl(method, upstreamUri);
    upReq.followRedirects = true;
    upReq.maxRedirects = 6;

    // 透传自定义防盗链 / 夸克 Cookie / User-Agent 请求头
    headers.forEach((k, v) {
      if (v.trim().isNotEmpty) {
        upReq.headers.set(k, v);
      }
    });

    // 透传电视端 Range 请求以支持拖动进度条与快进快退
    final rangeHeader = clientReq.headers.value(HttpHeaders.rangeHeader);
    if (rangeHeader != null && rangeHeader.trim().isNotEmpty) {
      upReq.headers.set(HttpHeaders.rangeHeader, rangeHeader);
    }

    final upRes = await upReq.close();
    final contentType = upRes.headers.contentType?.toString().toLowerCase() ?? '';
    final isPlaylist = method == 'GET' && _looksLikeM3u8(targetUrl, contentType);

    if (isPlaylist) {
      final rawBytes = await _collectBytes(upRes);
      final isGzip = (upRes.headers.value(HttpHeaders.contentEncodingHeader) ?? '')
          .toLowerCase()
          .contains('gzip');
      final plainBytes = isGzip ? gzip.decode(rawBytes) : rawBytes;
      final rawText = utf8.decode(plainBytes, allowMalformed: true);

      // 使用最终重定向后的有效 URL 解析 m3u8 内的相对路径
      final effectiveBaseUri =
          upRes.redirects.isNotEmpty ? upRes.redirects.last.location : upstreamUri;
      final proxyOrigin = 'http://$hostIp:$port';
      final rewritten = rewriteM3u8Playlist(
        playlistText: rawText,
        baseUri: effectiveBaseUri,
        proxyOrigin: proxyOrigin,
        token: token,
      );
      final outBytes = utf8.encode(rewritten);

      clientReq.response.statusCode = upRes.statusCode;
      clientReq.response.headers
          .set(HttpHeaders.contentTypeHeader, 'application/vnd.apple.mpegurl; charset=utf-8');
      clientReq.response.headers.set(HttpHeaders.contentLengthHeader, outBytes.length);
      clientReq.response.add(outBytes);
      await clientReq.response.close();
      return;
    }

    // 二进制媒体流 / 夸克原画 4K 文件：零内存缓冲直接透传
    clientReq.response.statusCode = upRes.statusCode;
    final upCt = upRes.headers.value(HttpHeaders.contentTypeHeader);
    if (upCt != null && upCt.isNotEmpty) {
      clientReq.response.headers.set(HttpHeaders.contentTypeHeader, upCt);
    }
    final upLen = upRes.headers.value(HttpHeaders.contentLengthHeader);
    if (upLen != null && upLen.isNotEmpty) {
      clientReq.response.headers.set(HttpHeaders.contentLengthHeader, upLen);
    }
    final upRange = upRes.headers.value(HttpHeaders.contentRangeHeader);
    if (upRange != null && upRange.isNotEmpty) {
      clientReq.response.headers.set(HttpHeaders.contentRangeHeader, upRange);
    }
    final upAcceptRanges = upRes.headers.value(HttpHeaders.acceptRangesHeader);
    clientReq.response.headers.set(
      HttpHeaders.acceptRangesHeader,
      (upAcceptRanges != null && upAcceptRanges.isNotEmpty) ? upAcceptRanges : 'bytes',
    );

    if (method == 'HEAD') {
      await upRes.drain<void>();
      await clientReq.response.close();
      return;
    }

    try {
      await clientReq.response.addStream(upRes);
    } catch (_) {
      // 电视切集、拖动进度条或主动断开连接时安全结束
    } finally {
      try {
        await clientReq.response.close();
      } catch (_) {}
    }
  }

  /// 将 HLS `.m3u8` 中的相对/绝对分片路径、子列表、`#EXT-X-KEY` 与 `#EXT-X-MAP` 全部重写为代理地址
  static String rewriteM3u8Playlist({
    required String playlistText,
    required Uri baseUri,
    required String proxyOrigin,
    required String token,
  }) {
    String toProxyUrl(String rawRef) {
      final resolved = baseUri.resolve(rawRef.trim()).toString();
      final encoded = base64Url.encode(utf8.encode(resolved));
      return '$proxyOrigin/seg/$token?u=$encoded';
    }

    final uriAttrRe = RegExp(r'URI="([^"]+)"');
    final out = StringBuffer();
    final lines = playlistText.split(RegExp(r'\r?\n'));
    for (final line in lines) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) {
        out.writeln();
        continue;
      }
      if (trimmed.startsWith('#')) {
        if (trimmed.contains('URI="')) {
          final replaced = line.replaceAllMapped(
            uriAttrRe,
            (m) => 'URI="${toProxyUrl(m.group(1)!)}"',
          );
          out.writeln(replaced);
        } else {
          out.writeln(line);
        }
        continue;
      }
      out.writeln(toProxyUrl(trimmed));
    }
    return out.toString();
  }

  /// 自动解析本机局域网 IPv4（优先 Android 原生 Wi-Fi 地址，其次 Dart 网卡列表私有段）
  static Future<String> resolveLanIpv4() async {
    if (!kIsWeb && Platform.isAndroid) {
      try {
        final ip = await _castChannel.invokeMethod<String>('getWifiIpAddress');
        if (ip != null && ip.trim().isNotEmpty && ip != '127.0.0.1') {
          return ip.trim();
        }
      } catch (_) {}
    }

    try {
      final interfaces = await NetworkInterface.list(
        includeLoopback: false,
        type: InternetAddressType.IPv4,
      );
      String? bestIp;
      var bestScore = -1;
      for (final iface in interfaces) {
        final name = iface.name.toLowerCase();
        if (_isVirtualInterface(name)) continue;
        for (final addr in iface.addresses) {
          final ip = addr.address;
          if (addr.isLoopback || ip.startsWith('169.254.')) continue;
          var score = 0;
          if (ip.startsWith('192.168.')) {
            score += 30;
          } else if (ip.startsWith('10.')) {
            score += 20;
          } else if (RegExp(r'^172\.(1[6-9]|2\d|3[0-1])\.').hasMatch(ip)) {
            score += 15;
          }
          if (name.contains('wlan') || name.contains('wi-fi') || name.contains('wifi')) {
            score += 10;
          } else if (name.contains('eth') || name.contains('en')) {
            score += 6;
          }
          if (score > bestScore) {
            bestScore = score;
            bestIp = ip;
          }
        }
      }
      if (bestIp != null) return bestIp;
    } catch (_) {}

    return '127.0.0.1';
  }

  static bool _isVirtualInterface(String lowerName) {
    const blocked = <String>[
      'docker',
      'vethernet',
      'wsl',
      'vmware',
      'virtualbox',
      'vbox',
      'hyper-v',
      'tailscale',
      'zerotier',
      'tun',
      'tap',
      'utun',
      'loopback',
    ];
    return blocked.any(lowerName.contains);
  }

  static bool _looksLikeM3u8(String url, String contentType) {
    final lowerUrl = url.toLowerCase();
    return lowerUrl.contains('.m3u8') ||
        contentType.contains('mpegurl') ||
        contentType.contains('vnd.apple.mpegurl');
  }

  static String _guessFileName(String url) {
    final lower = url.toLowerCase();
    if (lower.contains('.m3u8')) return 'index.m3u8';
    if (lower.contains('.mkv')) return 'video.mkv';
    if (lower.contains('.ts')) return 'video.ts';
    return 'video.mp4';
  }

  Future<List<int>> _collectBytes(HttpClientResponse res) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in res) {
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  String _nextToken() {
    const chars = 'abcdefghijklmnopqrstuvwxyz0123456789';
    return List<String>.generate(12, (_) => chars[_random.nextInt(chars.length)]).join();
  }
}
