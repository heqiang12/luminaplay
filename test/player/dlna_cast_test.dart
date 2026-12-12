import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:luminaplay/core/models/media_models.dart';
import 'package:luminaplay/core/network/dio_factory.dart';
import 'package:luminaplay/features/player/cast/dlna_cast_service.dart';
import 'package:luminaplay/features/player/cast/local_cast_proxy_server.dart';
import 'package:luminaplay/features/player/presentation/widgets/dlna_cast_widgets.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  group('DLNA 协议解析、模拟智能电视 SOAP 全链路遥控与本地代理中转测试', () {
    late HttpServer mockTvServer;
    late String mockTvBase;
    final recordedActions = <String>[];
    String? lastCastUri;
    String? lastSeekTarget;
    int? lastVolume;

    setUpAll(() async {
      mockTvServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      mockTvBase = 'http://127.0.0.1:${mockTvServer.port}';

      mockTvServer.listen((HttpRequest req) async {
        final path = req.uri.path;

        // 1. 模拟智能电视 UPnP 设备描述 XML
        if (path == '/description.xml') {
          req.response.headers.contentType = ContentType('text', 'xml', charset: 'utf-8');
          req.response.write('''
<?xml version="1.0" encoding="utf-8"?>
<root xmlns="urn:schemas-upnp-org:device-1-0">
  <device>
    <friendlyName>客厅小米电视 4K</friendlyName>
    <manufacturer>Xiaomi</manufacturer>
    <modelName>MiTV-Master82</modelName>
    <UDN>uuid:mitv-82-demo-001</UDN>
    <serviceList>
      <service>
        <serviceType>urn:schemas-upnp-org:service:AVTransport:1</serviceType>
        <serviceId>urn:upnp-org:serviceId:AVTransport</serviceId>
        <controlURL>/upnp/control/AVTransport1</controlURL>
      </service>
      <service>
        <serviceType>urn:schemas-upnp-org:service:RenderingControl:1</serviceType>
        <serviceId>urn:upnp-org:serviceId:RenderingControl</serviceId>
        <controlURL>/upnp/control/RenderingControl1</controlURL>
      </service>
    </serviceList>
  </device>
</root>
''');
          await req.response.close();
          return;
        }

        // 2. 模拟电视 AVTransport SOAP 遥控端
        if (path == '/upnp/control/AVTransport1') {
          final soapAction = req.headers.value('soapaction') ?? '';
          final body = await utf8.decoder.bind(req).join();
          final actionName = soapAction.split('#').last.replaceAll('"', '').trim();
          recordedActions.add(actionName);

          if (actionName == 'SetAVTransportURI') {
            final m = RegExp(r'<CurrentURI>(.*?)</CurrentURI>').firstMatch(body);
            lastCastUri = m?.group(1);
          } else if (actionName == 'Seek') {
            final m = RegExp(r'<Target>(.*?)</Target>').firstMatch(body);
            lastSeekTarget = m?.group(1);
          }

          req.response.headers.contentType = ContentType('text', 'xml', charset: 'utf-8');
          if (actionName == 'GetPositionInfo') {
            req.response.write('''
<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/">
  <s:Body>
    <u:GetPositionInfoResponse xmlns:u="urn:schemas-upnp-org:service:AVTransport:1">
      <TrackDuration>01:45:30</TrackDuration>
      <RelTime>00:12:34</RelTime>
    </u:GetPositionInfoResponse>
  </s:Body>
</s:Envelope>
''');
          } else if (actionName == 'GetTransportInfo') {
            req.response.write('''
<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/">
  <s:Body>
    <u:GetTransportInfoResponse xmlns:u="urn:schemas-upnp-org:service:AVTransport:1">
      <CurrentTransportState>PLAYING</CurrentTransportState>
      <CurrentTransportStatus>OK</CurrentTransportStatus>
    </u:GetTransportInfoResponse>
  </s:Body>
</s:Envelope>
''');
          } else {
            req.response.write('<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/"><s:Body/></s:Envelope>');
          }
          await req.response.close();
          return;
        }

        // 3. 模拟电视 RenderingControl 音量控制端
        if (path == '/upnp/control/RenderingControl1') {
          final body = await utf8.decoder.bind(req).join();
          recordedActions.add('SetVolume');
          final m = RegExp(r'<DesiredVolume>(\d+)</DesiredVolume>').firstMatch(body);
          lastVolume = int.tryParse(m?.group(1) ?? '');
          req.response.headers.contentType = ContentType('text', 'xml', charset: 'utf-8');
          req.response.write('<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/"><s:Body/></s:Envelope>');
          await req.response.close();
          return;
        }

        // 4. 模拟带夸克 Cookie + UA + Referer 鉴权的受保护 4K MP4 与防盗链 HLS 流
        if (path == '/protected/quark_4k.mp4') {
          final cookie = req.headers.value('cookie') ?? '';
          final ua = req.headers.value('user-agent') ?? '';
          final ref = req.headers.value('referer') ?? '';
          if (!cookie.contains('__pus=vip_ok') ||
              !ua.contains('quark-cloud-drive') ||
              !ref.contains('pan.quark.cn')) {
            req.response.statusCode = HttpStatus.forbidden;
            await req.response.close();
            return;
          }

          final payload = utf8.encode('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ');
          req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
          req.response.headers.set(HttpHeaders.contentTypeHeader, 'video/mp4');

          if (req.method == 'HEAD') {
            req.response.headers.set(HttpHeaders.contentLengthHeader, payload.length);
            await req.response.close();
            return;
          }

          final range = req.headers.value(HttpHeaders.rangeHeader);
          if (range != null && range.startsWith('bytes=')) {
            final parts = range.substring(6).split('-');
            final start = int.parse(parts[0]);
            final end = parts[1].isEmpty ? payload.length - 1 : int.parse(parts[1]);
            final slice = payload.sublist(start, end + 1);
            req.response.statusCode = HttpStatus.partialContent;
            req.response.headers
                .set(HttpHeaders.contentRangeHeader, 'bytes $start-$end/${payload.length}');
            req.response.headers.set(HttpHeaders.contentLengthHeader, slice.length);
            req.response.add(slice);
            await req.response.close();
            return;
          }

          req.response.headers.set(HttpHeaders.contentLengthHeader, payload.length);
          req.response.add(payload);
          await req.response.close();
          return;
        }

        if (path == '/protected/hls/master.m3u8') {
          if ((req.headers.value('referer') ?? '') != 'https://vip.cinema.test/') {
            req.response.statusCode = HttpStatus.forbidden;
            await req.response.close();
            return;
          }
          req.response.headers
              .set(HttpHeaders.contentTypeHeader, 'application/vnd.apple.mpegurl');
          req.response.write('''
#EXTM3U
#EXT-X-VERSION:3
#EXT-X-KEY:METHOD=AES-128,URI="enc.key"
#EXTINF:6.0,
seg01.ts
#EXT-X-ENDLIST
''');
          await req.response.close();
          return;
        }

        if (path == '/protected/hls/enc.key' || path == '/protected/hls/seg01.ts') {
          if ((req.headers.value('referer') ?? '') != 'https://vip.cinema.test/') {
            req.response.statusCode = HttpStatus.forbidden;
            await req.response.close();
            return;
          }
          req.response.write(path.endsWith('.key') ? 'KEY_16_BYTES_OK!' : 'TS_VIDEO_FRAME_OK');
          await req.response.close();
          return;
        }

        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
      });
    });

    tearDownAll(() async {
      await mockTvServer.close(force: true);
    });

    setUp(() {
      recordedActions.clear();
      lastCastUri = null;
      lastSeekTarget = null;
      lastVolume = null;
    });

    test('SSDP LOCATION 提取、时间格式化解析与 DIDL-Lite 元数据构造正确', () {
      const ssdpPacket = 'HTTP/1.1 200 OK\r\n'
          'CACHE-CONTROL: max-age=1800\r\n'
          'location: http://192.168.1.50:49152/description.xml\r\n'
          'ST: urn:schemas-upnp-org:device:MediaRenderer:1\r\n\r\n';
      expect(
        DlnaCastService.extractSsdpLocation(ssdpPacket),
        'http://192.168.1.50:49152/description.xml',
      );
      expect(DlnaCastService.formatDlnaTime(const Duration(hours: 1, minutes: 5, seconds: 9)), '01:05:09');
      expect(DlnaCastService.parseDlnaTime('00:12:34.500'), const Duration(minutes: 12, seconds: 34));
      expect(DlnaCastService.parseDlnaTime('NOT_IMPLEMENTED'), Duration.zero);

      final didl = DlnaCastService.buildDidlLiteMetadata(
        mediaUrl: 'http://192.168.1.8:8080/stream/abc/index.m3u8?a=1&b=2',
        title: '沙丘2 <4K & HDR>',
      );
      expect(didl, contains('application/vnd.apple.mpegurl'));
      expect(didl, contains('沙丘2 &lt;4K &amp; HDR&gt;'));
      expect(didl, contains('a=1&amp;b=2'));
    });

    test('模拟电视全链路：拉取设备 XML -> 投屏起播 -> 查询进度与状态 -> Seek -> 暂停 -> 调音量 -> 停止', () async {
      final prevOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = prevOverrides);

      final service = DlnaCastService(dio: DioFactory.create());

      final device = await service.inspectDeviceByLocation('$mockTvBase/description.xml');
      expect(device, isNotNull);
      expect(device!.friendlyName, '客厅小米电视 4K');
      expect(device.udn, 'uuid:mitv-82-demo-001');
      expect(device.avTransportControlUrl, '$mockTvBase/upnp/control/AVTransport1');
      expect(device.renderingControlUrl, '$mockTvBase/upnp/control/RenderingControl1');

      await service.castMedia(
        device,
        mediaUrl: 'http://192.168.1.8:12345/stream/abc/video.mp4',
        title: '三体 · 第1集',
      );
      expect(recordedActions, containsAllInOrder(<String>['Stop', 'SetAVTransportURI', 'Play']));
      expect(lastCastUri, 'http://192.168.1.8:12345/stream/abc/video.mp4');

      final pos = await service.getPositionInfo(device);
      expect(pos!.position, const Duration(minutes: 12, seconds: 34));
      expect(pos.duration, const Duration(hours: 1, minutes: 45, seconds: 30));

      final tr = await service.getTransportInfo(device);
      expect(tr!.isPlaying, isTrue);

      await service.seek(device, const Duration(minutes: 25, seconds: 5));
      expect(lastSeekTarget, '00:25:05');

      await service.pause(device);
      await service.setVolume(device, 72);
      expect(lastVolume, 72);

      await service.stop(device);
      expect(recordedActions.last, 'Stop');
    });

    test('LocalCastProxyServer 透明转发夸克 VIP 原画 HEAD/Range 请求，并完整重写防盗链 m3u8 切片与密钥', () async {
      final prevOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = prevOverrides);

      final proxy = LocalCastProxyServer(overrideHostIp: '127.0.0.1');
      addTearDown(proxy.stop);

      // 1. 夸克受保护 4K 原画 MP4 流（带 Cookie / UA / Referer）
      final quarkStream = PlayStream(
        url: '$mockTvBase/protected/quark_4k.mp4',
        headers: const <String, String>{
          'Cookie': '__pus=vip_ok',
          'User-Agent': 'quark-cloud-drive/3.14.2',
          'Referer': 'https://pan.quark.cn/',
        },
        title: '沙丘2 4K',
      );
      expect(LocalCastProxyServer.shouldRecommendProxy(quarkStream), isTrue);

      final proxyMp4Url = await proxy.registerStream(quarkStream);
      expect(proxyMp4Url, endsWith('/video.mp4'));

      final client = HttpClient();
      addTearDown(() => client.close(force: true));

      // HEAD 探测总长度与 Range 能力
      final headReq = await client.openUrl('HEAD', Uri.parse(proxyMp4Url));
      final headRes = await headReq.close();
      await headRes.drain<void>();
      expect(headRes.statusCode, HttpStatus.ok);
      expect(headRes.headers.value(HttpHeaders.contentLengthHeader), '36');
      expect(headRes.headers.value(HttpHeaders.acceptRangesHeader), 'bytes');

      // GET Range 字节断点续播（模拟电视拖动进度条）
      final rangeReq = await client.getUrl(Uri.parse(proxyMp4Url));
      rangeReq.headers.set(HttpHeaders.rangeHeader, 'bytes=10-19');
      final rangeRes = await rangeReq.close();
      final sliceText = await utf8.decoder.bind(rangeRes).join();
      expect(rangeRes.statusCode, HttpStatus.partialContent);
      expect(rangeRes.headers.value(HttpHeaders.contentRangeHeader), 'bytes 10-19/36');
      expect(sliceText, 'ABCDEFGHIJ');

      // 2. 防盗链 HLS (.m3u8) 自动重写密钥 URI 与相对分片 URI
      final hlsStream = PlayStream(
        url: '$mockTvBase/protected/hls/master.m3u8',
        headers: const <String, String>{'Referer': 'https://vip.cinema.test/'},
        title: '防盗链测试',
      );
      final proxyHlsUrl = await proxy.registerStream(hlsStream);
      expect(proxyHlsUrl, endsWith('/index.m3u8'));

      final m3u8Req = await client.getUrl(Uri.parse(proxyHlsUrl));
      final m3u8Res = await m3u8Req.close();
      final rewrittenM3u8 = await utf8.decoder.bind(m3u8Res).join();
      expect(m3u8Res.statusCode, HttpStatus.ok);
      expect(rewrittenM3u8, contains('http://127.0.0.1:${proxy.port}/seg/'));

      // 提取重写后的 KEY 与 TS 代理 URL，验证电视无任何防盗链 Header 也能拉通
      final keyMatch = RegExp(r'URI="([^"]+)"').firstMatch(rewrittenM3u8);
      expect(keyMatch, isNotNull);
      final keyReq = await client.getUrl(Uri.parse(keyMatch!.group(1)!));
      final keyRes = await keyReq.close();
      expect(await utf8.decoder.bind(keyRes).join(), 'KEY_16_BYTES_OK!');

      final tsLine = rewrittenM3u8
          .split('\n')
          .map((e) => e.trim())
          .firstWhere((e) => e.startsWith('http://'));
      final tsReq = await client.getUrl(Uri.parse(tsLine));
      final tsRes = await tsReq.close();
      expect(await utf8.decoder.bind(tsRes).join(), 'TS_VIDEO_FRAME_OK');
    });

    testWidgets('360x800 窄屏渲染电视投屏遥控面板零 RenderFlex 溢出', (WidgetTester tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const demoDevice = DlnaDevice(
        udn: 'uuid:demo',
        friendlyName: '客厅小米大师 82 英寸 OLED 智能电视',
        locationUrl: 'http://192.168.1.50:49152/description.xml',
        avTransportControlUrl: 'http://192.168.1.50:49152/AVTransport1',
        renderingControlUrl: 'http://192.168.1.50:49152/RenderingControl1',
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: Scaffold(
            body: DlnaCastControlOverlay(
              device: demoDevice,
              mediaTitle: '沙丘2 4K HDR 杜比视界原盘',
              episodeTitle: '第1集',
              providerLabel: '易搜夸克 4K网盘 · 夸克原画',
              usingProxy: true,
              isPlaying: true,
              statusText: '电视正在播放',
              position: const Duration(minutes: 18, seconds: 42),
              duration: const Duration(hours: 2, minutes: 46),
              hasNextEpisode: true,
              onBack: () {},
              onPlayPause: () {},
              onSeek: (_) {},
              onSeekDeltaSeconds: (_) {},
              onNextEpisode: () {},
              onSwitchDevice: () {},
              onShowEpisodes: () {},
              onShowSources: () {},
              onExitCast: () {},
              onVolumeDelta: (_) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('客厅小米大师'), findsOneWidget);
      expect(find.text('本机代理中转（支持夸克/防盗链）'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
