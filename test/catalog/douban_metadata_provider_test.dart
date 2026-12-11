import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:luminaplay/core/models/media_models.dart';
import 'package:luminaplay/core/network/dio_factory.dart';
import 'package:luminaplay/core/network/image_headers.dart';
import 'package:luminaplay/features/catalog/data/aggregated_catalog_repository.dart';
import 'package:luminaplay/features/catalog/data/bangumi_metadata_provider.dart';
import 'package:luminaplay/features/catalog/data/douban_metadata_provider.dart';
import 'package:luminaplay/features/catalog/data/metadata_provider.dart';
import 'package:luminaplay/features/catalog/data/tmdb_metadata_provider.dart';

void main() {
  group('DoubanMetadataProvider 与国内直连降级回归测试', () {
    test('buildSearchSubjectsQuery 正确映射品类、地区、类型、年代与排序参数', () {
      final query = DoubanMetadataProvider.buildSearchSubjectsQuery(
        const CatalogFilter(
          category: MediaCategory.movie,
          region: CatalogRegion.cn,
          genre: CatalogGenre.comedy,
          year: '2010s',
          sortBy: CatalogSortBy.topRated,
          page: 2,
        ),
        start: 20,
        limit: 20,
      );

      expect(query['sort'], 'S');
      expect(query['tags'], '电影,喜剧');
      expect(query['countries'], '中国大陆');
      expect(query['year_range'], '2010,2019');
      expect(query['start'], 20);
      expect(query['limit'], 20);

      final classicQuery = DoubanMetadataProvider.buildSearchSubjectsQuery(
        const CatalogFilter(
          category: MediaCategory.all,
          year: 'classic',
          sortBy: CatalogSortBy.newest,
        ),
      );
      expect(classicQuery['sort'], 'R');
      expect(classicQuery['tags'], '');
      expect(classicQuery['year_range'], '1900,2009');
      expect(classicQuery.containsKey('countries'), isFalse);
    });

    test('ImageHeaders.forUrl 仅为豆瓣图片域名附加防盗链 Referer', () {
      final doubanHeaders = ImageHeaders.forUrl(
        'https://img2.doubanio.com/view/photo/s_ratio_poster/public/p2937582871.jpg',
      );
      expect(doubanHeaders, isNotNull);
      expect(doubanHeaders!['Referer'], 'https://movie.douban.com/');
      expect(doubanHeaders['User-Agent'], isNotEmpty);

      expect(
        ImageHeaders.forUrl('https://image.tmdb.org/t/p/w500/abc.jpg'),
        isNull,
      );
      expect(ImageHeaders.forUrl(''), isNull);
    });

    test('formatNetworkError 将 DioException 转化为简洁中文提示', () {
      final timeoutErr = DioException(
        requestOptions: RequestOptions(path: 'https://api.themoviedb.org/3/trending/all/week'),
        type: DioExceptionType.connectionTimeout,
      );
      expect(
        AggregatedCatalogRepository.formatNetworkError(timeoutErr),
        contains('连接超时'),
      );

      final resetErr = DioException(
        requestOptions: RequestOptions(path: 'https://api.bgm.tv/calendar'),
        type: DioExceptionType.connectionError,
        message: 'Connection reset by peer',
      );
      expect(
        AggregatedCatalogRepository.formatNetworkError(resetErr),
        contains('连接被网络重置'),
      );
    });

    test('DoubanMetadataProvider 解析榜单/搜索与主接口异常自动回退移动热榜', () async {
      var failPrimary = false;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((request) async {
        final path = request.uri.path;
        request.response.headers.contentType = ContentType.json;

        if (path == '/j/new_search_subjects') {
          if (failPrimary) {
            request.response.statusCode = 500;
            request.response.write('{"msg":"rate limit"}');
            await request.response.close();
            return;
          }
          request.response.write(
            jsonEncode(<String, dynamic>{
              'data': <Map<String, dynamic>>[
                <String, dynamic>{
                  'id': '34780991',
                  'title': '哪吒之魔童闹海',
                  'rate': '8.4',
                  'cover': 'http://img2.doubanio.com/view/photo/s_ratio_poster/public/p1.jpg',
                  'directors': <String>['饺子'],
                  'casts': <String>['吕艳婷', '囧森瑟夫'],
                },
              ],
            }),
          );
          await request.response.close();
          return;
        }

        if (path == '/rexxar/api/v2/subject/recent_hot/tv') {
          request.response.write(
            jsonEncode(<String, dynamic>{
              'items': <Map<String, dynamic>>[
                <String, dynamic>{
                  'id': '35235320',
                  'title': '两京十五日',
                  'pic': <String, dynamic>{
                    'large': 'https://img2.doubanio.com/view/photo/m_ratio_poster/public/p2.jpg',
                  },
                  'rating': <String, dynamic>{'value': 7.8},
                  'card_subtitle': '2026 / 中国大陆 / 剧情 悬疑',
                },
              ],
            }),
          );
          await request.response.close();
          return;
        }

        if (path == '/j/subject_suggest') {
          request.response.write(
            jsonEncode(<Map<String, dynamic>>[
              <String, dynamic>{
                'id': '26817136',
                'title': '疯狂动物城2',
                'sub_title': 'Zootopia 2',
                'year': '2025',
                'img': 'https://img3.doubanio.com/view/photo/s_ratio_poster/public/p3.jpg',
                'type': 'movie',
                'episode': '',
              },
              <String, dynamic>{
                'id': '999999',
                'title': '某导演',
                'type': 'celebrity',
              },
            ]),
          );
          await request.response.close();
          return;
        }

        request.response.statusCode = 404;
        await request.response.close();
      });

      final base = 'http://${server.address.address}:${server.port}';
      final provider = DoubanMetadataProvider(
        dio: DioFactory.create(),
        movieBase: base,
        rexxarBase: '$base/rexxar/api/v2',
      );

      // 1. 正常拉取 new_search_subjects
      final movies = await provider.discover(
        const CatalogFilter(
          category: MediaCategory.movie,
          region: CatalogRegion.cn,
          genre: CatalogGenre.comedy,
          year: '2025',
        ),
      );
      expect(movies.items.length, 1);
      expect(movies.items.first.uid, 'douban:34780991');
      expect(movies.items.first.title, '哪吒之魔童闹海');
      expect(movies.items.first.rating, 8.4);
      expect(movies.items.first.posterUrl, startsWith('https://'));
      expect(movies.items.first.overview, contains('导演：饺子'));
      expect(movies.items.first.metadataSource, '豆瓣');

      // 2. 主接口 500 时回退至 rexxar 移动热榜
      failPrimary = true;
      final fallback = await provider.discover(const CatalogFilter(category: MediaCategory.tv));
      expect(fallback.items.length, 1);
      expect(fallback.items.first.title, '两京十五日');
      expect(fallback.items.first.year, '2026');

      // 3. 搜索过滤人物条目并保留电影
      final searched = await provider.search('疯狂动物城');
      expect(searched.length, 1);
      expect(searched.first.title, '疯狂动物城2');
      expect(searched.first.year, '2025');
    });

    test('AggregatedCatalogRepository 在 TMDB 超时/失败时自动无缝降级到豆瓣榜单', () async {
      var tmdbHits = 0;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((request) async {
        final path = request.uri.path;
        request.response.headers.contentType = ContentType.json;

        if (path.startsWith('/tmdb/3/')) {
          tmdbHits++;
          // 模拟国内直连 TMDB 超时阻塞
          await Future<void>.delayed(const Duration(seconds: 2));
          request.response.statusCode = 504;
          await request.response.close();
          return;
        }
        if (path == '/j/new_search_subjects') {
          request.response.write(
            jsonEncode(<String, dynamic>{
              'data': <Map<String, dynamic>>[
                <String, dynamic>{
                  'id': '37154591',
                  'title': '泥面人',
                  'rate': '7.6',
                  'cover': 'https://img2.doubanio.com/view/photo/s_ratio_poster/public/p1.jpg',
                },
              ],
            }),
          );
          await request.response.close();
          return;
        }
        request.response.statusCode = 404;
        await request.response.close();
      });

      final base = 'http://${server.address.address}:${server.port}';
      final dio = DioFactory.create();
      final tmdb = TmdbMetadataProvider(
        dio: dio,
        apiKey: 'demo_key',
        apiBase: '$base/tmdb/3',
        imageBase: '$base/img',
        backdropBase: '$base/bg',
      );
      final bgm = BangumiMetadataProvider(dio: dio, apiBase: '$base/bgm');
      final douban = DoubanMetadataProvider(
        dio: dio,
        movieBase: base,
        rexxarBase: '$base/rexxar/api/v2',
      );

      // 1. 智能回退模式：TMDB 超时后自动落回豆瓣并给出简洁中文提示
      final autoRepo = AggregatedCatalogRepository(
        tmdbProvider: tmdb,
        bangumiProvider: bgm,
        doubanProvider: douban,
        metadataSource: 'auto',
        tmdbAutoTimeout: const Duration(milliseconds: 300),
      );
      final autoRes = await autoRepo.discover(const CatalogFilter(category: MediaCategory.all));
      expect(autoRes.items.length, 1);
      expect(autoRes.items.first.title, '泥面人');
      expect(autoRes.noticeMessage, contains('国内直连豆瓣榜单'));
      expect(autoRes.noticeMessage, isNot(contains('DioException')));
      expect(tmdbHits, 1);

      // 2. 豆瓣直连模式：完全不请求 TMDB，零等待直接出结果
      tmdbHits = 0;
      final doubanOnlyRepo = AggregatedCatalogRepository(
        tmdbProvider: tmdb,
        bangumiProvider: bgm,
        doubanProvider: douban,
        metadataSource: 'douban',
      );
      final doubanRes =
          await doubanOnlyRepo.discover(const CatalogFilter(category: MediaCategory.movie));
      expect(doubanRes.items.length, 1);
      expect(doubanRes.items.first.title, '泥面人');
      expect(doubanRes.noticeMessage, isNull);
      expect(tmdbHits, 0);
    });
  });
}
