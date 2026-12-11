import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:luminaplay/core/models/media_models.dart';
import 'package:luminaplay/core/providers/storage_providers.dart';
import 'package:luminaplay/core/storage/app_database.dart';
import 'package:luminaplay/features/detail/presentation/media_detail_page.dart';
import 'package:luminaplay/features/history/data/history_repository.dart';
import 'package:luminaplay/features/history/presentation/library_page.dart';
import 'package:luminaplay/features/player/domain/playback_session.dart';
import 'package:luminaplay/features/plugins/domain/media_provider.dart';
import 'package:luminaplay/features/plugins/providers/plugin_providers.dart';

class _FakeMediaProvider implements MediaProvider {
  _FakeMediaProvider({
    required this.id,
    required this.name,
    required this.kind,
    required this.priority,
    required this.matches,
  });

  @override
  final String id;
  @override
  final String name;
  @override
  final ProviderKind kind;
  @override
  final int priority;
  final List<ProviderMediaMatch> matches;

  @override
  Future<List<ProviderMediaMatch>> search(String keyword) async => matches;

  @override
  Future<ProviderMediaMatch> getDetail(ProviderMediaMatch baseMatch) async => baseMatch;

  @override
  Future<PlayStream> resolvePlayStream(
    EpisodeItem episode, {
    ProviderMediaMatch? match,
  }) async {
    return PlayStream(url: episode.playUrl, title: episode.title);
  }
}

void main() {
  group('阶段七：播放器会话协调器、多源聚合详情页与片库网盘测试', () {
    test('PlaybackSessionCoordinator：5秒节流存进度、强制落盘、播放中无缝换源对齐与自动连播', () async {
      final savedRecords = <WatchHistoryEntry>[];

      const routeA = PlayRoute(
        name: '线路A',
        episodes: <EpisodeItem>[
          EpisodeItem(index: 1, id: 'a1', title: '第1集', playUrl: 'https://a.example/1.m3u8'),
          EpisodeItem(index: 2, id: 'a2', title: '第2集', playUrl: 'https://a.example/2.m3u8'),
          EpisodeItem(index: 3, id: 'a3', title: '第3集', playUrl: 'https://a.example/3.m3u8'),
        ],
      );
      const matchA = ProviderMediaMatch(
        providerId: 'plugin_a',
        providerName: '在线源A',
        providerKind: ProviderKind.plugin,
        itemId: 'item_a',
        title: '三体',
        routes: <PlayRoute>[routeA],
      );

      const routeCloud = PlayRoute(
        name: 'AList 原画',
        episodes: <EpisodeItem>[
          EpisodeItem(index: 1, id: '/quark/S01E01.mkv', title: '第1集'),
          EpisodeItem(index: 2, id: '/quark/S01E02.mkv', title: '第2集'),
          EpisodeItem(index: 3, id: '/quark/S01E03.mkv', title: '第3集'),
        ],
      );
      const matchCloud = ProviderMediaMatch(
        providerId: 'cloud:alist1',
        providerName: '我的夸克',
        providerKind: ProviderKind.cloudDrive,
        itemId: '/quark',
        title: '三体',
        routes: <PlayRoute>[routeCloud],
      );

      final session = PlaybackSessionCoordinator(
        media: const MediaItem(uid: 'tmdb:tv:1', category: MediaCategory.tv, title: '三体'),
        allMatches: const <ProviderMediaMatch>[matchCloud, matchA],
        currentMatch: matchA,
        currentRoute: routeA,
        currentEpisode: routeA.episodes[1], // 第2集
        saveThrottleMs: 5000,
        onSaveHistory: (e) async => savedRecords.add(e),
      );

      // 首次 tick 触发落盘
      expect(
        await session.onProgressTick(positionMs: 10000, durationMs: 2400000, nowMs: 10000),
        isTrue,
      );
      // 2 秒内再次 tick 被节流
      expect(
        await session.onProgressTick(positionMs: 12000, durationMs: 2400000, nowMs: 12000),
        isFalse,
      );
      // 5 秒后 tick 再次落盘
      expect(
        await session.onProgressTick(positionMs: 300000, durationMs: 2400000, nowMs: 16000),
        isTrue,
      );
      expect(savedRecords.last.positionMs, 300000);
      expect(savedRecords.last.episodeIndex, 2);

      // 播放中一键切换至夸克网盘源：应自动对齐第 2 集并保留 300000ms 进度！
      final aligned = await session.switchSource(matchCloud, nowMs: 17000);
      expect(aligned, isNotNull);
      expect(aligned!.match.providerId, 'cloud:alist1');
      expect(aligned.episode.id, '/quark/S01E02.mkv');
      expect(aligned.startPositionMs, 300000);

      // 预测下一集应为第 3 集
      final nextEp = session.peekNextEpisode();
      expect(nextEp, isNotNull);
      expect(nextEp!.index, 3);
      expect(nextEp.id, '/quark/S01E03.mkv');
    });

    testWidgets('MediaDetailPage 并发聚合多源、网盘优先展示，并显示历史续播主按钮', (tester) async {
      final db = await AppDatabase.openInMemory();
      addTearDown(db.close);

      const media = MediaItem(
        uid: 'tmdb:tv:888',
        category: MediaCategory.tv,
        title: '漫长的季节',
        year: '2023',
        rating: 9.4,
        overview: '高分国产悬疑剧',
      );

      await HistoryRepository(db).upsertHistory(
        const WatchHistoryEntry(
          mediaUid: 'tmdb:tv:888',
          mediaType: MediaCategory.tv,
          mediaTitle: '漫长的季节',
          providerId: 'plugin_fast',
          providerName: '高速影视源',
          providerItemId: 'fast_888',
          routeName: '线路1',
          episodeIndex: 2,
          episodeId: 'ep2',
          episodeTitle: '第02集',
          positionMs: 125000,
          durationMs: 3600000,
          updatedAt: 5000,
        ),
      );

      final fakePlugin = _FakeMediaProvider(
        id: 'plugin_fast',
        name: '高速影视源',
        kind: ProviderKind.plugin,
        priority: 100,
        matches: const <ProviderMediaMatch>[
          ProviderMediaMatch(
            providerId: 'plugin_fast',
            providerName: '高速影视源',
            providerKind: ProviderKind.plugin,
            itemId: 'fast_888',
            title: '漫长的季节',
            routes: <PlayRoute>[
              PlayRoute(
                name: '线路1',
                episodes: <EpisodeItem>[
                  EpisodeItem(index: 1, id: 'ep1', title: '第01集'),
                  EpisodeItem(index: 2, id: 'ep2', title: '第02集'),
                ],
              ),
            ],
          ),
        ],
      );

      final fakeCloud = _FakeMediaProvider(
        id: 'cloud:quark1',
        name: '我的夸克AList',
        kind: ProviderKind.cloudDrive,
        priority: 10,
        matches: const <ProviderMediaMatch>[
          ProviderMediaMatch(
            providerId: 'cloud:quark1',
            providerName: '我的夸克AList',
            providerKind: ProviderKind.cloudDrive,
            itemId: '/quark/漫长的季节',
            title: '漫长的季节',
            routes: <PlayRoute>[
              PlayRoute(
                name: 'AList 原画',
                episodes: <EpisodeItem>[
                  EpisodeItem(index: 1, id: '/quark/S01E01.mkv', title: '第1集'),
                  EpisodeItem(index: 2, id: '/quark/S01E02.mkv', title: '第2集'),
                ],
              ),
            ],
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
            activeMediaProvidersProvider.overrideWithValue(<MediaProvider>[
              fakeCloud,
              fakePlugin,
            ]),
          ],
          child: const MaterialApp(
            home: MediaDetailPage(media: media),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 主按钮准确展示历史续播来源、集数与 02:05 进度
      expect(find.textContaining('继续观看 · 高速影视源 第02集 (02:05)'), findsOneWidget);
      // 同时展示网盘源与在线源（简洁紧凑胶囊文案）
      expect(find.text('网盘 · 我的夸克AList'), findsOneWidget);
      expect(find.text('高速影视源'), findsOneWidget);
    });

    testWidgets('LibraryPage 完整展示观看历史与 AList/WebDAV 网盘挂载兼容页', (tester) async {
      final db = await AppDatabase.openInMemory();
      addTearDown(db.close);

      await CloudMountRepository(db).upsert(
        const CloudMountConfig(
          id: 'm1',
          name: '测试AList夸克',
          protocol: CloudMountProtocol.alistApi,
          baseUrl: 'http://192.168.1.5:5244',
          rootPath: '/quark',
          createdAt: 100,
        ),
      );

      tester.view.physicalSize = const Size(1280, 800);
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
      expect(find.textContaining('测试AList夸克'), findsOneWidget);
      expect(find.byKey(const Key('add_cloud_mount_button')), findsOneWidget);
    });
  });
}
