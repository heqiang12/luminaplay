import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:luminaplay/core/models/media_models.dart';
import 'package:luminaplay/core/network/dio_factory.dart';
import 'package:luminaplay/features/plugins/data/tvbox_config_importer.dart';
import 'package:luminaplay/features/plugins/domain/plugin_models.dart';
import 'package:luminaplay/features/plugins/engines/aes_cipher.dart';
import 'package:luminaplay/features/plugins/engines/js_rule_engine.dart';
import 'package:luminaplay/features/plugins/engines/quark_cloud_client.dart';
import 'package:luminaplay/features/plugins/engines/quark_drive_provider.dart';
import 'package:luminaplay/features/plugins/engines/quark_pan_search_engine.dart';

void main() {
  group('纯 Dart AES-128/256 加密器校验 (FIPS-197 & CBC/ECB)', () {
    test('NIST FIPS-197 AES-128 ECB 标准向量校验通过', () {
      // FIPS-197 Appendix B 官方测试向量
      final key = AesCipher.hexToBytes('2b7e151628aed2a6abf7158809cf4f3c');
      final plain = AesCipher.hexToBytes('3243f6a8885a308d313198a2e0370734');
      final encrypted = AesCipher.encryptBytes(
        plaintext: plain,
        key: key,
        mode: 'ECB',
        padding: 'NoPadding',
      );
      expect(AesCipher.bytesToHex(encrypted), '3925841d02dc09fbdc118597196a0b32');

      final decrypted = AesCipher.decryptBytes(
        ciphertext: encrypted,
        key: key,
        mode: 'ECB',
        padding: 'NoPadding',
      );
      expect(AesCipher.bytesToHex(decrypted), '3243f6a8885a308d313198a2e0370734');
    });

    test('AES-128 CBC + PKCS7 中文字符串加解密往返一致', () {
      final key = Uint8List.fromList(utf8.encode('1234567890abcdef'));
      final iv = Uint8List.fromList(utf8.encode('fedcba0987654321'));
      const text = 'https://cdn.example.com/hls/流浪地球4K.m3u8?token=vip';

      final encB64 = AesCipher.encryptBase64(
        dataBase64: base64Encode(utf8.encode(text)),
        keyBase64: base64Encode(key),
        ivBase64: base64Encode(iv),
      );
      final decB64 = AesCipher.decryptBase64(
        dataBase64: encB64,
        keyBase64: base64Encode(key),
        ivBase64: base64Encode(iv),
      );
      expect(utf8.decode(base64Decode(decB64)), text);
    });
  });

  group('完整版 DRPY2 模板库、hostJs、CryptoJS 与 CatVodOpen 引擎全链路测试', () {
    late HttpServer server;
    late String baseUrl;
    const aesKey = '1234567890abcdef';
    const aesIv = 'fedcba0987654321';

    setUpAll(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      baseUrl = 'http://127.0.0.1:${server.port}';

      server.listen((HttpRequest req) async {
        final path = req.uri.path;

        // 1. 模拟域名发布页（供 hostJs 动态提取最新域名）
        if (path == '/publish/latest-host') {
          req.response.headers.contentType = ContentType.html;
          req.response.write('<a class="latest" href="$baseUrl">最新线路</a>');
          await req.response.close();
          return;
        }

        // 2. 模拟 mxpro 模板标准站点首页（供 class_parse 抓取分类）
        if (path == '/') {
          req.response.headers.contentType = ContentType.html;
          req.response.write('''
<!DOCTYPE html>
<html><body>
  <ul class="navbar-items">
    <li><a href="/">首页</a></li>
    <li><a href="/hot">热榜</a></li>
    <li><a href="/vodtype/1.html">电影</a></li>
    <li><a href="/vodtype/2.html">连续剧</a></li>
    <li><a href="/vodtype/4.html">动漫</a></li>
  </ul>
</body></html>
''');
          await req.response.close();
          return;
        }

        // 3. 模拟 mxpro 模板搜索页（校验预处理注入的自定义 Header）
        if (path.startsWith('/vodsearch/')) {
          final auth = req.headers.value('x-pre-token') ?? '';
          req.response.headers.contentType = ContentType.html;
          req.response.write('''
<!DOCTYPE html>
<html><body>
  <div class="module-item">
    <a href="/voddetail/888.html">
      <div class="module-card-item-title">三体 ($auth)</div>
      <img class="lazyload" data-original="/img/3body.jpg" />
      <div class="module-item-note">4K HDR</div>
    </a>
  </div>
</body></html>
''');
          await req.response.close();
          return;
        }

        // 4. 模拟 mxpro 模板详情页（含待剔除广告线路与待重命名线路）
        if (path == '/voddetail/888.html') {
          req.response.headers.contentType = ContentType.html;
          req.response.write('''
<!DOCTYPE html>
<html><body>
  <h1>三体</h1>
  <div class="module-tab-item">广告线路</div>
  <div class="module-tab-item">lz_m3u8</div>
  <div class="module-play-list"><a href="/play/ad">广告</a></div>
  <div class="module-play-list"><a href="/play/aes-ep1">第1集</a></div>
</body></html>
''');
          await req.response.close();
          return;
        }

        // 5. 模拟 AES-128-CBC 加密播放接口
        if (path == '/play/aes-ep1') {
          final streamUrl = '$baseUrl/hls/3body_4k.m3u8';
          final encB64 = AesCipher.encryptBase64(
            dataBase64: base64Encode(utf8.encode(streamUrl)),
            keyBase64: base64Encode(utf8.encode(aesKey)),
            ivBase64: base64Encode(utf8.encode(aesIv)),
          );
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode(<String, dynamic>{'cipher': encB64}));
          await req.response.close();
          return;
        }

        // 6. 模拟 CatVodOpen 站点 HTML
        if (path == '/catvod/home') {
          req.response.headers.contentType = ContentType.html;
          req.response.write('''
<nav><a class="cat" data-id="movie">电影</a><a class="cat" data-id="tv">剧集</a></nav>
<div class="card"><a href="/catvod/d/99" title="繁花"><img src="/img/blossom.jpg" /><span class="note">完结</span></a></div>
''');
          await req.response.close();
          return;
        }
        if (path == '/catvod/search') {
          req.response.headers.contentType = ContentType.html;
          req.response.write('''
<div class="result-item" data-id="99"><a class="name">繁花</a><span class="rem">4K臻彩</span></div>
''');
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

    test('DRPY2 10行短规则：模板继承 mxpro + hostJs + 预处理 + class_parse + tab过滤重命名 + \$js.toString + CryptoJS AES 解密', () async {
      const shortDrpyRule = r'''
var rule = {
  title: '极简MXPro站点',
  模板: 'mxpro',
  host: 'http://127.0.0.1:1',
  hostJs: 'let html = request(HOST_PUB); HOST = pdfh(html, "a.latest&&href");',
  '预处理': 'rule_fetch_params.headers["X-Pre-Token"] = "pre_ok_99";',
  tab_remove: ['广告'],
  tab_rename: { 'lz_m3u8': '量子蓝光' },
  lazy: $js.toString(() => {
    let raw = request(input);
    let data = JSON.parse(raw);
    let key = CryptoJS.enc.Utf8.parse('1234567890abcdef');
    let iv = CryptoJS.enc.Utf8.parse('fedcba0987654321');
    let realUrl = CryptoJS.AES.decrypt(data.cipher, key, {
      iv: iv,
      mode: CryptoJS.mode.CBC,
      padding: CryptoJS.pad.Pkcs7
    }).toString(CryptoJS.enc.Utf8);
    input = { parse: 0, url: realUrl, header: { 'X-Sign': CryptoJS.MD5('ok').toString() } };
  })
};
''';
      final scriptWithPub = shortDrpyRule.replaceAll(
        'HOST_PUB',
        jsonEncode('$baseUrl/publish/latest-host'),
      );

      final engine = JsRulePluginEngine(
        manifest: PluginManifest(
          id: 'js_mxpro_test',
          name: '极简MXPro站点',
          version: '1.0.0',
          apiLevel: 1,
          engine: PluginEngineType.jsRule,
          baseUrl: '',
          config: <String, dynamic>{'script': scriptWithPub},
        ),
        dio: DioFactory.create(),
      );

      // 1. class_parse 动态分类抓取（经 hostJs 解析到真实 baseUrl）
      final cats = await engine.fetchCategories();
      expect(cats.map((c) => c.name), containsAll(<String>['电影', '连续剧', '动漫']));
      expect(cats.firstWhere((c) => c.name == '电影').id, '1');

      // 2. 搜索（验证 mxpro 搜索模板 + 预处理 Header 注入）
      final matches = await engine.search('三体');
      expect(matches, hasLength(1));
      expect(matches.first.title, '三体 (pre_ok_99)');
      expect(matches.first.remarks, '4K HDR');

      // 3. 详情（验证 mxpro 二级模板 + tab_remove 剔除广告 + tab_rename 重命名）
      final detail = await engine.getDetail(matches.first);
      expect(detail.routes, hasLength(1));
      expect(detail.routes.first.name, '量子蓝光');
      expect(detail.routes.first.episodes, hasLength(1));

      // 4. 播放解析（验证 $js.toString + CryptoJS AES-CBC 解密 + MD5 签名头）
      final stream = await engine.resolvePlayStream(detail.routes.first.episodes.first);
      expect(stream.url, '$baseUrl/hls/3body_4k.m3u8');
      expect(stream.headers['X-Sign'], '444bcb3a3fcf8389296c49467f27e1d6');
    });

    test('CatVodOpen ES Module 规则：import/export default + req + cheerio load() + lodash 全链路跑通', () async {
      final catVodScript = '''
import { load } from 'assets://js/lib/cat.js';
import Crypto from 'assets://js/lib/crypto-js.js';

let siteHost = '';

async function init(ext) {
  siteHost = ext || '$baseUrl';
}

async function home() {
  const res = await req(siteHost + '/catvod/home');
  const \$ = load(res.content);
  const classes = [];
  \$('a.cat').each((i, el) => {
    classes.push({ type_id: \$(el).attr('data-id'), type_name: \$(el).text() });
  });
  return JSON.stringify({ class: classes });
}

async function homeVod() {
  const res = await req(siteHost + '/catvod/home');
  const \$ = load(res.content);
  const list = [];
  \$('.card').each((i, el) => {
    const a = \$(el).find('a');
    list.push({
      vod_id: a.attr('href'),
      vod_name: a.attr('title'),
      vod_pic: \$(el).find('img').attr('src'),
      vod_remarks: \$(el).find('.note').text()
    });
  });
  return JSON.stringify({ list });
}

async function search(wd) {
  const res = await req(siteHost + '/catvod/search?wd=' + encodeURIComponent(wd));
  const \$ = load(res.content);
  const list = _.map(\$('.result-item').toArray(), (el) => ({
    vod_id: \$(el).attr('data-id'),
    vod_name: \$(el).find('.name').text(),
    vod_remarks: \$(el).find('.rem').text()
  }));
  return JSON.stringify({ list });
}

async function detail(id) {
  return JSON.stringify({
    list: [{
      vod_id: id,
      vod_play_from: 'CatVod蓝光',
      vod_play_url: '第1集\$cat_ep_1'
    }]
  });
}

async function play(flag, id) {
  const sig = Crypto.MD5(flag + ':' + id).toString();
  return JSON.stringify({
    parse: 0,
    url: siteHost + '/hls/' + id + '.m3u8?sig=' + sig,
    header: { 'X-CatVod': '1' }
  });
}

export default { init, home, homeVod, search, detail, play };
''';

      final engine = JsRulePluginEngine(
        manifest: PluginManifest(
          id: 'catvod_test',
          name: 'CatVod测试源',
          version: '1.0.0',
          apiLevel: 1,
          engine: PluginEngineType.jsRule,
          baseUrl: '',
          config: <String, dynamic>{
            'script': catVodScript,
            'ext': baseUrl,
          },
        ),
        dio: DioFactory.create(),
      );

      final cats = await engine.fetchCategories();
      expect(cats.map((c) => c.name), containsAll(<String>['电影', '剧集']));

      final homePage = await engine.browseCategory();
      expect(homePage.items, hasLength(1));
      expect(homePage.items.first.title, '繁花');

      final searchRes = await engine.search('繁花');
      expect(searchRes, hasLength(1));
      expect(searchRes.first.remarks, '4K臻彩');

      final detail = await engine.getDetail(searchRes.first);
      expect(detail.routes, hasLength(1));
      expect(detail.routes.first.name, 'CatVod蓝光');

      final stream = await engine.resolvePlayStream(detail.routes.first.episodes.first);
      expect(stream.url, contains('/hls/cat_ep_1.m3u8?sig='));
      expect(stream.headers['X-CatVod'], '1');
    });

    test('TVBox 配置导入器正确识别 CatVodOpen *_open.js 并保留 ext 参数', () {
      const configJson = '''
{
  "sites": [
    {
      "key": "cat_wogg",
      "name": "玩偶CatVod",
      "type": 3,
      "api": "./js/wogg_open.js",
      "ext": "https://wogg.example.com"
    }
  ]
}
''';
      final result = const TvBoxConfigImporter().parseJsonText(
        configJson,
        baseConfigUrl: 'https://repo.example.com/config.json',
      );
      expect(result.jsCount, 1);
      expect(result.plugins.first.config['scriptUrl'], 'https://repo.example.com/js/wogg_open.js');
      expect(result.plugins.first.config['ext'], 'https://wogg.example.com');
      expect(result.plugins.first.config['jsMode'], 'catvod');
    });
  });

  group('原生夸克网盘直连引擎、自动转存复用、原画直链与全引擎联动测试', () {
    late HttpServer server;
    late String baseUrl;
    var saveCallCount = 0;
    var deletedFids = <String>[];
    var failDownloadOnce = false;
    late List<Map<String, dynamic>> tempDirFiles;

    setUpAll(() async {
      tempDirFiles = <Map<String, dynamic>>[];
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      baseUrl = 'http://127.0.0.1:${server.port}';

      server.listen((HttpRequest req) async {
        final path = req.uri.path;
        final q = req.uri.queryParameters;

        // 账号昵称接口（附带 Set-Cookie 令牌轮换测试）
        if (path == '/account/info') {
          req.response.headers.add('set-cookie', '__puus=rotated_token_888; Path=/; HttpOnly');
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode(<String, dynamic>{
            'success': true,
            'data': <String, dynamic>{'nickname': '星幕SVIP用户'},
          }));
          await req.response.close();
          return;
        }

        // 会员状态与空间容量接口
        if (path == '/1/clouddrive/member') {
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode(<String, dynamic>{
            'code': 0,
            'data': <String, dynamic>{
              'member_type': 'SUPER_VIP',
              'use_capacity': 1024 * 1024 * 1024 * 120,
              'total_capacity': 1024 * 1024 * 1024 * 6000,
            },
          }));
          await req.response.close();
          return;
        }

        // 个人网盘搜索接口
        if (path == '/1/clouddrive/file/search') {
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode(<String, dynamic>{
            'code': 0,
            'data': <String, dynamic>{
              'list': <Map<String, dynamic>>[
                <String, dynamic>{
                  'fid': 'personal_fid_1',
                  'file_name': '沙丘2.Dune.Part.Two.2024.2160p.4K.mkv',
                  'dir': false,
                  'size': 21474836480,
                },
              ],
            },
          }));
          await req.response.close();
          return;
        }

        // 个人网盘目录浏览接口
        if (path == '/1/clouddrive/file/sort') {
          final pdir = q['pdir_fid'] ?? '0';
          req.response.headers.contentType = ContentType.json;
          if (pdir == '0') {
            req.response.write(jsonEncode(<String, dynamic>{
              'code': 0,
              'data': <String, dynamic>{
                'list': <Map<String, dynamic>>[
                  <String, dynamic>{'fid': 'dir_movies', 'file_name': '4K电影收藏', 'dir': true},
                  <String, dynamic>{
                    'fid': 'dir_temp',
                    'file_name': QuarkCloudClient.defaultTempFolderName,
                    'dir': true,
                  },
                ],
              },
            }));
          } else if (pdir == 'dir_movies') {
            req.response.write(jsonEncode(<String, dynamic>{
              'code': 0,
              'data': <String, dynamic>{
                'list': <Map<String, dynamic>>[
                  <String, dynamic>{
                    'fid': 'personal_fid_1',
                    'file_name': '沙丘2.2024.4K.mkv',
                    'dir': false,
                    'size': 1024,
                  },
                ],
              },
            }));
          } else if (pdir == 'dir_temp') {
            req.response.write(jsonEncode(<String, dynamic>{
              'code': 0,
              'data': <String, dynamic>{'list': tempDirFiles},
            }));
          } else {
            req.response.write(jsonEncode(<String, dynamic>{'code': 0, 'data': {'list': <dynamic>[]}}));
          }
          await req.response.close();
          return;
        }

        // 分享换取 stoken
        if (path == '/1/clouddrive/share/sharepage/token') {
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode(<String, dynamic>{
            'code': 0,
            'data': <String, dynamic>{
              'stoken': 'mock_stoken_abc',
              'title': '庆余年 第二季 4K 杜比视界',
            },
          }));
          await req.response.close();
          return;
        }

        // 分享目录递归详情（含一级文件夹 -> 二级视频文件）
        if (path == '/1/clouddrive/share/sharepage/detail') {
          final pdir = q['pdir_fid'] ?? '0';
          req.response.headers.contentType = ContentType.json;
          if (pdir == '0') {
            req.response.write(jsonEncode(<String, dynamic>{
              'code': 0,
              'data': <String, dynamic>{
                'list': <Map<String, dynamic>>[
                  <String, dynamic>{'fid': 'share_dir_s2', 'file_name': '4K高码版', 'dir': true},
                  <String, dynamic>{'fid': 'readme_txt', 'file_name': '说明.txt', 'dir': false},
                ],
              },
            }));
          } else {
            req.response.write(jsonEncode(<String, dynamic>{
              'code': 0,
              'data': <String, dynamic>{
                'list': <Map<String, dynamic>>[
                  <String, dynamic>{
                    'fid': 'share_ep_2',
                    'file_name': '庆余年.S02E02.2160p.4K.mp4',
                    'dir': false,
                    'size': 2000,
                    'share_fid_token': 'tok_ep2',
                  },
                  <String, dynamic>{
                    'fid': 'share_ep_1',
                    'file_name': '庆余年.S02E01.2160p.4K.mp4',
                    'dir': false,
                    'size': 1000,
                    'share_fid_token': 'tok_ep1',
                  },
                ],
              },
            }));
          }
          await req.response.close();
          return;
        }

        // 转存接口
        if (path == '/1/clouddrive/share/sharepage/save') {
          saveCallCount++;
          final rawBody = await utf8.decoder.bind(req).join();
          final body = jsonDecode(rawBody) as Map<String, dynamic>;
          final srcFid = (body['fid_list'] as List).first.toString();
          final newFid = 'saved_${srcFid}_$saveCallCount';
          final name = srcFid == 'share_ep_1'
              ? '庆余年.S02E01.2160p.4K.mp4'
              : '庆余年.S02E02.2160p.4K.mp4';
          final size = srcFid == 'share_ep_1' ? 1000 : 2000;
          tempDirFiles.add(<String, dynamic>{
            'fid': newFid,
            'file_name': name,
            'dir': false,
            'size': size,
            'updated_at': DateTime.now().millisecondsSinceEpoch + saveCallCount,
          });
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode(<String, dynamic>{
            'code': 0,
            'data': <String, dynamic>{'task_id': 'task_$newFid'},
          }));
          await req.response.close();
          return;
        }

        // 任务轮询接口
        if (path == '/1/clouddrive/task') {
          final tid = q['task_id'] ?? '';
          final savedFid = tid.replaceFirst('task_', '');
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode(<String, dynamic>{
            'code': 0,
            'data': <String, dynamic>{
              'status': 2,
              'save_as': <String, dynamic>{
                'save_as_top_fids': <String>[savedFid],
              },
            },
          }));
          await req.response.close();
          return;
        }

        // 删除文件接口
        if (path == '/1/clouddrive/file/delete') {
          final rawBody = await utf8.decoder.bind(req).join();
          final body = jsonDecode(rawBody) as Map<String, dynamic>;
          final list = (body['filelist'] as List).map((e) => e.toString()).toList();
          deletedFids.addAll(list);
          tempDirFiles.removeWhere((f) => list.contains(f['fid']));
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode(<String, dynamic>{'code': 0, 'data': <String, dynamic>{}}));
          await req.response.close();
          return;
        }

        // VIP 原画直链接口
        if (path == '/1/clouddrive/file/download') {
          if (failDownloadOnce) {
            failDownloadOnce = false;
            req.response.statusCode = 403;
            req.response.write(jsonEncode(<String, dynamic>{'code': 403, 'message': 'rate limit'}));
            await req.response.close();
            return;
          }
          final rawBody = await utf8.decoder.bind(req).join();
          final body = jsonDecode(rawBody) as Map<String, dynamic>;
          final fid = (body['fids'] as List).first.toString();
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode(<String, dynamic>{
            'code': 0,
            'data': <Map<String, dynamic>>[
              <String, dynamic>{
                'fid': fid,
                'download_url': '$baseUrl/quark-cdn/original/$fid.mp4',
              },
            ],
          }));
          await req.response.close();
          return;
        }

        // 转码流兜底接口
        if (path == '/1/clouddrive/file/v2/play') {
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode(<String, dynamic>{
            'code': 0,
            'data': <String, dynamic>{
              'video_list': <Map<String, dynamic>>[
                <String, dynamic>{
                  'resolution': 'high',
                  'video_info': <String, dynamic>{'url': '$baseUrl/quark-cdn/transcode/1080p.m3u8'},
                },
                <String, dynamic>{
                  'resolution': '4k',
                  'video_info': <String, dynamic>{'url': '$baseUrl/quark-cdn/transcode/4k.m3u8'},
                },
              ],
            },
          }));
          await req.response.close();
          return;
        }

        // 模拟网盘影视搜片站（玩偶风格 HTML）
        if (path == '/pan-site/search') {
          req.response.headers.contentType = ContentType.html;
          req.response.write('''
<div class="pan-item">
  <a class="t" href="/pan-site/detail/qyn2">庆余年 第二季</a>
  <span class="tag">4K夸克</span>
</div>
''');
          await req.response.close();
          return;
        }
        if (path == '/pan-site/detail/qyn2') {
          req.response.headers.contentType = ContentType.html;
          req.response.write('''
<div class="links">
  <a href="https://pan.quark.cn/s/abc123456789?pwd=8888">夸克4K原盘合集</a>
</div>
''');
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

    setUp(() {
      saveCallCount = 0;
      deletedFids = <String>[];
      tempDirFiles.clear();
      failDownloadOnce = false;
    });

    test('夸克分享链接与口令文本解析准确提取 pwdId 与提取码', () {
      final r1 = QuarkCloudClient.parseShareUrl(
        '我用夸克网盘分享了「庆余年2」，链接：https://pan.quark.cn/s/AbC123456789 提取码：9x8Y',
      );
      expect(r1, isNotNull);
      expect(r1!.pwdId, 'AbC123456789');
      expect(r1.passcode, '9x8Y');
      expect(r1.canonicalUrl, 'https://pan.quark.cn/s/AbC123456789');

      final r2 = QuarkCloudClient.parseShareUrl('push://https://pan.quark.cn/s/xyz999?pwd=abcd');
      expect(r2!.pwdId, 'xyz999');
      expect(r2.passcode, 'abcd');
    });

    test('账号 VIP 校验、Cookie 令牌轮换回调、个人盘浏览与直连播放', () async {
      String? rotatedCookie;
      final client = QuarkCloudClient(
        dio: DioFactory.create(),
        cookie: '__pus=init_a; __puus=old_token',
        driveApiBase: baseUrl,
        accountApiBase: baseUrl,
        onCookieUpdated: (c) => rotatedCookie = c,
      );

      final info = await client.verifyAccount();
      expect(info.nickname, '星幕SVIP用户');
      expect(info.isVip, isTrue);
      expect(info.memberLabel, '超级会员 (SVIP)');
      expect(rotatedCookie, contains('__puus=rotated_token_888'));

      final driveProvider = QuarkDriveProvider(client: client);
      final cats = await driveProvider.fetchCategories();
      // 应自动过滤专属临时播放目录
      expect(cats.map((c) => c.name), contains('4K电影收藏'));
      expect(cats.map((c) => c.name), isNot(contains(QuarkCloudClient.defaultTempFolderName)));

      final matches = await driveProvider.search('沙丘2');
      expect(matches, hasLength(1));
      expect(matches.first.providerKind, ProviderKind.cloudDrive);
      expect(matches.first.routes.first.episodes.first.playUrl, 'quark://file/personal_fid_1');

      final stream = await driveProvider.resolvePlayStream(
        matches.first.routes.first.episodes.first,
      );
      expect(stream.url, '$baseUrl/quark-cdn/original/personal_fid_1.mp4');
      expect(stream.headers['Cookie'], contains('__puus=rotated_token_888'));
      expect(stream.headers['User-Agent'], contains('quark-cloud-drive'));
    });

    test('夸克分享递归展开、自动转存复用、超限自动清理与原画降级转码兜底', () async {
      final client = QuarkCloudClient(
        dio: DioFactory.create(),
        cookie: '__pus=vip_user',
        maxTempFiles: 1,
        driveApiBase: baseUrl,
        accountApiBase: baseUrl,
      );

      final routes = await client.expandShareToRoutes('https://pan.quark.cn/s/abc123456789');
      expect(routes, hasLength(1));
      expect(routes.first.name, '夸克 · 4K高码版');
      expect(routes.first.episodes, hasLength(2));
      // 验证按自然集数排序（第1集排在第2集前）
      expect(routes.first.episodes.first.index, 1);
      expect(routes.first.episodes.last.index, 2);

      // 首次播放第1集 -> 触发一次转存并换取原画直链
      final s1 = await client.resolveEpisodePlayStream(routes.first.episodes.first);
      expect(saveCallCount, 1);
      expect(s1.url, contains('/quark-cdn/original/saved_share_ep_1_1.mp4'));

      // 再次播放第1集 -> 同名同大小直接秒复用（不新增转存）
      final s1Again = await client.resolveEpisodePlayStream(routes.first.episodes.first);
      expect(saveCallCount, 1);
      expect(s1Again.url, s1.url);

      // 播放第2集（临时目录上限=1）-> 自动清理第1集旧缓存后再转存第2集
      final s2 = await client.resolveEpisodePlayStream(routes.first.episodes.last);
      expect(saveCallCount, 2);
      expect(deletedFids, contains('saved_share_ep_1_1'));
      expect(s2.url, contains('/quark-cdn/original/saved_share_ep_2_2.mp4'));

      // 模拟原画直链被限流 -> 自动回退 4K 转码流
      failDownloadOnce = true;
      final fallbackStream = await client.resolveEpisodePlayStream(routes.first.episodes.last);
      expect(fallbackStream.url, '$baseUrl/quark-cdn/transcode/4k.m3u8');

      // 一键清空临时目录
      final cleared = await client.clearTempFolder();
      expect(cleared, 1);
      expect(tempDirFiles, isEmpty);
    });

    test('网盘搜片站引擎 (quark_pan_search) 与 JS 规则引擎跨引擎自动展开夸克分享播放', () async {
      final client = QuarkCloudClient(
        dio: DioFactory.create(),
        cookie: '__pus=vip_user',
        driveApiBase: baseUrl,
        accountApiBase: baseUrl,
      );

      // 1. 声明式网盘搜索站引擎
      final panEngine = QuarkPanSearchPluginEngine(
        manifest: PluginManifest(
          id: 'pan_wogg_demo',
          name: '网盘影视站示例',
          version: '1.0.0',
          apiLevel: 1,
          engine: PluginEngineType.quarkPanSearch,
          baseUrl: baseUrl,
          config: const <String, dynamic>{
            'searchUrl': '/pan-site/search?wd=@keyword',
            'searchSpec': '.pan-item;a.t&&Text;;.tag&&Text;a.t&&href',
          },
        ),
        dio: DioFactory.create(),
        quarkClient: client,
      );

      final panResults = await panEngine.search('庆余年');
      expect(panResults, hasLength(1));
      final panDetail = await panEngine.getDetail(panResults.first);
      expect(panDetail.routes, hasLength(1));
      expect(panDetail.routes.first.episodes, hasLength(2));
      final panStream = await panEngine.resolvePlayStream(panDetail.routes.first.episodes.first);
      expect(panStream.url, contains('/quark-cdn/original/'));

      // 2. JS 规则返回 push://https://pan.quark.cn/s/... 自动展开为夸克分集并播放
      const jsQuarkRule = '''
async function search(kw) {
  return [{ id: 'q1', title: '庆余年2 JS网盘版' }];
}
async function detail(id) {
  return {
    vod_play_from: '夸克分享',
    vod_play_url: '合集\$push://https://pan.quark.cn/s/abc123456789'
  };
}
''';
      final jsEngine = JsRulePluginEngine(
        manifest: PluginManifest(
          id: 'js_with_quark',
          name: 'JS网盘联动测试',
          version: '1.0.0',
          apiLevel: 1,
          engine: PluginEngineType.jsRule,
          baseUrl: '',
          config: const <String, dynamic>{'script': jsQuarkRule},
        ),
        dio: DioFactory.create(),
        quarkShareExpander: client.expandShareToRoutes,
        quarkSharePlayer: client.resolveEpisodePlayStream,
      );

      final jsMatches = await jsEngine.search('庆余年');
      final jsDetail = await jsEngine.getDetail(jsMatches.first);
      expect(jsDetail.routes.first.name, '夸克 · 4K高码版');
      expect(jsDetail.routes.first.episodes, hasLength(2));

      final jsStream = await jsEngine.resolvePlayStream(jsDetail.routes.first.episodes.first);
      expect(jsStream.url, contains('/quark-cdn/original/'));
    });
  });
}
