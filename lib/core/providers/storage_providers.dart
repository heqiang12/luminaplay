import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../features/history/data/history_repository.dart';
import '../../features/history/domain/resume_playback_service.dart';
import '../models/media_models.dart';
import '../storage/app_database.dart';
import '../storage/app_settings.dart';

/// 全局数据库实例（启动时在 main.dart 中预先打开并注入，或在测试中替换为内存库）
final appDatabaseProvider = Provider<AppDatabase>((ref) {
  throw UnimplementedError('请在 ProviderScope 中通过 override 注入已初始化的 AppDatabase');
});

final historyRepositoryProvider = Provider<HistoryRepository>(
  (ref) => HistoryRepository(ref.watch(appDatabaseProvider)),
);

final favoriteRepositoryProvider = Provider<FavoriteRepository>(
  (ref) => FavoriteRepository(ref.watch(appDatabaseProvider)),
);

final settingsRepositoryProvider = Provider<SettingsRepository>(
  (ref) => SettingsRepository(ref.watch(appDatabaseProvider)),
);

final subscriptionRepositoryProvider = Provider<SubscriptionRepository>(
  (ref) => SubscriptionRepository(ref.watch(appDatabaseProvider)),
);

final cloudMountRepositoryProvider = Provider<CloudMountRepository>(
  (ref) => CloudMountRepository(ref.watch(appDatabaseProvider)),
);

final resumePlaybackServiceProvider = Provider<ResumePlaybackService>(
  (ref) => const ResumePlaybackService(),
);

/// 观看历史列表响应式状态
class WatchHistoryNotifier extends AsyncNotifier<List<WatchHistoryEntry>> {
  @override
  Future<List<WatchHistoryEntry>> build() async {
    return ref.watch(historyRepositoryProvider).getRecentHistory();
  }

  Future<void> saveEntry(WatchHistoryEntry entry) async {
    await ref.read(historyRepositoryProvider).upsertHistory(entry);
    ref.invalidateSelf();
  }

  Future<void> remove(String mediaUid) async {
    await ref.read(historyRepositoryProvider).deleteByMediaUid(mediaUid);
    ref.invalidateSelf();
  }

  Future<void> clearAll() async {
    await ref.read(historyRepositoryProvider).clearAll();
    ref.invalidateSelf();
  }
}

final watchHistoryProvider =
    AsyncNotifierProvider<WatchHistoryNotifier, List<WatchHistoryEntry>>(
  WatchHistoryNotifier.new,
);

/// 追剧收藏响应式状态
class FavoritesNotifier extends AsyncNotifier<List<FavoriteEntry>> {
  @override
  Future<List<FavoriteEntry>> build() async {
    return ref.watch(favoriteRepositoryProvider).getAllFavorites();
  }

  Future<bool> toggle(MediaItem item) async {
    final isNowFav = await ref.read(favoriteRepositoryProvider).toggleFavorite(
          FavoriteEntry(
            mediaUid: item.uid,
            mediaType: item.category,
            title: item.title,
            posterUrl: item.posterUrl,
            year: item.year,
            rating: item.rating,
            overview: item.overview,
            createdAt: DateTime.now().millisecondsSinceEpoch,
          ),
        );
    ref.invalidateSelf();
    return isNowFav;
  }
}

final favoritesProvider =
    AsyncNotifierProvider<FavoritesNotifier, List<FavoriteEntry>>(
  FavoritesNotifier.new,
);

/// 应用设置响应式状态
class AppSettingsNotifier extends AsyncNotifier<AppSettings> {
  @override
  Future<AppSettings> build() async {
    return ref.watch(settingsRepositoryProvider).load();
  }

  Future<void> updateSettings(AppSettings next) async {
    await ref.read(settingsRepositoryProvider).save(next);
    state = AsyncData<AppSettings>(next);
  }
}

final appSettingsProvider =
    AsyncNotifierProvider<AppSettingsNotifier, AppSettings>(
  AppSettingsNotifier.new,
);

/// 网盘 / AList / WebDAV 挂载配置响应式状态
class CloudMountsNotifier extends AsyncNotifier<List<CloudMountConfig>> {
  @override
  Future<List<CloudMountConfig>> build() async {
    return ref.watch(cloudMountRepositoryProvider).getAll();
  }

  Future<void> upsert(CloudMountConfig config) async {
    await ref.read(cloudMountRepositoryProvider).upsert(config);
    ref.invalidateSelf();
  }

  Future<void> remove(String id) async {
    await ref.read(cloudMountRepositoryProvider).delete(id);
    ref.invalidateSelf();
  }
}

final cloudMountsProvider =
    AsyncNotifierProvider<CloudMountsNotifier, List<CloudMountConfig>>(
  CloudMountsNotifier.new,
);

/// 远程规则订阅仓库响应式状态
class SubscriptionsNotifier extends AsyncNotifier<List<PluginSubscription>> {
  @override
  Future<List<PluginSubscription>> build() async {
    return ref.watch(subscriptionRepositoryProvider).getAll();
  }

  Future<void> upsert(PluginSubscription sub) async {
    await ref.read(subscriptionRepositoryProvider).upsert(sub);
    ref.invalidateSelf();
  }

  Future<void> remove(String id) async {
    await ref.read(subscriptionRepositoryProvider).delete(id);
    ref.invalidateSelf();
  }
}

final subscriptionsProvider =
    AsyncNotifierProvider<SubscriptionsNotifier, List<PluginSubscription>>(
  SubscriptionsNotifier.new,
);
