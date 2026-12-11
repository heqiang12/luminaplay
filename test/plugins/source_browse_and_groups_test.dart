import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:luminaplay/core/models/media_models.dart';
import 'package:luminaplay/core/network/dio_factory.dart';
import 'package:luminaplay/core/providers/storage_providers.dart';
import 'package:luminaplay/core/storage/app_database.dart';
import 'package:luminaplay/features/catalog/data/source_browser_service.dart';
import 'package:luminaplay/features/catalog/presentation/discover_page.dart';
import 'package:luminaplay/features/plugins/data/plugin_health_checker.dart';
import 'package:luminaplay/features/plugins/data/plugin_storage_service.dart';
import 'package:luminaplay/features/plugins/domain/media_provider.dart';
import 'package:luminaplay/features/plugins/domain/plugin_models.dart';
import 'package:luminaplay/features/plugins/engines/cms_json_engine.dart';
import 'package:luminaplay/features/plugins/engines/js_rule_engine.dart';
import 'package:luminaplay/features/plugins/engines/tvbox_t4_engine.dart';
import 'package:luminaplay/features/plugins/engines/webview_media_sniffer.dart';
import 'package:luminaplay/features/plugins/presentation/plugins_page.dart';
import 'package:luminaplay/features/plugins/providers/plugin_providers.dart';
import 'package:material_ui/material_ui.dart';

class _FakeHealthChecker extends PluginHealthChecker {
  @override
  Future<List<PluginHealthReport>> checkBatch(
    List<PluginManifest> manifests, {
    required Dio dio,
    MediaStreamSniffer? sniffer,
    String probeKeyword = '喜剧',
    int maxConcurrency = 5,
    Duration timeout = const Duration(seconds: 10),
    PluginHealthProgressCallback? onProgress,
  }) async {
    final list = <PluginHealthReport>[
      for (final m in manifests)
        PluginHealthReport(
          pluginId: m.id,
          pluginName: m.name,
          status: m.id == 'bad_src' ? PluginHealthStatus.error : PluginHealthStatus.healthy,
          latencyMs: m.id == 'bad_src' ? 900 : 180,
          message: m.id == 'bad_src' ? 'HTTP 502' : '正常 · 12 个分类',
        ),
    ];
    onProgress?.call(
      PluginHealthProgress(
        completed: manifests.length,
        total: manifests.length,
        healthyCount: list.where((e) => e.status == PluginHealthStatus.healthy).length,
        failedCount: list.where((e) => e.status.isFailure).length,
      ),
    );
    return list;
  }
}

class _FakeBrowsableProvider implements BrowsableMediaProvider {
  _FakeBrowsableProvider({
    required this.id,
    required this.name,
    required this.categories,
    required this.itemsByCat,
  });

  @override
  final String id;

  @override
  final String name;

  final List<ProviderCategory> categories;
  final Map<String, List<ProviderMediaMatch>> itemsByCat;

  @override
  ProviderKind get kind => ProviderKind.plugin;

  @override
  int get priority => 100;

  @override
  Future<List<ProviderCategory>> fetchCategories() async => categories;

  @override
  Future<ProviderBrowsePage> browseCategory({String categoryId = '', int page = 1}) async {
    final list = itemsByCat[categoryId] ?? const <ProviderMediaMatch>[];
    return ProviderBrowsePage(items: list, page: page, hasMore: false);
  }

  @override
  Future<ProviderMediaMatch> getDetail(ProviderMediaMatch baseMatch) async => baseMatch;

  @override
  Future<PlayStream> resolvePlayStream(EpisodeItem episode, {ProviderMediaMatch? match}) async {
    return PlayStream(url: episode.playUrl);
  }

  @override
  Future<List<ProviderMediaMatch>> search(String keyword) async => const <ProviderMediaMatch>[];
}

void main() {
  group('片源直览、源分组持久化与一键批量测活全链路测试', () {
    late HttpServer server;
    late String baseUrl;

    setUpAll(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      baseUrl = 'http://127.0.0.1:${server.port}';

      server.listen((HttpRequest req) async {
        final path = req.uri.path;
        final q = req.uri.queryParameters;

        // 1. 模拟 CMS JSON 分类列表与分类分页接口
        if (path == '/cms/api') {
          req.response.headers.contentType = ContentType.json;
          if (q['ac'] == 'list') {
            req.response.write(
              jsonEncode(<String, dynamic>{
                'class': <Map<String, dynamic>>[
                  <String, dynamic>{'type_id': 6, 'type_name': '喜剧片'},
                  <String, dynamic>{'type_id': 13, 'type_name': '国产剧'},
                ],
              }),
            );
          } else if (q['ac'] == 'detail' && q['t'] == '6') {
            req.response.write(
              jsonEncode(<String, dynamic>{
                'page': int.tryParse(q['pg'] ?? '1') ?? 1,
                'pagecount': 3,
                'list': <Map<String, dynamic>>[
                  <String, dynamic>{
                    'vod_id': 'c1',
                    'vod_name': '年会不能停！',
                    'vod_pic': '$baseUrl/p1.jpg',
                    'vod_remarks': '1080P',
                    'vod_year': '2023',
                    'vod_play_from': '极速m3u8',
                    'vod_play_url': r'正片$https://cdn.test/nianhui.m3u8',
                  },
                ],
              }),
            );
          } else {
            req.response.write(jsonEncode(<String, dynamic>{'pagecount': 1, 'list': <dynamic>[]}));
          }
          await req.response.close();
          return;
        }

        // 2. 模拟 TVBox T4 分类直览接口
        if (path == '/t4/browse') {
          req.response.headers.contentType = ContentType.json;
          if (q['t'] == '20') {
            req.response.write(
              jsonEncode(<String, dynamic>{
                'pagecount': 2,
                'list': <Map<String, dynamic>>[
                  <String, dynamic>{
                    'vod_id': 't4_c1',
                    'vod_name': '抓娃娃',
                    'vod_pic': '$baseUrl/p2.jpg',
                    'vod_remarks': '4K',
                  },
                ],
              }),
            );
          } else {
            req.response.write(
              jsonEncode(<String, dynamic>{
                'class': <Map<String, dynamic>>[
                  <String, dynamic>{'type_id': '20', 'type_name': '喜剧电影'},
                  <String, dynamic>{'type_id': '21', 'type_name': '日韩动漫'},
                ],
                'list': <Map<String, dynamic>>[
                  <String, dynamic>{'vod_id': 'home1', 'vod_name': '最新大片'},
                ],
              }),
            );
          }
          await req.response.close();
          return;
        }

        // 3. 模拟 DRPY JS 分类页面 HTML
        if (path == '/drpy/cat/comedy/1') {
          req.response.headers.contentType = ContentType.html;
          req.response.write('''
<html><body>
  <div class="card"><a class="t" href="/v/9">飞驰人生2</a><span class="r">蓝光</span></div>
</body></html>
''');
          await req.response.close();
          return;
        }

        // 4. 模拟失效源 502
        if (path == '/broken/api') {
          req.response.statusCode = 502;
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

    test('CMS、T4、DRPY JS 均支持原生分类直览，且 SourceBrowserService 跨源语义聚合「电影+喜剧」', () async {
      HttpOverrides.global = null;
      final dio = DioFactory.create();

      final cms = CmsJsonPluginEngine(
        manifest: PluginManifest(
          id: 'cms_ok',
          name: '测试CMS',
          version: '1.0',
          apiLevel: 1,
          engine: PluginEngineType.cmsJson,
          baseUrl: '$baseUrl/cms/api',
        ),
        dio: dio,
      );

      final t4 = TvBoxT4PluginEngine(
        manifest: PluginManifest(
          id: 't4_ok',
          name: '测试T4',
          version: '1.0',
          apiLevel: 1,
          engine: PluginEngineType.tvboxT4,
          baseUrl: '$baseUrl/t4/browse',
        ),
        dio: dio,
      );

      final drpy = JsRulePluginEngine(
        manifest: PluginManifest.fromJsScript(
          script: '''
var rule = {
  title: '测试DRPY分类',
  host: '$baseUrl',
  class_name: '喜剧电影&科幻电影',
  class_url: 'comedy&scifi',
  url: '/drpy/cat/fyclass/fypage',
  '一级': '.card;.t&&Text;;.r&&Text;.t&&href'
};
''',
        ),
        dio: dio,
      );

      final service = SourceBrowserService();
      final res = await service.browseGroup(
        providers: <BrowsableMediaProvider>[cms, t4, drpy],
        category: SourceSemanticCategory.movie,
        tag: SourceSemanticTag.comedy,
      );

      expect(res.activeSourceCount, 3);
      expect(res.entries.map((e) => e.mediaItem.title), containsAll(<String>['年会不能停！', '抓娃娃', '飞驰人生2']));
      // CMS 条目自带 routes，点进详情页可直接秒出选集
      final cmsEntry = res.entries.firstWhere((e) => e.mediaItem.title == '年会不能停！');
      expect(cmsEntry.match.routes.isNotEmpty, isTrue);
    });

    test('PluginHealthChecker 准确识别可用源与失效源并按健康度和延迟排序', () async {
      final previousOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = previousOverrides);
      final dio = DioFactory.create();
      const checker = PluginHealthChecker();

      final reports = await checker.checkBatch(
        <PluginManifest>[
          PluginManifest(
            id: 'broken_cms',
            name: '失效源',
            version: '1.0',
            apiLevel: 1,
            engine: PluginEngineType.cmsJson,
            baseUrl: '$baseUrl/broken/api',
          ),
          PluginManifest(
            id: 'healthy_cms',
            name: '健康CMS源',
            version: '1.0',
            apiLevel: 1,
            engine: PluginEngineType.cmsJson,
            baseUrl: '$baseUrl/cms/api',
          ),
        ],
        dio: dio,
      );

      expect(reports.first.pluginId, 'healthy_cms');
      expect(reports.first.status, PluginHealthStatus.healthy);
      expect(reports.last.pluginId, 'broken_cms');
      expect(reports.last.status, PluginHealthStatus.error);
    });

    testWidgets('PluginsPage 支持给源打分组标签、按组筛选、批量测活并一键禁用失效源', (tester) async {
      final db = await AppDatabase.openInMemory();
      addTearDown(db.close);

      final storage = InMemoryPluginStorageService(<PluginManifest>[
        const PluginManifest(
          id: 'good_src',
          name: '优质影院',
          version: '1.0',
          apiLevel: 1,
          engine: PluginEngineType.cmsJson,
          baseUrl: 'https://good.test',
        ),
        const PluginManifest(
          id: 'bad_src',
          name: '超时坏源',
          version: '1.0',
          apiLevel: 1,
          engine: PluginEngineType.cmsJson,
          baseUrl: 'https://bad.test',
        ),
      ]);

      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            pluginStorageServiceProvider.overrideWith((_) async => storage),
            pluginHealthCheckerProvider.overrideWithValue(_FakeHealthChecker()),
          ],
          child: const MaterialApp(home: PluginsPage()),
        ),
      );
      await tester.pumpAndSettle();

      // 1. 给「优质影院」设置分组「主力影视」
      await tester.tap(find.byTooltip('设置分组').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('主力影视'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('save_plugin_groups_button')));
      await tester.pumpAndSettle();

      expect(find.text('主力影视 (1)'), findsOneWidget);

      // 2. 点击「一键批量测活」并一键禁用失效源
      await tester.tap(find.byKey(const Key('batch_health_check_button')));
      await tester.pumpAndSettle();

      expect(find.textContaining('可用 1 条'), findsOneWidget);
      expect(find.byKey(const Key('disable_failed_sources_button')), findsOneWidget);

      await tester.tap(find.byKey(const Key('disable_failed_sources_button')));
      await tester.pumpAndSettle();

      final loaded = await storage.loadAll();
      expect(loaded.firstWhere((e) => e.id == 'good_src').enabled, isTrue);
      expect(loaded.firstWhere((e) => e.id == 'bad_src').enabled, isFalse);
      expect(loaded.firstWhere((e) => e.id == 'good_src').groups, contains('主力影视'));
    });

    testWidgets('DiscoverPage 顶部可切换至「片源直览」并按分组/单源原生分类浏览片单', (tester) async {
      final db = await AppDatabase.openInMemory();
      addTearDown(db.close);

      final fakeProvider = _FakeBrowsableProvider(
        id: 'src_alpha',
        name: '阿尔法影院',
        categories: const <ProviderCategory>[
          ProviderCategory(id: '', name: '最新更新'),
          ProviderCategory(id: 'c_comedy', name: '喜剧片'),
        ],
        itemsByCat: const <String, List<ProviderMediaMatch>>{
          '': <ProviderMediaMatch>[
            ProviderMediaMatch(
              providerId: 'src_alpha',
              providerName: '阿尔法影院',
              providerKind: ProviderKind.plugin,
              itemId: 'a1',
              title: '最新直览影片',
            ),
          ],
          'c_comedy': <ProviderMediaMatch>[
            ProviderMediaMatch(
              providerId: 'src_alpha',
              providerName: '阿尔法影院',
              providerKind: ProviderKind.plugin,
              itemId: 'a2',
              title: '喜剧专场影片',
            ),
          ],
        },
      );

      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            browsableSourcesProvider.overrideWithValue(<BrowsableSourceInfo>[
              BrowsableSourceInfo(provider: fakeProvider, groups: const <String>['主力影视']),
            ]),
            pluginGroupNamesProvider.overrideWithValue(const <String>['主力影视']),
          ],
          child: const MaterialApp(home: DiscoverPage()),
        ),
      );
      await tester.pumpAndSettle();

      // 切换至「片源直览」
      await tester.tap(find.text('片源直览'));
      await tester.pumpAndSettle();

      expect(find.text('最新直览影片'), findsWidgets);
      expect(find.text('主力影视 (1)'), findsOneWidget);

      // 点击单个源进入单源原生分类视角并切换「喜剧片」
      await tester.tap(find.text('阿尔法影院').first);
      await tester.pumpAndSettle();
      expect(find.text('喜剧片'), findsOneWidget);

      await tester.tap(find.text('喜剧片'));
      await tester.pumpAndSettle();
      expect(find.text('喜剧专场影片'), findsWidgets);
    });
  });
}
