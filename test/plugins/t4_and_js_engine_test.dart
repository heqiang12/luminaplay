import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:luminaplay/core/models/media_models.dart';
import 'package:luminaplay/core/network/dio_factory.dart';
import 'package:luminaplay/features/plugins/data/github_repo_importer.dart';
import 'package:luminaplay/features/plugins/data/tvbox_config_importer.dart';
import 'package:luminaplay/features/plugins/domain/plugin_models.dart';
import 'package:luminaplay/features/plugins/engines/aes_cipher.dart';
import 'package:luminaplay/features/plugins/engines/drpy_selector.dart';
import 'package:luminaplay/features/plugins/engines/js_rule_engine.dart';
import 'package:luminaplay/features/plugins/engines/tvbox_t4_engine.dart';
import 'package:luminaplay/features/plugins/engines/webview_media_sniffer.dart';

class _MockSniffer implements MediaStreamSniffer {
  _MockSniffer(this.result);

  final PlayStream result;
  String? lastPageUrl;

  @override
  Future<PlayStream?> sniffMediaStream({
    required String pageUrl,
    Map<String, String> headers = const <String, String>{},
    String title = '',
    Duration timeout = const Duration(seconds: 16),
  }) async {
    lastPageUrl = pageUrl;
    return result;
  }
}

void main() {
  group('TVBox T4 远程 API 与跨平台 QuickJS (DRPY/标准 JS) 引擎全链路测试', () {
    late HttpServer server;
    late String baseUrl;

    setUpAll(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      baseUrl = 'http://127.0.0.1:${server.port}';

      server.listen((HttpRequest req) async {
        final path = req.uri.path;
        final q = req.uri.queryParameters;

        // 1. 模拟标准 TVBox type=4 远程 API 服务
        if (path == '/t4/api') {
          req.response.headers.contentType = ContentType.json;
          if (q['wd'] != null) {
            req.response.write(
              jsonEncode(<String, dynamic>{
                'list': <Map<String, dynamic>>[
                  <String, dynamic>{
                    'vod_id': 't4_movie_1',
                    'vod_name': '星际穿越 (${q['ext'] ?? ''})',
                    'vod_pic': '$baseUrl/poster.jpg',
                    'vod_remarks': '4K国语',
                    'vod_year': '2014',
                  },
                ],
              }),
            );
          } else if (q['ac'] == 'detail' && q['ids'] == 't4_movie_1') {
            req.response.write(
              jsonEncode(<String, dynamic>{
                'list': <Map<String, dynamic>>[
                  <String, dynamic>{
                    'vod_id': 't4_movie_1',
                    'vod_name': '星际穿越',
                    'vod_pic': '$baseUrl/poster.jpg',
                    'vod_remarks': '4K国语',
                    'vod_year': '2014',
                    'vod_play_from': r'蓝光直连$$$网页解析',
                    'vod_play_url': r'正片$enc_ep_1$$$备用$need_sniff_ep',
                  },
                ],
              }),
            );
          } else if (q['play'] == 'enc_ep_1' && q['flag'] == '蓝光直连') {
            req.response.write(
              jsonEncode(<String, dynamic>{
                'parse': 0,
                'url': '$baseUrl/hls/interstellar.m3u8',
                'header': jsonEncode(<String, String>{'X-T4-Token': 'ok123'}),
              }),
            );
          } else if (q['play'] == 'need_sniff_ep' && q['flag'] == '网页解析') {
            req.response.write(
              jsonEncode(<String, dynamic>{
                'parse': 1,
                'url': '$baseUrl/player/wrapper.html',
              }),
            );
          } else {
            req.response.write(jsonEncode(<String, dynamic>{'list': <dynamic>[]}));
          }
          await req.response.close();
          return;
        }

        // 2. 模拟电影站点 HTML（供 DRPY JS 规则检索、详情与 lazy 免嗅解析）
        if (path == '/drpy/search') {
          req.response.headers.contentType = ContentType.html;
          req.response.write('''
<!DOCTYPE html>
<html><body>
  <div class="movie-list">
    <div class="movie-card">
      <a class="title" href="/drpy/detail/101">流浪地球2<span>HD</span></a>
      <img class="cover" data-original="/img/wandering.jpg" />
      <em class="note">蓝光1080P</em>
    </div>
  </div>
</body></html>
''');
          await req.response.close();
          return;
        }

        if (path == '/drpy/detail/101') {
          req.response.headers.contentType = ContentType.html;
          req.response.write('''
<!DOCTYPE html>
<html><body>
  <ul class="tabs"><li>极速线路</li><li>备用线路</li></ul>
  <div class="playlist">
    <a href="/drpy/play/101-1">第1集</a>
    <a href="/drpy/play/101-2">第2集</a>
  </div>
  <div class="playlist">
    <a href="/drpy/play/101-b1">备用正片</a>
  </div>
</body></html>
''');
          await req.response.close();
          return;
        }

        if (path == '/drpy/play/101-1') {
          final encodedStream = base64Encode(utf8.encode('$baseUrl/stream/earth2_ep1.m3u8'));
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode(<String, dynamic>{'encoded': encodedStream}));
          await req.response.close();
          return;
        }

        // 3. 模拟远程 .js 规则文件下载
        if (path == '/remote/drpy_cinema.js') {
          req.response.headers.contentType =
              ContentType('application', 'javascript', charset: 'utf-8');
          req.response.write('''
var rule = {
  title: '远端影院DRPY',
  host: '$baseUrl',
  searchUrl: '/drpy/search?wd=**&page=fypage',
  play_parse: true,
  '搜索': '.movie-card;.title--span&&Text;img.cover&&data-original||src;em.note&&Text;a.title&&href',
  '二级': {
    tabs: '.tabs&&li',
    lists: '.playlist:eq(#id)&&a',
    tab_text: 'body&&Text',
    list_text: 'a&&Text',
    list_url: 'a&&href'
  },
  lazy: `js:
    let raw = request(input);
    let obj = JSON.parse(raw);
    input = { parse: 0, url: base64Decode(obj.encoded), header: { 'X-From-Drpy': '1' } };
  `
};
''');
          await req.response.close();
          return;
        }

        // 4. 模拟 GitHub Contents API 返回包含 .js 与 .json 的混合规则仓库
        if (path == '/api/repos/DemoOwner/HybridRules/contents/drpy') {
          req.response.headers.contentType = ContentType.json;
          req.response.write(
            jsonEncode(<Map<String, dynamic>>[
              <String, dynamic>{
                'type': 'file',
                'name': '远端影院.js',
                'download_url': '$baseUrl/remote/drpy_cinema.js',
              },
              <String, dynamic>{
                'type': 'file',
                'name': 'drpy2.min.js',
                'download_url': '$baseUrl/remote/ignored.min.js',
              },
            ]),
          );
          await req.response.close();
          return;
        }

        // 5. 模拟标准 JS 插件调用的后端 JSON
        if (path == '/std/search') {
          req.response.headers.contentType = ContentType.json;
          req.response.write(
            jsonEncode(<String, dynamic>{
              'items': <Map<String, dynamic>>[
                <String, dynamic>{
                  'id': 'std_99',
                  'name': '三体动画 (${q['q']})',
                  'pic': '$baseUrl/santi.jpg',
                  'note': '全15集',
                },
              ],
            }),
          );
          await req.response.close();
          return;
        }

        // 6. 模拟饭太硬风格：校验 okhttp UA + JPEG 二进制头 + `**` + Base64 JSON 隐写配置
        if (path == '/tvbox/stego') {
          final ua = req.headers.value('user-agent') ?? '';
          if (!ua.toLowerCase().contains('okhttp')) {
            req.response.statusCode = 403;
            await req.response.close();
            return;
          }
          final innerJson = '''
// 注释行
{
  "sites": [
    { "key": "jar_only", "name": "安卓JAR", "type": 3, "api": "csp_WoGGGuard" },
    { "key": "js_live", "name": "隐写JS源", "type": 3, "api": "$baseUrl/drpy2.min.js", "ext": "$baseUrl/remote/drpy_cinema.js" }
  ]
}
''';
          final fakeJpegPrefix = <int>[0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x80, 0xFE];
          final payload = <int>[
            ...fakeJpegPrefix,
            0x2A,
            0x2A,
            ...utf8.encode(base64Encode(utf8.encode(innerJson))),
          ];
          req.response.headers.contentType = ContentType('image', 'jpeg');
          req.response.add(payload);
          await req.response.close();
          return;
        }

        // 7. 模拟 TVBox 多仓目录（urls）自动追踪子仓
        if (path == '/tvbox/multi') {
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode(<String, dynamic>{
            'urls': <Map<String, String>>[
              <String, String>{'name': '主仓', 'url': '$baseUrl/tvbox/stego'},
            ],
          }));
          await req.response.close();
          return;
        }

        req.response.statusCode = 404;
        await req.response.close();
      });
    });

    tearDownAll(() async {
      await server.close(force: true);
    });

    test('DrpySelector 兼容 && 链式、|| 属性回退、:eq 与 -- 排除子元素语法', () {
      const html = '''
<div class="box">
  <div class="item">
    <a class="t" href="/v/1">电影A<span>4K</span></a>
    <img data-original="/p/1.jpg" src="/placeholder.png" />
  </div>
  <div class="item">
    <a class="t" href="/v/2">电影B</a>
    <img src="//cdn.test/2.jpg" />
  </div>
</div>
''';
      final items = DrpySelector.pdfa(html, '.box&&.item');
      expect(items.length, 2);
      expect(DrpySelector.pdfh(items[0], '.t--span&&Text'), '电影A');
      expect(
        DrpySelector.pd(items[0], 'img&&data-original||src', 'https://movie.test'),
        'https://movie.test/p/1.jpg',
      );
      expect(
        DrpySelector.pd(items[1], 'img&&data-original||src', 'https://movie.test'),
        'https://cdn.test/2.jpg',
      );
      expect(DrpySelector.pdfh(html, '.item:eq(-1)&&a&&Text'), '电影B');
    });

    test('TvBoxT4PluginEngine 完整打通 T4 搜索、详情多线路、直链解析与 parse=1 嗅探兜底', () async {
      final sniffer = _MockSniffer(
        const PlayStream(
          url: 'https://sniffed.t4.test/real.m3u8',
          headers: <String, String>{'Referer': 'https://t4.test/'},
        ),
      );
      final engine = TvBoxT4PluginEngine(
        manifest: PluginManifest(
          id: 't4_demo',
          name: '演示T4源',
          version: '1.0.0',
          apiLevel: 1,
          engine: PluginEngineType.tvboxT4,
          baseUrl: '$baseUrl/t4/api?channel=vip',
          config: const <String, dynamic>{'ext': 'token_abc'},
        ),
        dio: DioFactory.create(),
        sniffer: sniffer,
      );

      final matches = await engine.search('星际穿越');
      expect(matches.length, 1);
      expect(matches.first.title, '星际穿越 (token_abc)');

      final detail = await engine.getDetail(matches.first);
      expect(detail.routes.length, 2);
      expect(detail.routes[0].name, '蓝光直连');
      expect(detail.routes[1].name, '网页解析');

      // 路线 1：直链 + 自定义 Header
      final stream1 = await engine.resolvePlayStream(detail.routes[0].episodes.first);
      expect(stream1.url, '$baseUrl/hls/interstellar.m3u8');
      expect(stream1.headers['X-T4-Token'], 'ok123');

      // 路线 2：parse=1 自动回退无头嗅探器
      final stream2 = await engine.resolvePlayStream(detail.routes[1].episodes.first);
      expect(stream2.url, 'https://sniffed.t4.test/real.m3u8');
      expect(sniffer.lastPageUrl, '$baseUrl/player/wrapper.html');
    });

    test('TvBoxConfigImporter 同时导入 CMS (0/1)、T4 (type=4) 与 DRPY JS (type=3)，跳过安卓 JAR', () {
      const configText = '''
{
  // 带注释的 TVBox 混合配置
  "sites": [
    { "key": "cms1", "name": "标准CMS", "type": 1, "api": "https://cms.test/api.php/provide/vod" },
    { "key": "t4_1", "name": "远程T4源", "type": 4, "api": "https://t4.test/spider", "ext": "e1" },
    { "key": "drpy_1", "name": "影院JS", "type": 3, "api": "./libs/drpy2.min.js", "ext": "./js/cinema.js" },
    { "key": "jar_1", "name": "安卓JAR爬虫", "type": 3, "api": "csp_DemoJar" }
  ]
}
''';
      const importer = TvBoxConfigImporter();
      final res = importer.parseJsonText(
        configText,
        baseConfigUrl: 'https://repo.test/tv/config.json',
      );

      expect(res.cmsCount, 1);
      expect(res.t4Count, 1);
      expect(res.jsCount, 1);
      expect(res.skippedJarCount, 1);
      expect(res.plugins.length, 3);

      final t4 = res.plugins.firstWhere((e) => e.engine == PluginEngineType.tvboxT4);
      expect(t4.config['ext'], 'e1');

      final js = res.plugins.firstWhere((e) => e.engine == PluginEngineType.jsRule);
      expect(js.config['scriptUrl'], 'https://repo.test/tv/js/cinema.js');
    });

    test('GitHubRepoRuleImporter 支持扫描导入仓库内 DRPY .js 规则并忽略 .min.js 库文件', () async {
      final importer = GitHubRepoRuleImporter(
        rawHostBase: '$baseUrl/raw',
        apiHostBase: '$baseUrl/api',
      );
      final res = await importer.importFromUrl(
        dio: DioFactory.create(),
        repoUrl: 'https://github.com/DemoOwner/HybridRules/tree/main/drpy',
      );

      expect(res.manifests.length, 1);
      expect(res.manifests.first.engine, PluginEngineType.jsRule);
      expect(res.manifests.first.name, '远端影院DRPY');
      expect(res.manifests.first.baseUrl, baseUrl);
    });

    test('JsRulePluginEngine 在真实 QuickJS-NG 中运行远程 DRPY 规则与标准 JS 规则全流程', () async {
      final dio = DioFactory.create();

      // 1. 远程 scriptUrl 加载 DRPY 规则 -> 搜索 -> 二级多线路 -> lazy JS（同步风格 request + base64Decode）
      final drpyEngine = JsRulePluginEngine(
        manifest: PluginManifest(
          id: 'js_remote_drpy',
          name: '远端影院DRPY',
          version: '1.0.0',
          apiLevel: 1,
          engine: PluginEngineType.jsRule,
          baseUrl: '',
          config: <String, dynamic>{
            'jsMode': 'drpy',
            'scriptUrl': '$baseUrl/remote/drpy_cinema.js',
          },
        ),
        dio: dio,
      );

      final drpyMatches = await drpyEngine.search('流浪地球');
      expect(drpyMatches.length, 1);
      expect(drpyMatches.first.title, '流浪地球2');
      expect(drpyMatches.first.posterUrl, '$baseUrl/img/wandering.jpg');

      final drpyDetail = await drpyEngine.getDetail(drpyMatches.first);
      expect(drpyDetail.routes.length, 2);
      expect(drpyDetail.routes[0].name, '极速线路');
      expect(drpyDetail.routes[0].episodes.length, 2);

      final drpyStream = await drpyEngine.resolvePlayStream(drpyDetail.routes[0].episodes.first);
      expect(drpyStream.url, '$baseUrl/stream/earth2_ep1.m3u8');
      expect(drpyStream.headers['X-From-Drpy'], '1');

      // 2. 标准 JS 规则（search / detail / play 同步风格自动转 async/await）
      final stdScript = '''
function search(kw) {
  const txt = request('$baseUrl/std/search?q=' + encodeURIComponent(kw));
  const data = JSON.parse(txt);
  return data.items.map(x => ({ id: x.id, title: x.name, poster: x.pic, remarks: x.note }));
}
function detail(id) {
  return {
    routes: [{ name: '超清源', episodes: [{ title: '第1集', url: 'ep_token_' + id }] }]
  };
}
function play(flag, id) {
  return {
    url: '$baseUrl/hls/' + id + '.m3u8?sig=' + md5(flag + ':' + id),
    headers: { 'X-JS-Flag': flag }
  };
}
''';
      final stdManifest = PluginManifest.fromJsScript(
        script: stdScript,
        fallbackName: '标准JS影院',
      );
      final stdEngine = JsRulePluginEngine(manifest: stdManifest, dio: dio);

      final stdMatches = await stdEngine.search('三体');
      expect(stdMatches.length, 1);
      expect(stdMatches.first.title, '三体动画 (三体)');

      final stdDetail = await stdEngine.getDetail(stdMatches.first);
      expect(stdDetail.routes.first.name, '超清源');

      final stdStream = await stdEngine.resolvePlayStream(stdDetail.routes.first.episodes.first);
      expect(stdStream.url, contains('/hls/ep_token_std_99.m3u8?sig='));
      expect(stdStream.headers['X-JS-Flag'], '超清源');
    });

    test('TvBoxConfigImporter 支持 okhttp UA、JPEG 图片隐写 ** Base64、2423 AES 加密壳与多仓自动展开', () async {
      final dio = DioFactory.create();
      const importer = TvBoxConfigImporter();

      // 1. JPEG 二进制隐写 `**` Base64 + okhttp/3.15 UA 校验
      final stegoRes = await importer.fetchAndParseFromUrl(dio, '$baseUrl/tvbox/stego');
      expect(stegoRes.jsCount, 1);
      expect(stegoRes.skippedJarCount, 1);
      expect(stegoRes.plugins.first.name, '隐写JS源');

      // 2. 多仓目录 `urls` 自动追踪首个可用子仓
      final multiRes = await importer.fetchAndParseFromUrl(dio, '$baseUrl/tvbox/multi');
      expect(multiRes.jsCount, 1);
      expect(multiRes.plugins.first.name, '隐写JS源');

      // 3. TVBox `2423...2324` AES-128-CBC 十六进制加密壳解密
      const rawKey = 'mykey123';
      const rawIv = '1700000000000'; // 13 chars -> 26 hex chars
      const plainJson = '{"sites":[{"key":"t4_aes","name":"加密T4源","type":4,"api":"https://t4.example/api"}]}';
      final keyBytes = Uint8List.fromList(utf8.encode(rawKey.padRight(16, '0')));
      final ivBytes = Uint8List.fromList(utf8.encode(rawIv.padRight(16, '0')));
      final cipherBytes = AesCipher.encryptBytes(
        plaintext: Uint8List.fromList(utf8.encode(plainJson)),
        key: keyBytes,
        iv: ivBytes,
        mode: 'CBC',
        padding: 'Pkcs7',
      );
      final envelope = '2423${AesCipher.bytesToHex(Uint8List.fromList(utf8.encode(rawKey)))}'
          '2324${AesCipher.bytesToHex(cipherBytes)}'
          '${AesCipher.bytesToHex(Uint8List.fromList(utf8.encode(rawIv)))}';

      final aesRes = importer.parseJsonText(envelope);
      expect(aesRes.t4Count, 1);
      expect(aesRes.plugins.first.name, '加密T4源');
    });
  });
}
