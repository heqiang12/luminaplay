import 'package:sqflite/sqflite.dart';

import '../../../core/models/media_models.dart';
import '../../../core/storage/app_database.dart';

/// 观看历史数据仓储
class HistoryRepository {
  HistoryRepository(this._database);

  final AppDatabase _database;

  Future<void> upsertHistory(WatchHistoryEntry entry) async {
    await _database.db.insert(
      'watch_history',
      entry.toDbMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<List<WatchHistoryEntry>> getRecentHistory({int limit = 60}) async {
    final rows = await _database.db.query(
      'watch_history',
      orderBy: 'updated_at DESC',
      limit: limit,
    );
    return rows.map(WatchHistoryEntry.fromDbMap).toList();
  }

  Future<WatchHistoryEntry?> getByMediaUid(String mediaUid) async {
    final rows = await _database.db.query(
      'watch_history',
      where: 'media_uid = ?',
      whereArgs: <Object>[mediaUid],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return WatchHistoryEntry.fromDbMap(rows.first);
  }

  Future<void> deleteByMediaUid(String mediaUid) async {
    await _database.db.delete(
      'watch_history',
      where: 'media_uid = ?',
      whereArgs: <Object>[mediaUid],
    );
  }

  Future<void> clearAll() async {
    await _database.db.delete('watch_history');
  }

  /// 按时间戳 Last-Write-Wins 合并远端/另一端的历史记录（用于 Windows <-> Android 同步）
  Future<int> mergeRemoteHistory(List<WatchHistoryEntry> remoteEntries) async {
    var updated = 0;
    await _database.db.transaction((txn) async {
      for (final remote in remoteEntries) {
        final rows = await txn.query(
          'watch_history',
          columns: <String>['updated_at'],
          where: 'media_uid = ?',
          whereArgs: <Object>[remote.mediaUid],
          limit: 1,
        );
        final localTs = rows.isNotEmpty ? ((rows.first['updated_at'] as int?) ?? 0) : -1;
        if (remote.updatedAt > localTs) {
          await txn.insert(
            'watch_history',
            remote.toDbMap(),
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
          updated++;
        }
      }
    });
    return updated;
  }
}

/// 追剧收藏数据仓储
class FavoriteRepository {
  FavoriteRepository(this._database);

  final AppDatabase _database;

  Future<List<FavoriteEntry>> getAllFavorites() async {
    final rows = await _database.db.query('favorites', orderBy: 'created_at DESC');
    return rows.map(FavoriteEntry.fromDbMap).toList();
  }

  Future<bool> isFavorite(String mediaUid) async {
    final rows = await _database.db.query(
      'favorites',
      columns: <String>['media_uid'],
      where: 'media_uid = ?',
      whereArgs: <Object>[mediaUid],
      limit: 1,
    );
    return rows.isNotEmpty;
  }

  Future<bool> toggleFavorite(FavoriteEntry entry) async {
    final exists = await isFavorite(entry.mediaUid);
    if (exists) {
      await _database.db.delete(
        'favorites',
        where: 'media_uid = ?',
        whereArgs: <Object>[entry.mediaUid],
      );
      return false;
    }
    await _database.db.insert(
      'favorites',
      entry.toDbMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    return true;
  }
}

/// 远程规则仓库订阅仓储
class SubscriptionRepository {
  SubscriptionRepository(this._database);

  final AppDatabase _database;

  Future<List<PluginSubscription>> getAll() async {
    final rows = await _database.db.query('plugin_subscriptions', orderBy: 'name ASC');
    return rows.map(PluginSubscription.fromDbMap).toList();
  }

  Future<List<PluginSubscription>> getEnabled() async {
    final rows = await _database.db.query(
      'plugin_subscriptions',
      where: 'enabled = 1',
      orderBy: 'name ASC',
    );
    return rows.map(PluginSubscription.fromDbMap).toList();
  }

  Future<void> upsert(PluginSubscription subscription) async {
    await _database.db.insert(
      'plugin_subscriptions',
      subscription.toDbMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> delete(String id) async {
    await _database.db.delete(
      'plugin_subscriptions',
      where: 'id = ?',
      whereArgs: <Object>[id],
    );
  }

  Future<void> updateLastSyncedAt(String id, int timestampMs) async {
    await _database.db.update(
      'plugin_subscriptions',
      <String, Object?>{'last_synced_at': timestampMs},
      where: 'id = ?',
      whereArgs: <Object>[id],
    );
  }
}

/// 网盘 / AList / WebDAV 挂载配置仓储
class CloudMountRepository {
  CloudMountRepository(this._database);

  final AppDatabase _database;

  Future<List<CloudMountConfig>> getAll() async {
    final rows = await _database.db.query('cloud_mounts', orderBy: 'created_at DESC');
    return rows.map(CloudMountConfig.fromDbMap).toList();
  }

  Future<List<CloudMountConfig>> getEnabled() async {
    final rows = await _database.db.query(
      'cloud_mounts',
      where: 'enabled = 1',
      orderBy: 'created_at DESC',
    );
    return rows.map(CloudMountConfig.fromDbMap).toList();
  }

  Future<void> upsert(CloudMountConfig config) async {
    await _database.db.insert(
      'cloud_mounts',
      config.toDbMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> delete(String id) async {
    await _database.db.delete(
      'cloud_mounts',
      where: 'id = ?',
      whereArgs: <Object>[id],
    );
  }
}
