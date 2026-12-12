import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:xml/xml.dart';

/// 局域网发现的 DLNA / UPnP 媒体渲染设备（智能电视、投影仪、电视盒子、乐播接收端等）
class DlnaDevice {
  const DlnaDevice({
    required this.udn,
    required this.friendlyName,
    required this.locationUrl,
    required this.avTransportControlUrl,
    this.renderingControlUrl = '',
    this.manufacturer = '',
    this.modelName = '',
  });

  final String udn;
  final String friendlyName;
  final String locationUrl;
  final String avTransportControlUrl;
  final String renderingControlUrl;
  final String manufacturer;
  final String modelName;

  String get hostIp {
    final uri = Uri.tryParse(locationUrl);
    return uri?.host ?? '';
  }

  String get subtitle {
    final parts = <String>[];
    if (modelName.isNotEmpty && modelName != friendlyName) {
      parts.add(modelName);
    } else if (manufacturer.isNotEmpty) {
      parts.add(manufacturer);
    }
    if (hostIp.isNotEmpty) parts.add(hostIp);
    return parts.join(' · ');
  }
}

/// 电视端当前播放进度信息
class DlnaPositionInfo {
  const DlnaPositionInfo({
    required this.position,
    required this.duration,
  });

  final Duration position;
  final Duration duration;
}

/// 电视端当前传输状态（PLAYING / PAUSED_PLAYBACK / TRANSITIONING / STOPPED / NO_MEDIA_PRESENT）
class DlnaTransportState {
  const DlnaTransportState({
    required this.state,
    this.status = 'OK',
  });

  final String state;
  final String status;

  bool get isPlaying => state.toUpperCase() == 'PLAYING';
  bool get isPaused => state.toUpperCase() == 'PAUSED_PLAYBACK';
  bool get isTransitioning => state.toUpperCase() == 'TRANSITIONING';
  bool get isStopped =>
      state.toUpperCase() == 'STOPPED' || state.toUpperCase() == 'NO_MEDIA_PRESENT';
}

/// 跨平台纯 Dart DLNA / UPnP 投屏引擎（Windows + Android 双端通用，无需第三方原生 SDK）：
/// - SSDP UDP 多播发现局域网内全部支持 `AVTransport:1` 的电视与盒子（Android 自动加 Wi-Fi MulticastLock）
/// - 标准 UPnP SOAP 遥控：`SetAVTransportURI`（含完整 DIDL-Lite 元数据）、`Play`、`Pause`、`Stop`、`Seek`、`GetPositionInfo`、`GetTransportInfo`、`SetVolume`
class DlnaCastService {
  DlnaCastService({required this.dio});

  static const MethodChannel _castChannel = MethodChannel('com.luminaplay.app/cast');
  static const String _ssdpMulticastIp = '239.255.255.250';
  static const int _ssdpPort = 1900;
  static const String _avTransportServiceType = 'urn:schemas-upnp-org:service:AVTransport:1';
  static const String _renderingControlServiceType =
      'urn:schemas-upnp-org:service:RenderingControl:1';

  final Dio dio;

  /// 扫描同一局域网下的 DLNA 电视设备
  Future<List<DlnaDevice>> discoverDevices({
    Duration timeout = const Duration(seconds: 4),
    void Function(DlnaDevice device)? onDeviceFound,
  }) async {
    await _acquireAndroidMulticastLock();
    RawDatagramSocket? socket;
    final discoveredLocations = <String>{};
    final devicesByKey = <String, DlnaDevice>{};
    final pendingFetches = <Future<void>>[];

    try {
      socket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        0,
        reuseAddress: true,
      );
      socket.broadcastEnabled = true;

      final sub = socket.listen((RawSocketEvent event) {
        if (event != RawSocketEvent.read) return;
        final dg = socket?.receive();
        if (dg == null) return;
        final text = utf8.decode(dg.data, allowMalformed: true);
        final location = extractSsdpLocation(text);
        if (location == null || !discoveredLocations.add(location)) return;

        pendingFetches.add(
          inspectDeviceByLocation(location).then((device) {
            if (device == null) return;
            final dedupKey = device.udn.isNotEmpty ? device.udn : device.avTransportControlUrl;
            if (!devicesByKey.containsKey(dedupKey)) {
              devicesByKey[dedupKey] = device;
              onDeviceFound?.call(device);
            }
          }).catchError((_) {}),
        );
      });

      final target = InternetAddress(_ssdpMulticastIp);
      final searchTargets = <String>[
        'urn:schemas-upnp-org:device:MediaRenderer:1',
        _avTransportServiceType,
      ];

      void sendProbeRound() {
        for (final st in searchTargets) {
          final packet = 'M-SEARCH * HTTP/1.1\r\n'
              'HOST: $_ssdpMulticastIp:$_ssdpPort\r\n'
              'MAN: "ssdp:discover"\r\n'
              'MX: 2\r\n'
              'ST: $st\r\n'
              'USER-AGENT: LuminaPlay/1.2 UPnP/1.1\r\n'
              '\r\n';
          try {
            socket?.send(utf8.encode(packet), target, _ssdpPort);
          } catch (_) {}
        }
      }

      // 连续发送两轮探测包（间隔 500ms），降低 Wi-Fi 丢包导致的漏检率
      sendProbeRound();
      await Future<void>.delayed(const Duration(milliseconds: 500));
      sendProbeRound();

      final remainingMs = (timeout.inMilliseconds - 500).clamp(300, 10000);
      await Future<void>.delayed(Duration(milliseconds: remainingMs));
      await sub.cancel();

      if (pendingFetches.isNotEmpty) {
        await Future.wait(pendingFetches).timeout(
          const Duration(seconds: 3),
          onTimeout: () => const <void>[],
        );
      }

      final list = devicesByKey.values.toList()
        ..sort((a, b) => a.friendlyName.compareTo(b.friendlyName));
      return list;
    } finally {
      socket?.close();
      await _releaseAndroidMulticastLock();
    }
  }

  /// 根据设备描述 XML URL 拉取并解析 `DlnaDevice`（可用于发现回调或手动输入设备地址）
  Future<DlnaDevice?> inspectDeviceByLocation(String locationUrl) async {
    final trimmed = locationUrl.trim();
    if (trimmed.isEmpty) return null;
    final res = await dio.get<String>(
      trimmed,
      options: Options(
        responseType: ResponseType.plain,
        sendTimeout: const Duration(seconds: 4),
        receiveTimeout: const Duration(seconds: 4),
      ),
    );
    if (res.statusCode != 200 || res.data == null || res.data!.trim().isEmpty) {
      return null;
    }
    return parseDeviceDescriptionXml(res.data!, locationUrl: trimmed);
  }

  /// 投送播放地址到电视并立即起播（可选自动定位到当前观看进度）
  Future<void> castMedia(
    DlnaDevice device, {
    required String mediaUrl,
    required String title,
    Duration? startPosition,
  }) async {
    try {
      await stop(device);
    } catch (_) {
      // 部分电视空闲时调用 Stop 返回 701，静默忽略
    }
    await setAVTransportURI(device, mediaUrl: mediaUrl, title: title);
    await play(device);

    if (startPosition != null && startPosition.inSeconds >= 3) {
      // 等待电视缓冲起播后再执行 Seek，提高国产电视兼容率
      await Future<void>.delayed(const Duration(milliseconds: 900));
      try {
        await seek(device, startPosition);
      } catch (_) {}
    }
  }

  /// 设置当前投屏媒体 URL（附带标准 DIDL-Lite 元数据，确保海信/小米/TCL 等电视正常显示标题与起播）
  Future<void> setAVTransportURI(
    DlnaDevice device, {
    required String mediaUrl,
    required String title,
  }) async {
    final didl = buildDidlLiteMetadata(mediaUrl: mediaUrl, title: title);
    final body = '<u:SetAVTransportURI xmlns:u="$_avTransportServiceType">'
        '<InstanceID>0</InstanceID>'
        '<CurrentURI>${_escapeXml(mediaUrl)}</CurrentURI>'
        '<CurrentURIMetaData>${_escapeXml(didl)}</CurrentURIMetaData>'
        '</u:SetAVTransportURI>';
    await _sendSoapAction(
      controlUrl: device.avTransportControlUrl,
      serviceType: _avTransportServiceType,
      action: 'SetAVTransportURI',
      bodyXml: body,
    );
  }

  /// 播放 / 恢复播放
  Future<void> play(DlnaDevice device) async {
    const body = '<u:Play xmlns:u="$_avTransportServiceType">'
        '<InstanceID>0</InstanceID>'
        '<Speed>1</Speed>'
        '</u:Play>';
    await _sendSoapAction(
      controlUrl: device.avTransportControlUrl,
      serviceType: _avTransportServiceType,
      action: 'Play',
      bodyXml: body,
    );
  }

  /// 暂停电视播放
  Future<void> pause(DlnaDevice device) async {
    const body = '<u:Pause xmlns:u="$_avTransportServiceType">'
        '<InstanceID>0</InstanceID>'
        '</u:Pause>';
    await _sendSoapAction(
      controlUrl: device.avTransportControlUrl,
      serviceType: _avTransportServiceType,
      action: 'Pause',
      bodyXml: body,
    );
  }

  /// 停止电视播放
  Future<void> stop(DlnaDevice device) async {
    const body = '<u:Stop xmlns:u="$_avTransportServiceType">'
        '<InstanceID>0</InstanceID>'
        '</u:Stop>';
    await _sendSoapAction(
      controlUrl: device.avTransportControlUrl,
      serviceType: _avTransportServiceType,
      action: 'Stop',
      bodyXml: body,
    );
  }

  /// 跳转电视播放进度
  Future<void> seek(DlnaDevice device, Duration target) async {
    final safe = target.isNegative ? Duration.zero : target;
    final body = '<u:Seek xmlns:u="$_avTransportServiceType">'
        '<InstanceID>0</InstanceID>'
        '<Unit>REL_TIME</Unit>'
        '<Target>${formatDlnaTime(safe)}</Target>'
        '</u:Seek>';
    await _sendSoapAction(
      controlUrl: device.avTransportControlUrl,
      serviceType: _avTransportServiceType,
      action: 'Seek',
      bodyXml: body,
    );
  }

  /// 查询电视当前播放进度与总时长
  Future<DlnaPositionInfo?> getPositionInfo(DlnaDevice device) async {
    const body = '<u:GetPositionInfo xmlns:u="$_avTransportServiceType">'
        '<InstanceID>0</InstanceID>'
        '</u:GetPositionInfo>';
    final xmlText = await _sendSoapAction(
      controlUrl: device.avTransportControlUrl,
      serviceType: _avTransportServiceType,
      action: 'GetPositionInfo',
      bodyXml: body,
    );
    return parsePositionInfoXml(xmlText);
  }

  /// 查询电视当前播放/暂停/停止状态
  Future<DlnaTransportState?> getTransportInfo(DlnaDevice device) async {
    const body = '<u:GetTransportInfo xmlns:u="$_avTransportServiceType">'
        '<InstanceID>0</InstanceID>'
        '</u:GetTransportInfo>';
    final xmlText = await _sendSoapAction(
      controlUrl: device.avTransportControlUrl,
      serviceType: _avTransportServiceType,
      action: 'GetTransportInfo',
      bodyXml: body,
    );
    return parseTransportInfoXml(xmlText);
  }

  /// 调节电视音量（0~100，仅当设备暴露 RenderingControl 服务时生效）
  Future<void> setVolume(DlnaDevice device, int volume) async {
    if (device.renderingControlUrl.isEmpty) return;
    final clamped = volume.clamp(0, 100);
    final body = '<u:SetVolume xmlns:u="$_renderingControlServiceType">'
        '<InstanceID>0</InstanceID>'
        '<Channel>Master</Channel>'
        '<DesiredVolume>$clamped</DesiredVolume>'
        '</u:SetVolume>';
    await _sendSoapAction(
      controlUrl: device.renderingControlUrl,
      serviceType: _renderingControlServiceType,
      action: 'SetVolume',
      bodyXml: body,
    );
  }

  Future<String> _sendSoapAction({
    required String controlUrl,
    required String serviceType,
    required String action,
    required String bodyXml,
  }) async {
    final envelope = '<?xml version="1.0" encoding="utf-8"?>'
        '<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" '
        's:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">'
        '<s:Body>$bodyXml</s:Body>'
        '</s:Envelope>';

    final res = await dio.post<String>(
      controlUrl,
      data: envelope,
      options: Options(
        responseType: ResponseType.plain,
        sendTimeout: const Duration(seconds: 6),
        receiveTimeout: const Duration(seconds: 6),
        headers: <String, String>{
          'Content-Type': 'text/xml; charset="utf-8"',
          'SOAPACTION': '"$serviceType#$action"',
          'Connection': 'close',
        },
        validateStatus: (code) => code != null && code < 500,
      ),
    );
    if (res.statusCode == null || res.statusCode! >= 400) {
      throw Exception('电视拒绝执行 $action (HTTP ${res.statusCode})');
    }
    return res.data ?? '';
  }

  // ===================== 协议解析与静态工具方法 =====================

  /// 从 SSDP 响应报文中提取 `LOCATION:` 设备描述地址
  static String? extractSsdpLocation(String rawPacket) {
    for (final line in rawPacket.split(RegExp(r'\r?\n'))) {
      final idx = line.indexOf(':');
      if (idx <= 0) continue;
      if (line.substring(0, idx).trim().toLowerCase() == 'location') {
        final url = line.substring(idx + 1).trim();
        if (url.startsWith('http://') || url.startsWith('https://')) {
          return url;
        }
      }
    }
    return null;
  }

  /// 解析 UPnP 设备描述 XML，提取支持 `AVTransport:1` 的电视控制节点
  static DlnaDevice? parseDeviceDescriptionXml(
    String xmlText, {
    required String locationUrl,
  }) {
    try {
      final doc = XmlDocument.parse(xmlText);
      final urlBase = _findFirstText(doc, 'URLBase');
      final baseUri = Uri.parse(urlBase.isNotEmpty ? urlBase : locationUrl);

      String avControl = '';
      String rcControl = '';

      for (final svc in doc.descendants.whereType<XmlElement>()) {
        if (svc.name.local.toLowerCase() != 'service') continue;
        final sType = _findDirectChildText(svc, 'serviceType');
        final cUrl = _findDirectChildText(svc, 'controlURL');
        if (cUrl.isEmpty) continue;
        if (sType.contains('AVTransport')) {
          avControl = baseUri.resolve(cUrl).toString();
        } else if (sType.contains('RenderingControl')) {
          rcControl = baseUri.resolve(cUrl).toString();
        }
      }

      if (avControl.isEmpty) return null;

      final friendlyName = _findFirstText(doc, 'friendlyName');
      final udn = _findFirstText(doc, 'UDN');
      final manufacturer = _findFirstText(doc, 'manufacturer');
      final modelName = _findFirstText(doc, 'modelName');

      return DlnaDevice(
        udn: udn,
        friendlyName: friendlyName.isNotEmpty ? friendlyName : (baseUri.host),
        locationUrl: locationUrl,
        avTransportControlUrl: avControl,
        renderingControlUrl: rcControl,
        manufacturer: manufacturer,
        modelName: modelName,
      );
    } catch (_) {
      return null;
    }
  }

  static DlnaPositionInfo? parsePositionInfoXml(String xmlText) {
    if (xmlText.trim().isEmpty) return null;
    try {
      final doc = XmlDocument.parse(xmlText);
      final rel = _findFirstText(doc, 'RelTime');
      final dur = _findFirstText(doc, 'TrackDuration');
      return DlnaPositionInfo(
        position: parseDlnaTime(rel),
        duration: parseDlnaTime(dur),
      );
    } catch (_) {
      return null;
    }
  }

  static DlnaTransportState? parseTransportInfoXml(String xmlText) {
    if (xmlText.trim().isEmpty) return null;
    try {
      final doc = XmlDocument.parse(xmlText);
      final state = _findFirstText(doc, 'CurrentTransportState');
      final status = _findFirstText(doc, 'CurrentTransportStatus');
      if (state.isEmpty) return null;
      return DlnaTransportState(
        state: state,
        status: status.isEmpty ? 'OK' : status,
      );
    } catch (_) {
      return null;
    }
  }

  /// 构建标准 DIDL-Lite 视频元数据（根据地址自动匹配 HLS / MP4 MIME 类型）
  static String buildDidlLiteMetadata({
    required String mediaUrl,
    required String title,
  }) {
    final lower = mediaUrl.toLowerCase();
    final mime = lower.contains('.m3u8')
        ? 'application/vnd.apple.mpegurl'
        : lower.contains('.mkv')
            ? 'video/x-matroska'
            : lower.contains('.ts')
                ? 'video/mp2t'
                : 'video/mp4';

    return '<DIDL-Lite xmlns="urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/" '
        'xmlns:dc="http://purl.org/dc/elements/1.1/" '
        'xmlns:upnp="urn:schemas-upnp-org:metadata-1-0/upnp/">'
        '<item id="0" parentID="-1" restricted="1">'
        '<dc:title>${_escapeXml(title.isEmpty ? 'LuminaPlay' : title)}</dc:title>'
        '<upnp:class>object.item.videoItem</upnp:class>'
        '<res protocolInfo="http-get:*:$mime:*">${_escapeXml(mediaUrl)}</res>'
        '</item>'
        '</DIDL-Lite>';
  }

  /// 格式化为 DLNA 标准 `HH:MM:SS`
  static String formatDlnaTime(Duration d) {
    final totalSecs = d.inSeconds < 0 ? 0 : d.inSeconds;
    final h = (totalSecs ~/ 3600).toString().padLeft(2, '0');
    final m = ((totalSecs % 3600) ~/ 60).toString().padLeft(2, '0');
    final s = (totalSecs % 60).toString().padLeft(2, '0');
    return '$h:$m:$s';
  }

  /// 解析 DLNA `HH:MM:SS`（容错小数秒与 `NOT_IMPLEMENTED`）
  static Duration parseDlnaTime(String raw) {
    final cleaned = raw.trim();
    if (cleaned.isEmpty || cleaned.toUpperCase().contains('NOT_IMPLEMENTED')) {
      return Duration.zero;
    }
    final parts = cleaned.split(':');
    if (parts.length != 3) return Duration.zero;
    final h = int.tryParse(parts[0].trim()) ?? 0;
    final m = int.tryParse(parts[1].trim()) ?? 0;
    final secPart = parts[2].trim().split('.').first;
    final s = int.tryParse(secPart) ?? 0;
    return Duration(hours: h, minutes: m, seconds: s);
  }

  static String _findFirstText(XmlDocument doc, String localName) {
    final target = localName.toLowerCase();
    for (final el in doc.descendants.whereType<XmlElement>()) {
      if (el.name.local.toLowerCase() == target) {
        final t = el.innerText.trim();
        if (t.isNotEmpty) return t;
      }
    }
    return '';
  }

  static String _findDirectChildText(XmlElement parent, String localName) {
    final target = localName.toLowerCase();
    for (final child in parent.children.whereType<XmlElement>()) {
      if (child.name.local.toLowerCase() == target) {
        return child.innerText.trim();
      }
    }
    return '';
  }

  static String _escapeXml(String input) {
    return input
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll('"', '&quot;')
        .replaceAll("'", '&apos;');
  }

  Future<void> _acquireAndroidMulticastLock() async {
    if (kIsWeb || !Platform.isAndroid) return;
    try {
      await _castChannel.invokeMethod<bool>('acquireMulticastLock');
    } catch (_) {}
  }

  Future<void> _releaseAndroidMulticastLock() async {
    if (kIsWeb || !Platform.isAndroid) return;
    try {
      await _castChannel.invokeMethod<bool>('releaseMulticastLock');
    } catch (_) {}
  }
}
