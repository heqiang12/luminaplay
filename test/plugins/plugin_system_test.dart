import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:luminaplay/core/models/media_models.dart';
import 'package:luminaplay/core/network/dio_factory.dart';
import 'package:luminaplay/core/storage/app_database.dart';
import 'package:luminaplay/features/history/data/history_repository.dart';
import 'package:luminaplay/features/plugins/data/plugin_storage_service.dart';
import 'package:luminaplay/features/plugins/data/plugin_update_manager.dart';
import 'package:luminaplay/features/plugins/data/tvbox_config_importer.dart';
import 'package:luminaplay/features/plugins/domain/plugin_models.dart';
import 'package:luminaplay/features/plugins/engines/cms_json_engine.dart';
import 'package:luminaplay/features/plugins/engines/static_catalog_engine.dart';
import 'package:luminaplay/features/plugins/engines/webdav_alist_provider.dart';
import 'package:luminaplay/features/plugins/engines/xpath_engine.dart';

void main() {
  late HttpServer server;
  late String baseUrl;
  late String v120RuleJson;
  late String v120RuleSha256;

  setUpAll(() async {
    HttpOverrides.global = null;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    baseUrl = 'http://${server.address.address}:${server.port}';

    v120RuleJson = jsonEncode(<String, dynamic>{
      'id': 'cms_demo',
      'name': '标准影视源(已热更新)',
      'version': '1.2.0',
      'apiLevel': 1,
      'engine': 'cms_json',
      'baseUrl': '$baseUrl/cms',
      'enabled': true,
      'priority': 100,
    });
    v120RuleSha256 = sha256.convert(utf8.encode(v120RuleJson)).toString();

    server.listen((HttpRequest req) async {
      final path = req.uri.path;

      // 1. Mock CMS JSON 接口
      if (path == '/cms') {
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode(<String, dynamic>{
          'code': 1,
          'list': <Map<String, dynamic>>[
            <String, dynamic>{
              'vod_id': 77,
              'vod_name': '庆余年 第二季',
              'vod_pic': '$baseUrl/poster.jpg',
              'vod_remarks': '更新至36集',
              'vod_year': '2024',
              'vod_play_from': r'高速线路$$$m3u8专线',
              'vod_play_url':
                  r'第1集$https://cdn.example.com/1.mp4#第2集$https://cdn.example.com/2.mp4$$$第01集$https://cdn.example.com/1.m3u8#第02集$https://cdn.example.com/2.m3u8',
            },
          ],
        }));
      }
      // 2. Mock XPath HTML 站点：搜索页 / 详情页 / 播放页
      else if (path == '/xpath/search') {
        req.response.headers.contentType = ContentType.html;
        req.response.write('''
          <html><body>
            <div class="video-card">
              <a href="/xpath/detail/101"><img src="/img/101.jpg" /></a>
              <h3>进击的巨人</h3>
            </div>
          </body></html>
        ''');
      } else if (path == '/xpath/detail/101') {
        req.response.headers.contentType = ContentType.html;
        req.response.write('''
          <html><body>
            <ul class="route-tabs"><li>主线路</li><li>备用线</li></ul>
            <div class="episode-list">
              <a href="/xpath/play/101-1">第01话</a>
              <a href="/xpath/play/101-2">第02话</a>
            </div>
            <div class="episode-list">
              <a href="https://stream.example.com/direct-1.m3u8">直链01</a>
            </div>
          </body></html>
        ''');
      } else if (path == '/xpath/play/101-1') {
        req.response.headers.contentType = ContentType.html;
        req.response.write('''
          <html><body>
            <script>var player = {"url": "https:\\/\\/stream.example.com\\/aot\\/ep1.m3u8?token=abc"};</script>
          </body></html>
        ''');
      }
      // 3. Mock WebDAV PROPFIND (验证 Basic Auth)
      else if (path.startsWith('/dav')) {
        final auth = req.headers.value('authorization') ?? '';
        if (!auth.startsWith('Basic ')) {
          req.response.statusCode = 401;
          await req.response.close();
          return;
        }
        req.response.statusCode = 207;
        req.response.headers.contentType = ContentType('application', 'xml', charset: 'utf-8');
        req.response.write('''<?xml version="1.0" encoding="utf-8"?>
          <D:multistatus xmlns:D="DAV:">
            <D:response>
              <D:href>/dav/</D:href>
              <D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat>
            </D:response>
            <D:response>
              <D:href>/dav/%E4%B8%89%E4%BD%93.S01E01.2160p.mkv</D:href>
              <D:propstat><D:prop><D:resourcetype/></D:prop></D:propstat>
            </D:response>
            <D:response>
              <D:href>/dav/%E4%B8%89%E4%BD%93.S01E02.2160p.mkv</D:href>
              <D:propstat><D:prop><D:resourcetype/></D:prop></D:propstat>
            </D:response>
            <D:response>
              <D:href>/dav/readme.txt</D:href>
              <D:propstat><D:prop><D:resourcetype/></D:prop></D:propstat>
            </D:response>
          </D:multistatus>
        ''');
      }
      // 4. Mock AList API (/api/fs/list, /api/fs/search, /api/fs/get)
      else if (path == '/alist/api/fs/list') {
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode(<String, dynamic>{'code': 200, 'data': <String, dynamic>{}}));
      } else if (path == '/alist/api/fs/search') {
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode(<String, dynamic>{
          'code': 200,
          'data': <String, dynamic>{
            'content': <Map<String, dynamic>>[
              <String, dynamic>{
                'parent': '/quark/剧集/三体',
                'name': '三体.S01E05.4K.mkv',
                'is_dir': false,
              },
            ],
          },
        }));
      } else if (path == '/alist/api/fs/get') {
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode(<String, dynamic>{
          'code': 200,
          'data': <String, dynamic>{
            'raw_url': 'https://quark-temp.example.com/fresh-signed-url.mkv?exp=999',
          },
        }));
      }
      // 5. Mock 远程规则仓库 index.json 与规则文件
      else if (path == '/repo/index.json') {
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode(<String, dynamic>{
          'schemaVersion': 1,
          'updatedAt': '2026-12-10T10:00:00Z',
          'plugins': <Map<String, dynamic>>[
            <String, dynamic>{
              'id': 'cms_demo',
              'name': '标准影视源(已热更新)',
              'version': '1.2.0',
              'apiLevel': 1,
              'engine': 'cms_json',
              'file': 'plugins/cms_demo.json',
              'sha256': v120RuleSha256,
            },
            <String, dynamic>{
              'id': 'future_rule',
              'name': '未来高版本规则',
              'version': '2.0.0',
              'apiLevel': 99,
              'engine': 'xpath',
              'file': 'plugins/future.json',
            },
          ],
        }));
      } else if (path == '/repo/plugins/cms_demo.json') {
        req.response.headers.contentType = ContentType.json;
        req.response.write(v120RuleJson);
      } else {
        req.response.statusCode = 404;
      }
      await req.response.close();
    });
  });

  tearDownAll(() async {
    await server.close(force: true);
  });

  group('阶段六：多引擎插件系统、网盘兼容与远程热更新测试', () {
    test('CMS JSON 引擎正确解析多线路、优先 m3u8 排序与透传 playHeaders', () async {
      final manifest = PluginManifest(
        id: 'cms_demo',
        name: '测试CMS',
        version: '1.0.0',
        apiLevel: 1,
        engine: PluginEngineType.cmsJson,
        baseUrl: '$baseUrl/cms',
        playHeaders: const <String, String>{'Referer': 'https://cms.example.com/'},
        config: const <String, dynamic>{
          'searchPath': '?ac=detail&wd=@keyword',
          'preferredRoutes': <String>['m3u8'],
        },
      );

      final engine = CmsJsonPluginEngine(manifest: manifest, dio: DioFactory.create());
      final matches = await engine.search('庆余年');
      expect(matches.length, 1);
      expect(matches.first.title, '庆余年 第二季');
      expect(matches.first.routes.length, 2);
      // m3u8专线应优先排在第一
      expect(matches.first.routes.first.name, 'm3u8专线');
      expect(matches.first.routes.first.episodes.length, 2);

      final stream = await engine.resolvePlayStream(matches.first.routes.first.episodes[1]);
      expect(stream.url, 'https://cdn.example.com/2.m3u8');
      expect(stream.headers['Referer'], 'https://cms.example.com/');
    });

    test('XPath 网页引擎完成 搜索 -> 多线路详情 -> 播放页正则提取 m3u8 全链路', () async {
      final manifest = PluginManifest(
        id: 'xpath_demo',
        name: '测试XPath',
        version: '1.0.0',
        apiLevel: 1,
        engine: PluginEngineType.xpath,
        baseUrl: baseUrl,
        playHeaders: <String, String>{'Referer': '$baseUrl/'},
        config: <String, dynamic>{
          'searchUrl': '$baseUrl/xpath/search?wd=@keyword',
          'searchList': "//div[@class='video-card']",
          'searchTitle': './/h3/text()',
          'searchLink': './/a/@href',
          'searchPoster': './/img/@src',
          'routeNames': "//ul[@class='route-tabs']/li/text()",
          'chapterRoads': "//div[@class='episode-list']",
          'chapterItems': './/a',
          'chapterTitle': './text()',
          'chapterLink': './@href',
        },
      );

      final engine = XPathPluginEngine(manifest: manifest, dio: DioFactory.create());
      final searchRes = await engine.search('巨人');
      expect(searchRes.length, 1);
      expect(searchRes.first.title, '进击的巨人');
      expect(searchRes.first.posterUrl, '$baseUrl/img/101.jpg');

      final detail = await engine.getDetail(searchRes.first);
      expect(detail.routes.length, 2);
      expect(detail.routes[0].name, '主线路');
      expect(detail.routes[0].episodes.length, 2);

      final stream = await engine.resolvePlayStream(detail.routes[0].episodes[0]);
      expect(stream.url, 'https://stream.example.com/aot/ep1.m3u8?token=abc');
      expect(stream.headers['Referer'], '$baseUrl/');
    });

    test('WebDAV 与 AList 网盘适配器正确过滤视频、刮削季集并动态换取直链', () async {
      final dio = DioFactory.create();

      // 1. WebDAV 协议测试
      final webdavMount = CloudMountConfig(
        id: 'dav1',
        name: '家庭WebDAV',
        protocol: CloudMountProtocol.webdav,
        baseUrl: baseUrl,
        rootPath: '/dav',
        username: 'admin',
        secretToken: 'pass123',
        createdAt: 1,
      );
      final webdavProvider = WebDavAlistProvider(mount: webdavMount, dio: dio);
      expect(await webdavProvider.testConnection(), isTrue);

      final davMatches = await webdavProvider.search('三体');
      expect(davMatches.length, 1);
      expect(davMatches.first.providerKind, ProviderKind.cloudDrive);
      expect(davMatches.first.routes.first.episodes.length, 2);
      expect(davMatches.first.routes.first.episodes[0].index, 1);
      expect(davMatches.first.routes.first.episodes[1].index, 2);
      expect(davMatches.first.routes.first.episodes[0].quality, '2160P');

      final davStream = await webdavProvider.resolvePlayStream(
        davMatches.first.routes.first.episodes[0],
      );
      expect(davStream.headers['Authorization'], startsWith('Basic '));

      // 2. AList API 协议测试（验证每次实时调用 /api/fs/get 换取新鲜直链）
      final alistMount = CloudMountConfig(
        id: 'alist1',
        name: 'AList夸克',
        protocol: CloudMountProtocol.alistApi,
        baseUrl: '$baseUrl/alist',
        rootPath: '/quark',
        secretToken: 'alist-token-xyz',
        createdAt: 1,
      );
      final alistProvider = WebDavAlistProvider(mount: alistMount, dio: dio);
      expect(await alistProvider.testConnection(), isTrue);

      final alistMatches = await alistProvider.search('三体');
      expect(alistMatches.length, 1);
      expect(alistMatches.first.routes.first.episodes.first.index, 5);
      expect(alistMatches.first.routes.first.episodes.first.id, '/quark/剧集/三体/三体.S01E05.4K.mkv');

      final freshStream = await alistProvider.resolvePlayStream(
        alistMatches.first.routes.first.episodes.first,
      );
      expect(freshStream.url, 'https://quark-temp.example.com/fresh-signed-url.mkv?exp=999');
    });

    test('本地种子释放 + 远程 index.json 增量热更新（校验 SHA-256、跳过高 apiLevel、保留本地开关）', () async {
      final tempDir = await Directory.systemTemp.createTemp('luminaplay_plugins_test_');
      addTearDown(() => tempDir.delete(recursive: true));

      final db = await AppDatabase.openInMemory();
      addTearDown(db.close);
      final subRepo = SubscriptionRepository(db);

      final seed1 = jsonEncode(<String, dynamic>{
        'id': 'cms_demo',
        'name': '标准影视源(旧版)',
        'version': '1.0.0',
        'apiLevel': 1,
        'engine': 'cms_json',
        'baseUrl': '$baseUrl/cms',
        'enabled': false, // 用户刻意关闭了该源，热更新后应保留禁用状态！
        'priority': 42,
      });
      final seed2 = jsonEncode(<String, dynamic>{
        'id': 'future_rule',
        'name': '未来规则(旧版)',
        'version': '1.0.0',
        'apiLevel': 1,
        'engine': 'xpath',
        'baseUrl': baseUrl,
      });

      final storage = PluginStorageService(
        storageDirectory: tempDir,
        seedLoader: () async => <String>[seed1, seed2],
      );

      // 首次加载自动从种子释放写入 plugins/v2/plugins.json
      final initial = await storage.loadAll();
      expect(initial.length, 2);
      expect(await storage.pluginsFile.exists(), isTrue);

      await subRepo.upsert(
        PluginSubscription(
          id: 'repo_1',
          name: '本地测试规则仓库',
          indexUrl: '$baseUrl/repo/index.json',
        ),
      );

      final updater = PluginUpdateManager(
        dio: DioFactory.create(),
        storage: storage,
        subscriptionRepo: subRepo,
        clientApiLevel: 1,
      );

      final report = await updater.checkAndUpdateInstalled();
      expect(report.checkedRepos, 1);
      expect(report.updatedIds, <String>['cms_demo']);
      expect(report.skippedIncompatibleIds, <String>['future_rule']);
      expect(report.errors, isEmpty);

      final after = await storage.loadAll();
      final updatedCms = after.firstWhere((e) => e.id == 'cms_demo');
      expect(updatedCms.version, '1.2.0');
      expect(updatedCms.name, '标准影视源(已热更新)');
      // 必须保留用户本地开关与排序优先级
      expect(updatedCms.enabled, isFalse);
      expect(updatedCms.priority, 42);

      // 高 apiLevel 规则保持旧版不被破坏
      final untouchedFuture = after.firstWhere((e) => e.id == 'future_rule');
      expect(untouchedFuture.version, '1.0.0');
    });

    test('原生兼容 Kazumi 规则 JSON、Kazumi 顶层数组 index.json 与 TVBox JSON/XML 导入', () async {
      // 1. 解析 Kazumi 原生规则格式（无 id / 无 engine / 使用 baseURL, searchURL, searchName, searchResult, chapterResult）
      final kazumiRaw = <String, dynamic>{
        'api': '5',
        'type': 'anime',
        'name': 'Kazumi测试源',
        'version': '1.1',
        'baseURL': baseUrl,
        'searchURL': '$baseUrl/xpath/search?wd=@keyword',
        'searchList': "//div[@class='video-card']",
        'searchName': './/h3/text()',
        'searchResult': './/a/@href',
        'chapterRoads': "//div[@class='episode-list']",
        'chapterResult': './/a',
        'referer': '$baseUrl/',
        'useNativePlayer': true,
      };
      final kzManifest = PluginManifest.fromJson(kazumiRaw);
      expect(kzManifest.engine, PluginEngineType.xpath);
      expect(kzManifest.id, startsWith('kazumi_'));
      expect(kzManifest.playHeaders['Referer'], '$baseUrl/');

      final kzEngine = XPathPluginEngine(manifest: kzManifest, dio: DioFactory.create());
      final kzSearch = await kzEngine.search('巨人');
      expect(kzSearch.length, 1);
      final kzDetail = await kzEngine.getDetail(kzSearch.first);
      expect(kzDetail.routes.length, 2);
      expect(kzDetail.routes.first.episodes.first.title, '第01话');

      // 2. 解析 Kazumi 顶层数组格式 index.json
      final kzIndex = RemotePluginIndex.fromDynamic(<Map<String, dynamic>>[
        <String, dynamic>{'name': 'Kazumi测试源', 'version': '1.3', 'api': '5'},
      ]);
      expect(kzIndex.plugins.length, 1);
      expect(kzIndex.plugins.first.id, kzManifest.id);
      expect(kzIndex.plugins.first.file, '${Uri.encodeComponent('Kazumi测试源')}.json');

      // 3. 解析带 // 注释的 TVBox JSON 配置（导入 type=0/1，跳过 type=3 JAR 爬虫）
      const tvboxRaw = '''
      {
        // TVBox 示例配置（注意保留下方 https:// 链接）
        "sites": [
          {"key": "cms1", "name": "标准JSON影院", "type": 1, "api": "https://example.com/api.php/provide/vod/", "searchable": 1},
          {"key": "xml1", "name": "标准XML影院", "type": 0, "api": "https://example.com/api.php/provide/vod/at/xml/", "searchable": 1},
          {"key": "jar1", "name": "安卓JAR爬虫源", "type": 3, "api": "csp_DemoSpider", "searchable": 1}
        ]
      }
      ''';
      const importer = TvBoxConfigImporter();
      final tvRes = importer.parseJsonText(tvboxRaw);
      expect(tvRes.plugins.length, 2);
      expect(tvRes.skippedJarCount, 1);
      expect(tvRes.plugins.first.name, '标准JSON影院');

      // 4. 验证内置开源影院 JSON 模板可直接解析并检索出可播流
      final openJson = await File('assets/plugins/open_cinema_demo.json').readAsString();
      final openManifest = PluginManifest.fromJson(jsonDecode(openJson) as Map<String, dynamic>);
      final openEngine = StaticCatalogPluginEngine(manifest: openManifest);
      final openMatches = await openEngine.search('大雄兔');
      expect(openMatches.length, 1);
      expect(openMatches.first.routes.length, 2);
      final stream = await openEngine.resolvePlayStream(
        openMatches.first.routes.first.episodes.first,
      );
      expect(stream.url, contains('x36xhzz.m3u8'));
    });
  });
}
