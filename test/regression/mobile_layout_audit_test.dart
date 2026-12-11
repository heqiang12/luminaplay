import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:luminaplay/app/app.dart';
import 'package:luminaplay/core/models/media_models.dart';
import 'package:luminaplay/core/providers/storage_providers.dart';
import 'package:luminaplay/core/storage/app_database.dart';
import 'package:luminaplay/features/catalog/data/aggregated_catalog_repository.dart';
import 'package:luminaplay/features/catalog/data/bangumi_metadata_provider.dart';
import 'package:luminaplay/features/catalog/data/metadata_provider.dart';
import 'package:luminaplay/features/catalog/data/tmdb_metadata_provider.dart';
import 'package:luminaplay/features/catalog/providers/catalog_providers.dart';
import 'package:luminaplay/features/detail/presentation/media_detail_page.dart';
import 'package:luminaplay/features/history/data/history_repository.dart';
import 'package:luminaplay/features/plugins/data/plugin_storage_service.dart';
import 'package:luminaplay/features/plugins/domain/media_provider.dart';
import 'package:luminaplay/features/plugins/domain/plugin_models.dart';
import 'package:luminaplay/features/plugins/providers/plugin_providers.dart';
import 'package:luminaplay/core/network/dio_factory.dart';
import 'package:material_ui/material_ui.dart';

class _MobileFakeCatalogRepo extends AggregatedCatalogRepository {
  _MobileFakeCatalogRepo()
      : super(
          tmdbProvider: TmdbMetadataProvider(
            dio: DioFactory.create(),
            apiKey: 'demo',
            apiBase: 'http://127.0.0.1:1',
            imageBase: 'http://127.0.0.1:1',
            backdropBase: 'http://127.0.0.1:1',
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
          uid: 'm:1',
          category: MediaCategory.tv,
          title: '现在就出发 第四季 超长副标题测试版',
          year: '2026',
          rating: 8.9,
          overview: '这是一段用于测试移动端 360px 窄屏详情页与海报卡片排版的中文简介文案。',
          genres: <String>['真人秀', '喜剧', '国产', '户外'],
        ),
      ],
      hasMore: true,
    );
  }
}

class _MobileFakeProvider implements BrowsableMediaProvider {
  @override
  String get id => 'm_cms';

  @override
  String get name => '移动端测试超长名称影视资源站';

  @override
  ProviderKind get kind => ProviderKind.plugin;

  @override
  int get priority => 10;

  @override
  Future<List<ProviderCategory>> fetchCategories() async => const <ProviderCategory>[
        ProviderCategory(id: '', name: '最新更新'),
        ProviderCategory(id: '1', name: '喜剧片'),
      ];

  @override
  Future<ProviderBrowsePage> browseCategory({String categoryId = '', int page = 1}) async {
    return const ProviderBrowsePage(
      items: <ProviderMediaMatch>[
        ProviderMediaMatch(
          providerId: 'm_cms',
          providerName: '移动端测试超长名称影视资源站',
          providerKind: ProviderKind.plugin,
          itemId: 'i1',
          title: '现在就出发 第四季',
          remarks: '更新至第11期',
          routes: <PlayRoute>[
            PlayRoute(
              name: '超清极速线路',
              episodes: <EpisodeItem>[
                EpisodeItem(index: 1, id: 'e1', title: '第01期'),
                EpisodeItem(index: 2, id: 'e2', title: '第02期'),
              ],
            ),
          ],
        ),
      ],
    );
  }

  @override
  Future<ProviderMediaMatch> getDetail(ProviderMediaMatch baseMatch) async => baseMatch;

  @override
  Future<PlayStream> resolvePlayStream(EpisodeItem episode, {ProviderMediaMatch? match}) async {
    return const PlayStream(url: 'https://example.test/v.m3u8');
  }

  @override
  Future<List<ProviderMediaMatch>> search(String keyword) async {
    return (await browseCategory()).items;
  }
}

void main() {
  testWidgets('Android 360x800 窄屏遍历全部 5 个一级页面 + 片源直览 + 详情页，零 RenderFlex 溢出报错', (
    tester,
  ) async {
    final db = await AppDatabase.openInMemory();
    addTearDown(db.close);

    // 预填充真实历史、网盘与订阅数据，全面压力测试移动端排版
    await HistoryRepository(db).upsertHistory(
      const WatchHistoryEntry(
        mediaUid: 'm:1',
        mediaType: MediaCategory.tv,
        mediaTitle: '现在就出发 第四季 超长副标题测试版',
        providerId: 'm_cms',
        providerName: '移动端测试超长名称影视资源站',
        providerItemId: 'i1',
        routeName: '超清极速线路',
        episodeIndex: 2,
        episodeId: 'e2',
        episodeTitle: '第02期 特别加长版',
        positionMs: 125000,
        durationMs: 3600000,
        updatedAt: 10000,
      ),
    );
    await CloudMountRepository(db).upsert(
      const CloudMountConfig(
        id: 'c1',
        name: '我的超长名称夸克AList家庭网盘',
        protocol: CloudMountProtocol.alistApi,
        baseUrl: 'https://alist.example.com:5244/dav/movies',
        rootPath: '/影视/电影',
        createdAt: 1000,
      ),
    );
    await SubscriptionRepository(db).upsert(
      const PluginSubscription(
        id: 's1',
        name: '测试规则订阅仓库',
        indexUrl: 'https://example.com/index.json',
      ),
    );

    final storage = InMemoryPluginStorageService(<PluginManifest>[
      const PluginManifest(
        id: 'm_cms',
        name: '移动端测试超长名称影视资源站',
        version: '1.0.0',
        apiLevel: 1,
        engine: PluginEngineType.cmsJson,
        baseUrl: 'https://example.com/api.php/provide/vod',
        groups: <String>['主力影视', '无广高清'],
      ),
    ]);

    final fakeProvider = _MobileFakeProvider();

    // 模拟经典小屏 Android 手机竖屏（360x800），Flutter testWidgets 默认会在任何 RenderFlex 溢出时自动失败
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          catalogRepositoryProvider.overrideWithValue(_MobileFakeCatalogRepo()),
          pluginStorageServiceProvider.overrideWith((_) async => storage),
          activeMediaProvidersProvider.overrideWithValue(<MediaProvider>[fakeProvider]),
          browsableSourcesProvider.overrideWithValue(<BrowsableSourceInfo>[
            BrowsableSourceInfo(provider: fakeProvider, groups: const <String>['主力影视']),
          ]),
        ],
        child: const LuminaPlayApp(enableStartupAutoUpdate: false),
      ),
    );
    await tester.pumpAndSettle();

    // 1. 发现页：影视榜单 -> 片源直览
    expect(find.byType(NavigationBar), findsOneWidget);
    await tester.tap(find.text('片源直览'));
    await tester.pumpAndSettle();

    // 2. 切到搜索页
    await tester.tap(find.text('搜索'));
    await tester.pumpAndSettle();

    // 3. 切到片库页（观看历史 + 追剧收藏 + 网盘挂载）
    await tester.tap(find.text('片库'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('网盘挂载'));
    await tester.pumpAndSettle();

    // 4. 切到插件页（已安装规则 + 远程订阅仓库）
    await tester.tap(find.text('插件'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('远程订阅仓库'));
    await tester.pumpAndSettle();

    // 5. 切到设置页
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();

    // 6. 单独渲染详情页（带超长续播主按钮文案）验证 360px 窄屏无溢出
    await tester.pumpWidget(
      ProviderScope(
        key: const ValueKey<String>('mobile_detail_scope'),
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          catalogRepositoryProvider.overrideWithValue(_MobileFakeCatalogRepo()),
          activeMediaProvidersProvider.overrideWithValue(<MediaProvider>[fakeProvider]),
        ],
        child: const MaterialApp(
          home: MediaDetailPage(
            media: MediaItem(
              uid: 'm:1',
              category: MediaCategory.tv,
              title: '现在就出发 第四季 超长副标题测试版',
              year: '2026',
              rating: 8.9,
              overview: '用于验证移动端详情页在 360px 宽度下的自适应排版。',
              genres: <String>['真人秀', '喜剧', '国产', '户外'],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
