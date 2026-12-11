import 'dart:convert';
import 'dart:io';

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
import 'package:luminaplay/features/catalog/providers/catalog_providers.dart';
import 'package:luminaplay/features/history/data/history_repository.dart';

class _InMemoryCatalogRepo extends AggregatedCatalogRepository {
  _InMemoryCatalogRepo(this._items)
      : super(
          tmdbProvider: TmdbMetadataProvider(
            dio: DioFactory.create(),
            apiKey: '',
            apiBase: 'http://127.0.0.1:1',
            imageBase: '',
            backdropBase: '',
          ),
          bangumiProvider: BangumiMetadataProvider(
            dio: DioFactory.create(),
            apiBase: 'http://127.0.0.1:1',
          ),
        );

  final List<MediaItem> _items;

  @override
  Future<CatalogPageResult> discover(CatalogFilter filter) async {
    return CatalogPageResult(
      items: _items,
      suggestConfigureTmdb: true,
    );
  }
}

void main() {
  late HttpServer mockServer;
  late String baseUrl;

  setUpAll(() async {
    // 放行本地回环 HTTP 测试服务器（避免被 TestWidgetsFlutterBinding 拦截为 400）
    HttpOverrides.global = null;
    mockServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    baseUrl = 'http://${mockServer.address.address}:${mockServer.port}';

    mockServer.listen((HttpRequest request) async {
      final path = request.uri.path;
      request.response.headers.contentType = ContentType.json;

      if (path == '/tmdb/3/discover/movie') {
        request.response.write(jsonEncode(<String, dynamic>{
          'page': 1,
          'total_pages': 3,
          'results': <Map<String, dynamic>>[
            <String, dynamic>{
              'id': 550,
              'title': '搏击俱乐部',
              'original_title': 'Fight Club',
              'release_date': '1999-10-15',
              'vote_average': 8.43,
              'poster_path': '/poster550.jpg',
              'backdrop_path': '/back550.jpg',
              'overview': '经典电影简介',
              'genre_ids': <int>[18, 53],
            },
          ],
        }));
      } else if (path == '/tmdb/3/search/multi') {
        request.response.write(jsonEncode(<String, dynamic>{
          'page': 1,
          'results': <Map<String, dynamic>>[
            <String, dynamic>{
              'id': 1399,
              'media_type': 'tv',
              'name': '权力的游戏',
              'first_air_date': '2011-04-17',
              'vote_average': 8.4,
              'poster_path': '/got.jpg',
              'genre_ids': <int>[18, 10765],
            },
          ],
        }));
      } else if (path == '/bgm/calendar') {
        request.response.write(jsonEncode(<Map<String, dynamic>>[
          <String, dynamic>{
            'weekday': <String, dynamic>{'cn': '星期五'},
            'items': <Map<String, dynamic>>[
              <String, dynamic>{
                'id': 400602,
                'name': '葬送のフリーレン',
                'name_cn': '葬送的芙莉莲',
                'air_date': '2023-09-29',
                'rating': <String, dynamic>{'score': 9.1},
                'images': <String, dynamic>{'large': ''},
              },
            ],
          },
        ]));
      } else if (path == '/bgm/v0/search/subjects') {
        request.response.write(jsonEncode(<String, dynamic>{
          'data': <Map<String, dynamic>>[
            <String, dynamic>{
              'id': 400602,
              'name': '葬送のフリーレン',
              'name_cn': '葬送的芙莉莲',
              'date': '2023-09-29',
              'score': 9.1,
              'summary': '勇者一行打倒魔王之后的故事',
            },
          ],
        }));
      } else {
        request.response.statusCode = 404;
        request.response.write('{}');
      }
      await request.response.close();
    });
  });

  tearDownAll(() async {
    await mockServer.close(force: true);
  });

  group('阶段五：元数据聚合中心与发现页测试', () {
    test('TMDB 反代地址解析与筛选、Bangumi 每日放送与检索、无 Key 自动降级', () async {
      final dio = DioFactory.create();

      // 1. 已配置 TMDB API Key + 自定义图片反代
      final tmdb = TmdbMetadataProvider(
        dio: dio,
        apiKey: 'demo_key',
        apiBase: '$baseUrl/tmdb/3',
        imageBase: 'https://img-mirror.example.com/w500',
        backdropBase: 'https://img-mirror.example.com/w1280',
      );
      final bgm = BangumiMetadataProvider(dio: dio, apiBase: '$baseUrl/bgm');
      final repo = AggregatedCatalogRepository(tmdbProvider: tmdb, bangumiProvider: bgm);

      final movies = await repo.discover(const CatalogFilter(category: MediaCategory.movie));
      expect(movies.items.length, 1);
      expect(movies.items.first.uid, 'tmdb:movie:550');
      expect(movies.items.first.title, '搏击俱乐部');
      expect(movies.items.first.posterUrl, 'https://img-mirror.example.com/w500/poster550.jpg');
      expect(movies.hasMore, isTrue);

      final searchRes = await repo.search('权力');
      expect(searchRes.any((m) => m.title == '权力的游戏'), isTrue);
      expect(searchRes.any((m) => m.title == '葬送的芙莉莲'), isTrue);

      // 2. 未配置 TMDB Key -> 全部/动漫自动降级 Bangumi 并提示可配置 TMDB
      final emptyTmdb = TmdbMetadataProvider(
        dio: dio,
        apiKey: '',
        apiBase: '$baseUrl/tmdb/3',
        imageBase: '',
        backdropBase: '',
      );
      final fallbackRepo = AggregatedCatalogRepository(
        tmdbProvider: emptyTmdb,
        bangumiProvider: bgm,
      );
      final fallbackFeed = await fallbackRepo.discover(
        const CatalogFilter(category: MediaCategory.all),
      );
      expect(fallbackFeed.suggestConfigureTmdb, isTrue);
      expect(fallbackFeed.items.any((e) => e.title == '葬送的芙莉莲'), isTrue);
      expect(fallbackFeed.items.any((e) => e.uid == 'open:bbb'), isTrue);
    });

    testWidgets('发现页正确展示「继续观看」横栏与聚合海报卡片', (tester) async {
      final db = await AppDatabase.openInMemory();
      addTearDown(db.close);

      await HistoryRepository(db).upsertHistory(
        const WatchHistoryEntry(
          mediaUid: 'tmdb:tv:100',
          mediaType: MediaCategory.tv,
          mediaTitle: '三体',
          providerId: 'cms_demo',
          providerName: '测试影视源',
          providerItemId: 'vod_1',
          routeName: '线路1',
          episodeIndex: 4,
          episodeId: 'ep_4',
          episodeTitle: '第04集',
          positionMs: 600000,
          durationMs: 2400000,
          updatedAt: 999999,
        ),
      );

      final mockRepo = _InMemoryCatalogRepo(
        const <MediaItem>[
          MediaItem(
            uid: 'bgm:400602',
            category: MediaCategory.anime,
            title: '葬送的芙莉莲',
            year: '2023',
            rating: 9.1,
            metadataSource: 'Bangumi',
          ),
        ],
      );

      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            catalogRepositoryProvider.overrideWithValue(mockRepo),
          ],
          child: const LuminaPlayApp(),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('继续观看'), findsOneWidget);
      expect(find.text('三体'), findsOneWidget);
      expect(find.textContaining('测试影视源 · 第04集'), findsOneWidget);
      expect(find.text('葬送的芙莉莲'), findsWidgets);
    });
  });
}
