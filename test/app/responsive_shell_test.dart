import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:luminaplay/app/app.dart';
import 'package:luminaplay/core/models/media_models.dart';
import 'package:luminaplay/core/providers/storage_providers.dart';
import 'package:luminaplay/core/storage/app_database.dart';
import 'package:luminaplay/core/utils/formatters.dart';
import 'package:luminaplay/core/network/dio_factory.dart';
import 'package:luminaplay/features/catalog/data/aggregated_catalog_repository.dart';
import 'package:luminaplay/features/catalog/data/bangumi_metadata_provider.dart';
import 'package:luminaplay/features/catalog/data/metadata_provider.dart';
import 'package:luminaplay/features/catalog/data/tmdb_metadata_provider.dart';
import 'package:luminaplay/features/catalog/providers/catalog_providers.dart';
import 'package:luminaplay/features/plugins/data/plugin_storage_service.dart';
import 'package:luminaplay/features/plugins/providers/plugin_providers.dart';

class _StubCatalogRepository extends AggregatedCatalogRepository {
  _StubCatalogRepository()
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

  @override
  Future<CatalogPageResult> discover(CatalogFilter filter) async {
    return const CatalogPageResult(
      items: <MediaItem>[
        MediaItem(
          uid: 'demo:1',
          category: MediaCategory.movie,
          title: '星际穿越',
          year: '2014',
          rating: 9.4,
          metadataSource: 'Demo',
        ),
      ],
    );
  }

  @override
  Future<List<MediaItem>> search(
    String keyword, {
    MediaCategory category = MediaCategory.all,
  }) async {
    return const <MediaItem>[];
  }
}

void main() {
  group('阶段三：双端响应式导航框架与工具测试', () {
    testWidgets('桌面宽屏 (>=840px) 渲染左侧 NavigationRail 并支持切换页面', (tester) async {
      final db = await AppDatabase.openInMemory();
      addTearDown(db.close);

      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            catalogRepositoryProvider.overrideWithValue(_StubCatalogRepository()),
            pluginStorageServiceProvider.overrideWith(
              (_) async => InMemoryPluginStorageService(),
            ),
          ],
          child: const LuminaPlayApp(),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('desktop_navigation_rail')), findsOneWidget);
      expect(find.byKey(const Key('mobile_navigation_bar')), findsNothing);
      expect(find.text('星际穿越'), findsWidgets);

      await tester.tap(find.text('插件'));
      await tester.pumpAndSettle();
      expect(find.text('已安装规则'), findsOneWidget);

      await tester.tap(find.text('片库'));
      await tester.pumpAndSettle();
      expect(find.text('观看历史'), findsOneWidget);
      expect(find.text('网盘挂载'), findsOneWidget);
    });

    testWidgets('Android 窄屏 (<840px) 渲染底部 NavigationBar 并支持切换页面', (tester) async {
      final db = await AppDatabase.openInMemory();
      addTearDown(db.close);

      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            catalogRepositoryProvider.overrideWithValue(_StubCatalogRepository()),
          ],
          child: const LuminaPlayApp(),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('mobile_navigation_bar')), findsOneWidget);
      expect(find.byKey(const Key('desktop_navigation_rail')), findsNothing);

      await tester.tap(find.text('搜索'));
      await tester.pumpAndSettle();
      expect(find.text('输入片名即可同时检索元数据中心与已启用的播放源'), findsOneWidget);
    });

    test('SemVer 版本号比较与视频文件名季集解析准确', () {
      expect(compareSemVer('1.2.10', '1.2.2'), greaterThan(0));
      expect(compareSemVer('v2.0.0', '1.9.9'), greaterThan(0));
      expect(compareSemVer('1.0.0', '1.0.0'), equals(0));
      expect(compareSemVer('0.9.5', '1.0.0'), lessThan(0));

      expect(formatDurationMs(0), '00:00');
      expect(formatDurationMs(65000), '01:05');
      expect(formatDurationMs(3661000), '01:01:01');

      final s1 = MediaFilenameParser.parse('三体.Three.Body.S01E05.2160p.WEB-DL.mkv');
      expect(s1.cleanTitle, '三体 Three Body');
      expect(s1.season, 1);
      expect(s1.episode, 5);
      expect(s1.quality, '2160P');

      final s2 = MediaFilenameParser.parse('[Nekomoe kissaten] 葬送的芙莉莲 第12集 1080p.mp4');
      expect(s2.cleanTitle, '葬送的芙莉莲');
      expect(s2.episode, 12);
      expect(s2.quality, '1080P');
      expect(MediaFilenameParser.isVideoFile('movie.mkv'), isTrue);
      expect(MediaFilenameParser.isVideoFile('subtitle.ass'), isFalse);
    });
  });
}
