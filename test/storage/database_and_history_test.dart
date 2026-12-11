import 'package:flutter_test/flutter_test.dart';
import 'package:luminaplay/core/models/media_models.dart';
import 'package:luminaplay/core/storage/app_database.dart';
import 'package:luminaplay/core/storage/app_settings.dart';
import 'package:luminaplay/features/history/data/history_repository.dart';
import 'package:luminaplay/features/history/domain/resume_playback_service.dart';

void main() {
  late AppDatabase database;
  late HistoryRepository historyRepo;
  late FavoriteRepository favoriteRepo;
  late SettingsRepository settingsRepo;
  late CloudMountRepository mountRepo;
  late SubscriptionRepository subRepo;
  const resumeService = ResumePlaybackService();

  setUp(() async {
    database = await AppDatabase.openInMemory();
    historyRepo = HistoryRepository(database);
    favoriteRepo = FavoriteRepository(database);
    settingsRepo = SettingsRepository(database);
    mountRepo = CloudMountRepository(database);
    subRepo = SubscriptionRepository(database);
  });

  tearDown(() async {
    await database.close();
  });

  group('阶段四：本地数据库与历史续播引擎测试', () {
    test('观看历史写入、覆盖、按最近更新时间倒序查询与删除', () async {
      final entry1 = WatchHistoryEntry(
        mediaUid: 'tmdb:tv:100',
        mediaType: MediaCategory.tv,
        mediaTitle: '三体',
        providerId: 'cms_a',
        providerName: '源A',
        providerItemId: 'vod_100',
        routeName: '线路1',
        episodeIndex: 3,
        episodeId: 'ep_3',
        episodeTitle: '第03集',
        positionMs: 120000,
        durationMs: 2700000,
        updatedAt: 1000,
      );
      final entry2 = WatchHistoryEntry(
        mediaUid: 'bgm:200',
        mediaType: MediaCategory.anime,
        mediaTitle: '葬送的芙莉莲',
        providerId: 'xpath_b',
        providerName: '源B',
        providerItemId: 'anime_200',
        routeName: '高清线',
        episodeIndex: 10,
        episodeId: 'ep_10',
        episodeTitle: '第10集',
        positionMs: 450000,
        durationMs: 1440000,
        updatedAt: 2000,
      );

      await historyRepo.upsertHistory(entry1);
      await historyRepo.upsertHistory(entry2);

      var recent = await historyRepo.getRecentHistory();
      expect(recent.length, 2);
      expect(recent.first.mediaUid, 'bgm:200');

      // 覆盖更新三体进度到第5集，时间戳更新为 3000，应排回第一
      await historyRepo.upsertHistory(
        entry1.copyWith(episodeIndex: 5, episodeId: 'ep_5', positionMs: 600000, updatedAt: 3000),
      );
      recent = await historyRepo.getRecentHistory();
      expect(recent.first.mediaUid, 'tmdb:tv:100');
      expect(recent.first.episodeIndex, 5);
      expect(recent.first.positionMs, 600000);

      await historyRepo.deleteByMediaUid('bgm:200');
      expect((await historyRepo.getRecentHistory()).length, 1);
    });

    test('精准续播：优先恢复当前源、当前线路、当前集与进度', () {
      final matchA = ProviderMediaMatch(
        providerId: 'source_a',
        providerName: '源A',
        providerKind: ProviderKind.plugin,
        itemId: 'a_1',
        title: '测试剧',
        routes: const <PlayRoute>[
          PlayRoute(
            name: '线路1',
            episodes: <EpisodeItem>[
              EpisodeItem(index: 1, id: 'a_ep1', title: '第1集'),
              EpisodeItem(index: 2, id: 'a_ep2', title: '第2集'),
              EpisodeItem(index: 3, id: 'a_ep3', title: '第3集'),
            ],
          ),
          PlayRoute(
            name: '线路2',
            episodes: <EpisodeItem>[
              EpisodeItem(index: 1, id: 'a2_ep1', title: '第1集'),
              EpisodeItem(index: 2, id: 'a2_ep2', title: '第2集'),
              EpisodeItem(index: 3, id: 'a2_ep3', title: '第3集'),
            ],
          ),
        ],
      );
      final matchCloud = ProviderMediaMatch(
        providerId: 'alist_quark',
        providerName: '我的夸克(AList)',
        providerKind: ProviderKind.cloudDrive,
        itemId: '/剧集/测试剧',
        title: '测试剧',
        routes: const <PlayRoute>[
          PlayRoute(
            name: '原画',
            episodes: <EpisodeItem>[
              EpisodeItem(index: 1, id: '/剧集/测试剧/S01E01.mkv', title: '第1集'),
              EpisodeItem(index: 2, id: '/剧集/测试剧/S01E02.mkv', title: '第2集'),
              EpisodeItem(index: 3, id: '/剧集/测试剧/S01E03.mkv', title: '第3集'),
            ],
          ),
        ],
      );

      final history = WatchHistoryEntry(
        mediaUid: 'tmdb:tv:999',
        mediaType: MediaCategory.tv,
        mediaTitle: '测试剧',
        providerId: 'source_a',
        providerName: '源A',
        providerItemId: 'a_1',
        routeName: '线路2',
        episodeIndex: 2,
        episodeId: 'a2_ep2',
        episodeTitle: '第2集',
        positionMs: 888000,
        durationMs: 2400000,
        updatedAt: 10000,
      );

      // 场景1：原源仍在 -> 精准恢复到 源A + 线路2 + 第2集 + 888000ms
      final target = resumeService.resolveResumeTarget(
        availableMatches: <ProviderMediaMatch>[matchCloud, matchA],
        history: history,
      );
      expect(target, isNotNull);
      expect(target!.match.providerId, 'source_a');
      expect(target.route.name, '线路2');
      expect(target.episode.id, 'a2_ep2');
      expect(target.startPositionMs, 888000);
      expect(target.usedFallbackProvider, isFalse);

      // 场景2：原源失效（仅剩网盘源） -> 自动降级到网盘源并按 episodeIndex=2 对齐且保留进度
      final fallback = resumeService.resolveResumeTarget(
        availableMatches: <ProviderMediaMatch>[matchCloud],
        history: history,
      );
      expect(fallback, isNotNull);
      expect(fallback!.match.providerId, 'alist_quark');
      expect(fallback.episode.index, 2);
      expect(fallback.episode.id, '/剧集/测试剧/S01E02.mkv');
      expect(fallback.startPositionMs, 888000);
      expect(fallback.usedFallbackProvider, isTrue);

      // 场景3：上一集播放超过 95% 自动标记完播 -> 下次打开自动推进至第 3 集 00:00
      final completedHistory = resumeService.buildHistoryEntry(
        media: const MediaItem(uid: 'tmdb:tv:999', category: MediaCategory.tv, title: '测试剧'),
        match: matchA,
        route: matchA.routes[1],
        episode: matchA.routes[1].episodes[1],
        positionMs: 2350000,
        durationMs: 2400000,
      );
      expect(completedHistory.isCompleted, isTrue);

      final nextTarget = resumeService.resolveResumeTarget(
        availableMatches: <ProviderMediaMatch>[matchA],
        history: completedHistory,
      );
      expect(nextTarget!.episode.index, 3);
      expect(nextTarget.startPositionMs, 0);
      expect(nextTarget.advancedToNextEpisode, isTrue);
    });

    test('收藏、设置、网盘挂载、订阅仓库 CRUD 与 JSON 快照跨端合并', () async {
      final isFav1 = await favoriteRepo.toggleFavorite(
        const FavoriteEntry(
          mediaUid: 'tmdb:movie:550',
          mediaType: MediaCategory.movie,
          title: '搏击俱乐部',
          createdAt: 100,
        ),
      );
      expect(isFav1, isTrue);
      expect(await favoriteRepo.isFavorite('tmdb:movie:550'), isTrue);

      await settingsRepo.save(
        const AppSettings(
          tmdbApiKey: 'test_key_123',
          tmdbApiBase: 'https://tmdb-mirror.example.com/3',
          autoUpdatePlugins: false,
          defaultPlaybackSpeed: 1.5,
        ),
      );
      final loadedSettings = await settingsRepo.load();
      expect(loadedSettings.tmdbApiKey, 'test_key_123');
      expect(loadedSettings.tmdbApiBase, 'https://tmdb-mirror.example.com/3');
      expect(loadedSettings.autoUpdatePlugins, isFalse);
      expect(loadedSettings.defaultPlaybackSpeed, 1.5);

      await mountRepo.upsert(
        const CloudMountConfig(
          id: 'alist_1',
          name: 'AList 夸克',
          protocol: CloudMountProtocol.alistApi,
          baseUrl: 'http://192.168.1.2:5244',
          rootPath: '/quark',
          secretToken: 'secret_xyz',
          createdAt: 100,
        ),
      );
      expect((await mountRepo.getEnabled()).length, 1);

      await subRepo.upsert(
        const PluginSubscription(
          id: 'sub_main',
          name: '自用规则仓库',
          indexUrl: 'https://example.com/rules/index.json',
        ),
      );
      expect((await subRepo.getEnabled()).length, 1);

      // 导出快照（默认不泄露网盘密钥），再导入另一个内存库验证恢复与时间戳合并
      await historyRepo.upsertHistory(
        const WatchHistoryEntry(
          mediaUid: 'tmdb:movie:550',
          mediaType: MediaCategory.movie,
          mediaTitle: '搏击俱乐部',
          providerId: 'p1',
          providerName: '源1',
          providerItemId: '550',
          episodeIndex: 1,
          episodeId: 'ep1',
          positionMs: 500000,
          durationMs: 7000000,
          updatedAt: 5000,
        ),
      );
      final snapshot = await database.exportSnapshotJson();
      expect(snapshot.contains('secret_xyz'), isFalse);

      final db2 = await AppDatabase.openInMemory();
      addTearDown(db2.close);
      final merged = await db2.importSnapshotJson(snapshot);
      expect(merged, greaterThanOrEqualTo(3));

      final h2 = await HistoryRepository(db2).getByMediaUid('tmdb:movie:550');
      expect(h2, isNotNull);
      expect(h2!.positionMs, 500000);

      // 旧时间戳远端记录不应覆盖新时间戳本地记录
      final updatedCount = await HistoryRepository(db2).mergeRemoteHistory(<WatchHistoryEntry>[
        h2.copyWith(positionMs: 1000, updatedAt: 4000),
      ]);
      expect(updatedCount, 0);
      expect((await HistoryRepository(db2).getByMediaUid('tmdb:movie:550'))!.positionMs, 500000);
    });
  });
}
