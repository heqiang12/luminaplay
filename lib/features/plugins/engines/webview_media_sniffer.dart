import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../../../core/models/media_models.dart';

/// 通用媒体流嗅探器抽象接口（解耦无头浏览器实现，便于单元测试注入）
abstract class MediaStreamSniffer {
  Future<PlayStream?> sniffMediaStream({
    required String pageUrl,
    Map<String, String> headers = const <String, String>{},
    String title = '',
    Duration timeout = const Duration(seconds: 16),
  });
}

/// 媒体流 URL 精准识别器（纯 Dart，过滤图片/脚本/播放器包装页，识别真实 HLS/MP4/FLV/MKV 流）
class MediaUrlMatcher {
  MediaUrlMatcher._();

  static final RegExp _ignoredExtRegex = RegExp(
    r'\.(?:js|css|png|jpe?g|gif|webp|svg|ico|woff2?|ttf|eot|json|html?|php|asp|jsp)(?:$|\?)',
    caseSensitive: false,
  );

  static final RegExp _directMediaExtRegex = RegExp(
    r'\.(?:m3u8|mp4|flv|mkv|mpd|webm)(?:$|\?|&)',
    caseSensitive: false,
  );

  /// 判断给定 URL 是否为真实可播媒体流（排除播放器包装页 `?url=xxx.m3u8` 与静态资源）
  static bool isCandidateMediaUrl(String rawUrl) {
    final trimmed = rawUrl.trim();
    if (!trimmed.startsWith('http://') && !trimmed.startsWith('https://')) {
      return false;
    }

    final uri = Uri.tryParse(trimmed);
    if (uri == null) return false;
    final pathLower = uri.path.toLowerCase();

    // 排除静态前端资源及包装 HTML 页面（避免把 player.html?url=xxx.m3u8 误判为真实视频流）
    if (_ignoredExtRegex.hasMatch(pathLower)) {
      return false;
    }
    // 排除常见广告/统计域名或切片 ts（优先抓 m3u8 索引而非单个 ts 碎片）
    if (pathLower.endsWith('.ts') || pathLower.endsWith('.m4s')) {
      return false;
    }

    if (_directMediaExtRegex.hasMatch(pathLower)) {
      return true;
    }

    // 兼容无后缀但路径含典型媒体流关键字的接口（如 /hls/、/stream/、/video/ 且 query 含 m3u8/mp4）
    final fullLower = trimmed.toLowerCase();
    if ((pathLower.contains('m3u8') || pathLower.contains('playlist')) &&
        !fullLower.contains('player')) {
      return true;
    }
    return false;
  }

  /// 从播放器包装 URL 的 query 参数中尝试直接提取明文媒体直链（如 `player.html?url=https://.../index.m3u8`）
  static String? extractEmbeddedMediaUrl(String wrapperUrl) {
    final uri = Uri.tryParse(wrapperUrl);
    if (uri == null) return null;
    for (final value in uri.queryParameters.values) {
      final decoded = Uri.decodeComponent(value).trim();
      if (isCandidateMediaUrl(decoded)) {
        return decoded;
      }
    }
    return null;
  }
}

/// 基于 flutter_inappwebview 的双端无头媒体流嗅探器（Windows WebView2 + Android WebView）
class InAppWebViewMediaSniffer implements MediaStreamSniffer {
  const InAppWebViewMediaSniffer();

  static const String _consolePrefix = '__LUMINA_MEDIA__:';

  /// 注入至主框架及所有嵌套 iframe 的轻量嗅探脚本：监听 fetch / XHR / <video> 真实媒体地址
  static const String _hookScript = '''
(function() {
  if (window.__luminaSniffHooked) return;
  window.__luminaSniffHooked = true;
  var PREFIX = '$_consolePrefix';
  function report(u) {
    try {
      if (!u || typeof u !== 'string') return;
      var abs = new URL(u, window.location.href).href;
      if (/\\.(m3u8|mp4|flv|mkv|mpd)(\\?|\$|&)/i.test(abs)) {
        console.log(PREFIX + abs);
      }
    } catch (e) {}
  }
  var origFetch = window.fetch;
  if (origFetch) {
    window.fetch = function(input, init) {
      try {
        var url = (typeof input === 'string') ? input : (input && input.url);
        report(url);
      } catch (e) {}
      return origFetch.apply(this, arguments);
    };
  }
  var origOpen = XMLHttpRequest.prototype.open;
  if (origOpen) {
    XMLHttpRequest.prototype.open = function(method, url) {
      report(url);
      return origOpen.apply(this, arguments);
    };
  }
  function scanVideos() {
    try {
      var nodes = document.querySelectorAll('video, video source');
      for (var i = 0; i < nodes.length; i++) {
        var src = nodes[i].currentSrc || nodes[i].src || nodes[i].getAttribute('src');
        if (src) report(src);
      }
    } catch (e) {}
  }
  setInterval(scanVideos, 900);
})();
''';

  bool get _isSupportedPlatform => !kIsWeb && (Platform.isWindows || Platform.isAndroid);

  @override
  Future<PlayStream?> sniffMediaStream({
    required String pageUrl,
    Map<String, String> headers = const <String, String>{},
    String title = '',
    Duration timeout = const Duration(seconds: 16),
  }) async {
    if (!_isSupportedPlatform) return null;

    // 若 URL 本身已通过 query 明文携带了媒体直链，秒出结果无需拉起浏览器
    final embedded = MediaUrlMatcher.extractEmbeddedMediaUrl(pageUrl);
    if (embedded != null) {
      return PlayStream(
        url: embedded,
        headers: headers,
        title: title,
      );
    }

    final completer = Completer<PlayStream?>();
    HeadlessInAppWebView? headless;
    Timer? timer;

    void tryComplete(String candidateUrl, {Map<String, String>? extraHeaders}) {
      if (completer.isCompleted) return;
      final normalized = candidateUrl.trim();
      String? matchedUrl;
      if (MediaUrlMatcher.isCandidateMediaUrl(normalized)) {
        matchedUrl = normalized;
      } else {
        matchedUrl = MediaUrlMatcher.extractEmbeddedMediaUrl(normalized);
      }
      if (matchedUrl == null) return;

      final mergedHeaders = <String, String>{
        'Referer': pageUrl,
        ...headers,
        ...?extraHeaders,
      };
      completer.complete(
        PlayStream(
          url: matchedUrl,
          headers: mergedHeaders,
          title: title,
        ),
      );
    }

    try {
      final userAgent = headers['User-Agent'] ??
          'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/128.0.0.0 Safari/537.36';

      headless = HeadlessInAppWebView(
        initialUrlRequest: URLRequest(
          url: WebUri(pageUrl),
          headers: headers.isNotEmpty ? headers : null,
        ),
        initialSettings: InAppWebViewSettings(
          javaScriptEnabled: true,
          mediaPlaybackRequiresUserGesture: false,
          userAgent: userAgent,
          isInspectable: false,
          blockNetworkImage: true,
          mixedContentMode: MixedContentMode.MIXED_CONTENT_ALWAYS_ALLOW,
        ),
        initialUserScripts: UnmodifiableListView<UserScript>(<UserScript>[
          UserScript(
            source: _hookScript,
            injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
            forMainFrameOnly: false,
          ),
        ]),
        shouldInterceptRequest: (controller, request) async {
          final reqUrl = request.url.toString();
          final reqHeaders = request.headers;
          tryComplete(
            reqUrl,
            extraHeaders: reqHeaders != null
                ? <String, String>{
                    if (reqHeaders['Referer'] != null) 'Referer': reqHeaders['Referer']!,
                    if (reqHeaders['User-Agent'] != null) 'User-Agent': reqHeaders['User-Agent']!,
                  }
                : null,
          );
          return null;
        },
        onLoadResource: (controller, resource) {
          final url = resource.url?.toString();
          if (url != null) tryComplete(url);
        },
        onConsoleMessage: (controller, consoleMessage) {
          final msg = consoleMessage.message;
          if (msg.startsWith(_consolePrefix)) {
            tryComplete(msg.substring(_consolePrefix.length));
          }
        },
      );

      timer = Timer(timeout, () {
        if (!completer.isCompleted) {
          completer.complete(null);
        }
      });

      await headless.run();
      return await completer.future;
    } catch (_) {
      if (!completer.isCompleted) {
        completer.complete(null);
      }
      return null;
    } finally {
      timer?.cancel();
      try {
        await headless?.dispose();
      } catch (_) {
        // 忽略清理异常
      }
    }
  }
}
