import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:luminaplay/app/app.dart';
import 'package:luminaplay/core/models/media_models.dart';
import 'package:luminaplay/core/network/dio_factory.dart';
import 'package:luminaplay/core/providers/storage_providers.dart';
import 'package:luminaplay/core/storage/app_database.dart';
import 'package:luminaplay/features/catalog/data/aggregated_catalog_repository.dart';
import 'package:luminaplay/features/catalog/data/bangumi_metadata_provider.dart';
import 'package:luminaplay/features/catalog/data/metadata_provider.dart';
import 'package:luminaplay/features/catalog/data/tmdb_metadata_provider.dart';
import 'package:luminaplay/features/catalog/presentation/discover_page.dart';
import 'package:luminaplay/features/catalog/providers/catalog_providers.dart';
import 'package:luminaplay/features/detail/domain/match_relevance_filter.dart';
import 'package:luminaplay/features/detail/presentation/media_detail_page.dart';
import 'package:luminaplay/features/history/data/history_repository.dart';
import 'package:luminaplay/features/history/presentation/library_page.dart';
import 'package:luminaplay/features/player/domain/playback_session.dart';
import 'package:luminaplay/features/plugins/data/github_repo_importer.dart';
import 'package:luminaplay/features/plugins/data/plugin_storage_service.dart';
import 'package:luminaplay/features/plugins/data/plugin_update_manager.dart';
import 'package:luminaplay/features/plugins/domain/media_provider.dart';
import 'package:luminaplay/features/plugins/domain/plugin_models.dart';
import 'package:luminaplay/features/plugins/engines/webview_media_sniffer.dart';
import 'package:luminaplay/features/plugins/engines/xpath_engine.dart';
import 'package:luminaplay/features/plugins/presentation/plugins_page.dart';
import 'package:luminaplay/features/plugins/providers/plugin_providers.dart';

class _PaginatedFakeRepo extends AggregatedCatalogRepository {
  _PaginatedFakeRepo()
      : super(
          tmdbProvider: TmdbMetadataProvider(
            dio: DioFactory.create(),
            apiKey: 'fake',
            apiBase: 'http://127.0.0.1:1',
            imageBase: '',
            backdropBase: '',
          ),
          bangumiProvider: BangumiMetadataProvider(
            dio: DioFactory.create(),
            apiBase: 'http://127.0.0.1:1',
          ),
        );

  @override
  Future<CatalogPageResult> discover(CatalogFilter filter) async {
    if (filter.page == 1) {
      return const CatalogPageResult(
        page: 1,
        hasMore: true,
        items: <MediaItem>[
          MediaItem(
            uid: 'tmdb:movie:1',
            category: MediaCategory.movie,
            title: '第一页电影A',
            year: '2025',
            rating: 8.5,
            metadataSource: 'TMDB',
          ),
        ],
      );
    }
    return const CatalogPageResult(
      page: 2,
      hasMore: false,
      items: <MediaItem>[
        MediaItem(
          uid: 'tmdb:movie:2',
          category: MediaCategory.movie,
          title: '第二页电影B',
          year: '2026',
          rating: 9.0,
          metadataSource: 'TMDB',
        ),
      ],
    );
  }

  @override
  Future<MediaItem> enrichDetail(MediaItem item) async {
    if (item.uid == 'bgm:555') {
      return item.copyWith(
        overview: '补全后的完整中文简介',
        totalEpisodes: 24,
        genres: const <String>['动画', '奇幻'],
      );
    }
    return item;
  }
}

class _LazyDetailProvider implements MediaProvider {
  _LazyDetailProvider({required this.id, required this.name});

  @override
  final String id;
  @override
  final String name;
  @override
  ProviderKind get kind => ProviderKind.plugin;
  @override
  int get priority => 100;

  String lastSearchedKeyword = '';

  @override
  Future<List<ProviderMediaMatch>> search(String keyword) async {
    lastSearchedKeyword = keyword;
    if (keyword == 'Frieren') {
      return <ProviderMediaMatch>[
        ProviderMediaMatch(
          providerId: id,
          providerName: name,
          providerKind: ProviderKind.plugin,
          itemId: 'item_frieren_exact',
          title: 'Frieren',
          remarks: '全28集',
        ),
      ];
    }
    return <ProviderMediaMatch>[
      ProviderMediaMatch(
        providerId: id,
        providerName: name,
        providerKind: ProviderKind.plugin,
        itemId: 'item_fuzzy',
        title: '$keyword 剧场版',
      ),
      ProviderMediaMatch(
        providerId: id,
        providerName: name,
        providerKind: ProviderKind.plugin,
        itemId: 'item_exact',
        title: keyword,
      ),
    ];
  }

  @override
  Future<ProviderMediaMatch> getDetail(ProviderMediaMatch baseMatch) async {
    return ProviderMediaMatch(
      providerId: baseMatch.providerId,
      providerName: baseMatch.providerName,
      providerKind: baseMatch.providerKind,
      itemId: baseMatch.itemId,
      title: baseMatch.title,
      remarks: baseMatch.remarks,
      routes: const <PlayRoute>[
        PlayRoute(
          name: '懒加载线路',
          episodes: <EpisodeItem>[
            EpisodeItem(index: 1, id: 'lazy_1', title: '第1集', playUrl: 'https://x.test/1.m3u8'),
            EpisodeItem(index: 2, id: 'lazy_2', title: '第2集', playUrl: 'https://x.test/2.m3u8'),
          ],
        ),
      ],
    );
  }

  @override
  Future<PlayStream> resolvePlayStream(
    EpisodeItem episode, {
    ProviderMediaMatch? match,
  }) async {
    return PlayStream(url: episode.playUrl, title: episode.title);
  }
}

class _FakeSniffer implements MediaStreamSniffer {
  _FakeSniffer(this.result);
  final PlayStream? result;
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
  late HttpServer server;
  late String baseUrl;

  setUpAll(() async {
    HttpOverrides.global = null;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    baseUrl = 'http://${server.address.address}:${server.port}';

    server.listen((HttpRequest req) async {
      req.response.headers.contentType = ContentType.json;
      if (req.uri.path == '/bgm/v0/search/subjects') {
        req.response.write(jsonEncode(<String, dynamic>{
          'data': <Map<String, dynamic>>[
            <String, dynamic>{
              'id': 9001,
              'type': 6, // 三次元真人剧
              'name': 'Three-Body',
              'name_cn': '三体',
              'date': '2023-01-15',
              'score': 8.2,
              'total_episodes': 30,
              'meta_tags': <String>['科幻', '国产剧'],
              'summary': '纳米学家汪淼卷入三体文明危机',
            },
          ],
        }));
      } else if (req.uri.path == '/bgm/v0/subjects/555') {
        req.response.write(jsonEncode(<String, dynamic>{
          'id': 555,
          'type': 2,
          'name': 'Sousou no Frieren',
          'name_cn': '葬送的芙莉莲',
          'date': '2023-09-29',
          'rating': <String, dynamic>{'score': 8.9},
          'total_episodes': 28,
          'meta_tags': <String>['奇幻', '治愈'],
          'summary': '魔法使芙莉莲踏上理解人类之心的旅程',
        }));
      }
      // 模拟 Kazumi 风格 GitHub 仓库（Raw index.json 顶层数组 + 各 .json 文件）
      else if (req.uri.path == '/raw/DemoOwner/KazumiLike/main/index.json') {
        req.response.write(jsonEncode(<Map<String, dynamic>>[
          <String, dynamic>{'name': 'AnimeOne', 'version': '1.2', 'api': '5'},
          <String, dynamic>{'name': '樱花测试', 'version': '1.0', 'api': '5'},
        ]));
      } else if (req.uri.path == '/raw/DemoOwner/KazumiLike/main/AnimeOne.json') {
        req.response.write(jsonEncode(<String, dynamic>{
          'api': '5',
          'type': 'anime',
          'name': 'AnimeOne',
          'version': '1.2',
          'baseURL': 'https://example.com',
          'searchURL': 'https://example.com/s?wd=@keyword',
          'searchList': '//div',
          'searchName': './/a/text()',
          'searchResult': './/a/@href',
        }));
      } else if (Uri.decodeComponent(req.uri.path) == '/raw/DemoOwner/KazumiLike/main/樱花测试.json') {
        req.response.write(jsonEncode(<String, dynamic>{
          'api': '5',
          'type': 'anime',
          'name': '樱花测试',
          'version': '1.0',
          'baseURL': 'https://example.org',
          'searchURL': 'https://example.org/s?wd=@keyword',
          'searchList': '//li',
          'searchName': './/h3/text()',
          'searchResult': './/a/@href',
        }));
      }
      // 模拟无 index.json 的 GitHub 仓库（Contents API 扫描）
      else if (req.uri.path == '/api/repos/DemoOwner/NoIndexRepo/contents/rules') {
        req.response.write(jsonEncode(<Map<String, dynamic>>[
          <String, dynamic>{
            'name': 'package.json',
            'type': 'file',
            'download_url': '$baseUrl/should-ignore.json',
          },
          <String, dynamic>{
            'name': 'demo_cms.json',
            'type': 'file',
            'download_url': '$baseUrl/raw/DemoOwner/KazumiLike/main/AnimeOne.json',
          },
        ]));
      } else {
        req.response.statusCode = 404;
        req.response.write('{}');
      }
      await req.response.close();
    });
  });

  tearDownAll(() async {
    await server.close(force: true);
  });

  group('第2-3轮强化与回归测试', () {
    test('AppScrollBehavior 开启 Windows 鼠标拖拽横滑支持', () {
      const behavior = AppScrollBehavior();
      expect(behavior.dragDevices.contains(PointerDeviceKind.mouse), isTrue);
      expect(behavior.dragDevices.contains(PointerDeviceKind.touch), isTrue);
    });

    test('Bangumi 适配器支持三次元真人剧检索与按 ID 补全完整简介/总集数', () async {
      final bgm = BangumiMetadataProvider(dio: DioFactory.create(), apiBase: '$baseUrl/bgm');
      final tvResults = await bgm.search('三体', category: MediaCategory.tv);
      expect(tvResults.length, 1);
      expect(tvResults.first.category, MediaCategory.tv);
      expect(tvResults.first.totalEpisodes, 30);
      expect(tvResults.first.genres, contains('科幻'));

      final detailed = await bgm.fetchSubjectDetail(555);
      expect(detailed, isNotNull);
      expect(detailed!.overview, contains('魔法使芙莉莲'));
      expect(detailed.totalEpisodes, 28);
      expect(detailed.rating, 8.9);
    });

    test('PlaybackSessionCoordinator 支持播放内懒加载补全备用源后无缝换源对齐', () async {
      const matchA = ProviderMediaMatch(
        providerId: 'p_a',
        providerName: '源A',
        providerKind: ProviderKind.plugin,
        itemId: 'a1',
        title: '测试剧',
        routes: <PlayRoute>[
          PlayRoute(
            name: '线路1',
            episodes: <EpisodeItem>[
              EpisodeItem(index: 1, id: 'a_ep1', title: '第1集'),
              EpisodeItem(index: 2, id: 'a_ep2', title: '第2集'),
            ],
          ),
        ],
      );
      const matchBUnloaded = ProviderMediaMatch(
        providerId: 'p_b',
        providerName: 'XPath备用源',
        providerKind: ProviderKind.plugin,
        itemId: 'b1',
        title: '测试剧',
      );
      const matchBLoaded = ProviderMediaMatch(
        providerId: 'p_b',
        providerName: 'XPath备用源',
        providerKind: ProviderKind.plugin,
        itemId: 'b1',
        title: '测试剧',
        routes: <PlayRoute>[
          PlayRoute(
            name: '线路X',
            episodes: <EpisodeItem>[
              EpisodeItem(index: 1, id: 'b_ep1', title: '第1集'),
              EpisodeItem(index: 2, id: 'b_ep2', title: '第2集'),
            ],
          ),
        ],
      );

      final session = PlaybackSessionCoordinator(
        media: const MediaItem(uid: 'm:1', category: MediaCategory.tv, title: '测试剧'),
        allMatches: const <ProviderMediaMatch>[matchA, matchBUnloaded],
        currentMatch: matchA,
        currentRoute: matchA.routes.first,
        currentEpisode: matchA.routes.first.episodes[1],
        initialPositionMs: 95000,
        onSaveHistory: (_) async {},
      );

      // 模拟播放内点击未加载线路的 XPath 备用源 -> 先 replaceMatch -> 再 switchSource
      session.replaceMatch(matchBLoaded);
      final target = await session.switchSource(matchBLoaded);
      expect(target, isNotNull);
      expect(target!.match.providerId, 'p_b');
      expect(target.episode.id, 'b_ep2');
      expect(target.startPositionMs, 95000);
      expect(session.allMatches.last.routes.isNotEmpty, isTrue);
    });

    testWidgets('DiscoverPage 点击「加载更多」正确追加下一页影视卡片', (tester) async {
      final db = await AppDatabase.openInMemory();
      addTearDown(db.close);

      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            catalogRepositoryProvider.overrideWithValue(_PaginatedFakeRepo()),
          ],
          child: const MaterialApp(home: DiscoverPage()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('第一页电影A'), findsWidgets);
      expect(find.byKey(const Key('discover_load_more_button')), findsOneWidget);

      await tester.tap(find.byKey(const Key('discover_load_more_button')));
      await tester.pumpAndSettle();

      expect(find.text('第一页电影A'), findsWidgets);
      expect(find.text('第二页电影B'), findsWidgets);
    });

    testWidgets('MediaDetailPage 自动补全 Bangumi 简介、精确匹配排序优先，且支持改词重搜', (tester) async {
      final db = await AppDatabase.openInMemory();
      addTearDown(db.close);
      final lazyProvider = _LazyDetailProvider(id: 'xp1', name: 'XPath测试源');

      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            catalogRepositoryProvider.overrideWithValue(_PaginatedFakeRepo()),
            activeMediaProvidersProvider.overrideWithValue(<MediaProvider>[lazyProvider]),
          ],
          child: const MaterialApp(
            home: MediaDetailPage(
              media: MediaItem(
                uid: 'bgm:555',
                category: MediaCategory.anime,
                title: '葬送的芙莉莲',
                originalTitle: 'Frieren',
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. 自动补全简介与总集数
      expect(find.text('补全后的完整中文简介'), findsOneWidget);
      expect(find.text('共 24 集'), findsOneWidget);

      // 2. 精确片名匹配应排在剧场版前并自动懒加载出分集
      expect(find.text('懒加载线路 (2)'), findsOneWidget);
      expect(find.text('第1集'), findsOneWidget);

      // 3. 点击「改词重搜」使用原名重新搜索
      await tester.tap(find.byKey(const Key('custom_keyword_research_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('使用原名：Frieren'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('重新搜索'));
      await tester.pumpAndSettle();

      expect(lazyProvider.lastSearchedKeyword, 'Frieren');
      expect(find.textContaining('当前搜索词：Frieren'), findsOneWidget);
    });

    testWidgets('PluginsPage 导入规则弹窗关闭无控制器报错，并实时展示规则与打开自测弹窗', (tester) async {
      final db = await AppDatabase.openInMemory();
      addTearDown(db.close);

      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            pluginStorageServiceProvider.overrideWith(
              (_) async => InMemoryPluginStorageService(),
            ),
          ],
          child: const MaterialApp(home: PluginsPage()),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('粘贴导入 JSON 规则'));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byType(TextField),
        jsonEncode(<String, dynamic>{
          'id': 'ui_imported_cms',
          'name': '界面导入CMS源',
          'version': '1.0.0',
          'apiLevel': 1,
          'engine': 'cms_json',
          'baseUrl': 'https://example.com/api',
        }),
      );
      await tester.tap(find.text('确认导入'));
      await tester.pumpAndSettle();

      expect(find.text('界面导入CMS源'), findsOneWidget);

      await tester.tap(find.byTooltip('实时自测规则'));
      await tester.pumpAndSettle();
      expect(find.text('规则自测 · 界面导入CMS源'), findsOneWidget);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
    });

    testWidgets('LibraryPage 添加网盘挂载弹窗保存关闭无控制器报错并落盘展示', (tester) async {
      final db = await AppDatabase.openInMemory();
      addTearDown(db.close);

      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
          ],
          child: const MaterialApp(home: LibraryPage()),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('网盘挂载'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('add_cloud_mount_button')));
      await tester.pumpAndSettle();

      final fields = find.byType(TextField);
      await tester.enterText(fields.at(0), '夸克AList主力盘');
      await tester.enterText(fields.at(1), 'http://192.168.1.9:5244');
      await tester.tap(find.text('保存挂载'));
      await tester.pumpAndSettle();

      expect(find.textContaining('夸克AList主力盘'), findsOneWidget);
    });

    test('GitHub /blob/ 与仓库链接自动转 Raw、单规则文件自动包装、WebView 嗅探器兜底回退', () async {
      expect(
        PluginUpdateManager.normalizeRemoteUrl(
          'https://github.com/DemoOwner/DemoRules/blob/main/Sample.json',
        ),
        'https://raw.githubusercontent.com/DemoOwner/DemoRules/main/Sample.json',
      );
      expect(
        PluginUpdateManager.normalizeRemoteUrl('https://github.com/DemoOwner/DemoRules'),
        'https://raw.githubusercontent.com/DemoOwner/DemoRules/main/index.json',
      );

      // 单条 Kazumi 规则对象自动包装成 1 条目商店
      final singleIndex = RemotePluginIndex.fromDynamic(<String, dynamic>{
        'name': '单条测试规则',
        'version': '1.0',
        'baseURL': 'https://example.com',
        'searchURL': 'https://example.com/s?wd=@keyword',
        'searchList': '//div',
      });
      expect(singleIndex.plugins.length, 1);
      expect(singleIndex.plugins.first.inlineManifest, isNotNull);

      // MediaUrlMatcher 精准过滤静态资源并识别包装页内嵌直链
      expect(MediaUrlMatcher.isCandidateMediaUrl('https://cdn.test/v/master.m3u8?k=1'), isTrue);
      expect(MediaUrlMatcher.isCandidateMediaUrl('https://cdn.test/app.js'), isFalse);
      expect(
        MediaUrlMatcher.isCandidateMediaUrl(
          'https://site.test/player.html?url=https://cdn.test/a.m3u8',
        ),
        isFalse,
      );
      expect(
        MediaUrlMatcher.extractEmbeddedMediaUrl(
          'https://site.test/player.html?url=https%3A%2F%2Fcdn.test%2Fa.m3u8',
        ),
        'https://cdn.test/a.m3u8',
      );

      // 当纯 HTTP 无法从播放页提取流时，XPathPluginEngine 自动回退到 MediaStreamSniffer
      final sniffer = _FakeSniffer(
        const PlayStream(
          url: 'https://sniffed.test/video.m3u8',
          headers: <String, String>{'Referer': 'https://example.com/'},
        ),
      );
      final xpathEngine = XPathPluginEngine(
        manifest: const PluginManifest(
          id: 'xp_js_only',
          name: 'JS动态源',
          version: '1.0.0',
          apiLevel: 1,
          engine: PluginEngineType.xpath,
          baseUrl: 'https://example.com',
        ),
        dio: DioFactory.create(),
        sniffer: sniffer,
      );
      final stream = await xpathEngine.resolvePlayStream(
        EpisodeItem(index: 1, id: '$baseUrl/nonexistent-js-play', title: '第1集'),
      );
      expect(stream.url, 'https://sniffed.test/video.m3u8');
      expect(sniffer.lastPageUrl, '$baseUrl/nonexistent-js-play');
    });

    testWidgets('在 GoRouter 嵌套分支内点击「浏览商店」拉取失败时正常提示并可关闭，绝不黑屏卡死', (tester) async {
      final db = await AppDatabase.openInMemory();
      addTearDown(db.close);
      await SubscriptionRepository(db).upsert(
        PluginSubscription(
          id: 'bad_sub',
          name: '失效测试仓库',
          indexUrl: '$baseUrl/404-not-found.json',
        ),
      );

      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            catalogRepositoryProvider.overrideWithValue(_PaginatedFakeRepo()),
            pluginStorageServiceProvider.overrideWith(
              (_) async => InMemoryPluginStorageService(),
            ),
          ],
          child: const LuminaPlayApp(enableStartupAutoUpdate: false),
        ),
      );
      await tester.pumpAndSettle();

      // 切到「插件 -> 远程订阅仓库」点击「浏览商店」
      await tester.tap(find.text('插件'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('远程订阅仓库'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('浏览商店'));
      await tester.pumpAndSettle();

      // 应正常展示弹窗内报错提示与关闭按钮，点击关闭后安全返回插件页不黑屏
      expect(find.textContaining('读取远程规则失败'), findsOneWidget);
      await tester.tap(find.byKey(const Key('close_repo_store_button')));
      await tester.pumpAndSettle();

      expect(find.text('失效测试仓库'), findsOneWidget);
      expect(find.text('浏览商店'), findsOneWidget);
    });

    test('GitHubRepoRuleImporter 双通道：自动探测 Kazumi 仓库 index.json 及无索引回退 Contents API', () async {
      final importer = GitHubRepoRuleImporter(
        rawHostBase: '$baseUrl/raw',
        apiHostBase: '$baseUrl/api',
      );
      final dio = DioFactory.create();

      // 1. 通道一：直接传 GitHub 仓库主页 URL -> 自动拉取 main/index.json（含中文文件名）并批量导入
      final progressEvents = <GitHubImportProgress>[];
      final res1 = await importer.importFromUrl(
        dio: dio,
        repoUrl: 'https://github.com/DemoOwner/KazumiLike',
        onProgress: progressEvents.add,
      );
      expect(res1.manifests.length, 2);
      expect(res1.manifests.map((e) => e.name), containsAll(<String>['AnimeOne', '樱花测试']));
      expect(res1.manifests.every((e) => e.enabled), isTrue);
      expect(res1.resolvedIndexUrl, '$baseUrl/raw/DemoOwner/KazumiLike/main/index.json');
      expect(progressEvents.isNotEmpty, isTrue);

      // 2. 通道二：无 index.json 的子目录仓库 -> 自动回退 GitHub Contents API 并忽略 package.json
      final res2 = await importer.importFromUrl(
        dio: dio,
        repoUrl: 'https://github.com/DemoOwner/NoIndexRepo/tree/dev/rules',
        enableImported: false,
      );
      expect(res2.manifests.length, 1);
      expect(res2.manifests.first.name, 'AnimeOne');
      expect(res2.manifests.first.enabled, isFalse);
    });

    testWidgets('PluginsPage 一键导入 GitHub 仓库弹窗正常拉取、保存规则与订阅并安全关闭', (tester) async {
      final db = await AppDatabase.openInMemory();
      addTearDown(db.close);

      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            pluginStorageServiceProvider.overrideWith(
              (_) async => InMemoryPluginStorageService(),
            ),
            githubRepoImporterProvider.overrideWithValue(_FakeGitHubRepoImporter()),
          ],
          child: const MaterialApp(home: PluginsPage()),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('github_batch_import_button')));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('github_repo_url_field')),
        'https://github.com/DemoOwner/KazumiLike',
      );
      await tester.tap(find.byKey(const Key('start_github_import_button')));
      await tester.pumpAndSettle();

      expect(find.textContaining('成功导入 2 条规则'), findsOneWidget);
      await tester.tap(find.text('完成'));
      await tester.pumpAndSettle();

      expect(find.text('AnimeOne'), findsOneWidget);
      expect(find.text('樱花测试'), findsOneWidget);

      // 校验同时自动保存了远程订阅（供后续启动热更新）
      final subs = await SubscriptionRepository(db).getAll();
      expect(subs.length, 1);
      expect(subs.first.name, 'KazumiLike');
      expect(
        subs.first.indexUrl,
        'https://raw.githubusercontent.com/DemoOwner/KazumiLike/main/index.json',
      );
    });

    test('MatchRelevanceFilter 自动剔除 CSS/JS/导航栏噪声并将无关首页推荐归入弱匹配折叠', () {
      const raw = <ProviderMediaMatch>[
        ProviderMediaMatch(
          providerId: 'p1',
          providerName: '暴风资源',
          providerKind: ProviderKind.plugin,
          itemId: '1',
          title: '现在就出发 第四季',
        ),
        ProviderMediaMatch(
          providerId: 'p1',
          providerName: '暴风资源',
          providerKind: ProviderKind.plugin,
          itemId: '2',
          title: '现在就出发 第三季',
        ),
        ProviderMediaMatch(
          providerId: 'p1',
          providerName: '暴风资源',
          providerKind: ProviderKind.plugin,
          itemId: '3',
          title: '妈妈发疯了',
        ),
        ProviderMediaMatch(
          providerId: 'p2',
          providerName: '武享吧',
          providerKind: ProviderKind.plugin,
          itemId: '4',
          title: ':root { --be-hover: #0508ad; --be-bg: #606060; }',
        ),
        ProviderMediaMatch(
          providerId: 'p2',
          providerName: '武享吧',
          providerKind: ProviderKind.plugin,
          itemId: '5',
          title: '!function(){var h=new Date().getHours();localStorage.getItem("beNightMode")}',
        ),
        ProviderMediaMatch(
          providerId: 'p2',
          providerName: '武享吧',
          providerKind: ProviderKind.plugin,
          itemId: '6',
          title: '首页 公告 MMA 美国格斗赛 UFC格斗赛 PFL格斗赛 Bellator格斗赛 LFA格斗赛 亚洲格斗赛 ONE冠军赛 JCK战觉城 武林笼中对',
        ),
      ];

      final res = MatchRelevanceFilter.filterAndSort(
        rawMatches: raw,
        query: '现在就出发 第四季',
      );

      expect(res.droppedNoiseCount, 3);
      expect(res.relevantMatches.map((e) => e.title), <String>['现在就出发 第四季', '现在就出发 第三季']);
      expect(res.weakMatches.map((e) => e.title), <String>['妈妈发疯了']);

      final groups = MatchRelevanceFilter.groupByProvider(
        matches: res.relevantMatches,
        query: '现在就出发 第四季',
      );
      expect(groups.length, 1);
      expect(groups.first.providerName, '暴风资源');
      expect(groups.first.matches.length, 2);
    });

    test('TmdbMetadataProvider 正确传递国家地区、喜剧等题材类型、年代范围及全品类双接口合并', () async {
      final capturedRequests = <Uri>[];
      final mockServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => mockServer.close(force: true));
      final mockBase = 'http://127.0.0.1:${mockServer.port}';

      mockServer.listen((HttpRequest req) async {
        capturedRequests.add(req.uri);
        req.response.headers.contentType = ContentType.json;
        if (req.uri.path == '/discover/movie') {
          req.response.write(
            jsonEncode(<String, dynamic>{
              'page': 1,
              'total_pages': 3,
              'results': <Map<String, dynamic>>[
                <String, dynamic>{
                  'id': 101,
                  'title': '夏洛特烦恼',
                  'release_date': '2015-09-30',
                  'vote_average': 7.8,
                },
              ],
            }),
          );
        } else {
          req.response.write(
            jsonEncode(<String, dynamic>{
              'page': 1,
              'total_pages': 2,
              'results': <Map<String, dynamic>>[
                <String, dynamic>{
                  'id': 202,
                  'name': '武林外传',
                  'first_air_date': '2006-01-02',
                  'vote_average': 9.5,
                },
              ],
            }),
          );
        }
        await req.response.close();
      });

      final provider = TmdbMetadataProvider(
        dio: DioFactory.create(),
        apiKey: 'demo_key',
        apiBase: mockBase,
        imageBase: '$mockBase/img',
        backdropBase: '$mockBase/bg',
      );

      // 1. 「全部」品类下选中国大陆 + 喜剧 + 2010年代 -> 并发查询电影与剧集并交错合并
      final res = await provider.discover(
        const CatalogFilter(
          category: MediaCategory.all,
          region: CatalogRegion.cn,
          genre: CatalogGenre.comedy,
          year: '2010s',
        ),
      );
      expect(res.items.length, 2);
      expect(res.items.map((e) => e.title), containsAll(<String>['夏洛特烦恼', '武林外传']));
      expect(capturedRequests.length, 2);

      final movieReq = capturedRequests.firstWhere((u) => u.path == '/discover/movie');
      expect(movieReq.queryParameters['with_origin_country'], 'CN');
      expect(movieReq.queryParameters['with_genres'], '35');
      expect(movieReq.queryParameters['primary_release_date.gte'], '2010-01-01');
      expect(movieReq.queryParameters['primary_release_date.lte'], '2019-12-31');

      final tvReq = capturedRequests.firstWhere((u) => u.path == '/discover/tv');
      expect(tvReq.queryParameters['with_origin_country'], 'CN');
      expect(tvReq.queryParameters['with_genres'], '35');
      expect(tvReq.queryParameters['first_air_date.gte'], '2010-01-01');
      expect(tvReq.queryParameters['first_air_date.lte'], '2019-12-31');
    });
  });
}

class _FakeGitHubRepoImporter extends GitHubRepoRuleImporter {
  @override
  Future<GitHubImportResult> importFromUrl({
    required Dio dio,
    required String repoUrl,
    String mirrorPrefix = '',
    bool enableImported = true,
    int maxConcurrency = 5,
    GitHubImportProgressCallback? onProgress,
  }) async {
    onProgress?.call(
      const GitHubImportProgress(
        stage: '正在导入 2/2：樱花测试',
        completed: 2,
        total: 2,
        successCount: 2,
      ),
    );
    return GitHubImportResult(
      manifests: <PluginManifest>[
        PluginManifest(
          id: 'gh_anime_one',
          name: 'AnimeOne',
          version: '1.0',
          apiLevel: 1,
          engine: PluginEngineType.xpath,
          baseUrl: 'https://animeone.example',
          enabled: enableImported,
        ),
        PluginManifest(
          id: 'gh_sakura_cn',
          name: '樱花测试',
          version: '1.2',
          apiLevel: 1,
          engine: PluginEngineType.xpath,
          baseUrl: 'https://sakura.example',
          enabled: enableImported,
        ),
      ],
      resolvedIndexUrl:
          'https://raw.githubusercontent.com/DemoOwner/KazumiLike/main/index.json',
      suggestedRepoName: 'KazumiLike',
    );
  }
}
