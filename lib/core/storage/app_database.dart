import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// 跨平台 SQLite 数据库封装（Android 原生 SQLite / Windows 与测试环境 FFI SQLite）
class AppDatabase {
  AppDatabase._(this.db);

  static const int currentVersion = 1;
  static const String dbFileName = 'luminaplay.db';

  final Database db;

  /// 打开应用默认本地持久化数据库
  static Future<AppDatabase> openDefault() async {
    _ensureDesktopFactory();
    final dir = await getApplicationSupportDirectory();
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    final dbPath = p.join(dir.path, dbFileName);
    final db = await openDatabase(
      dbPath,
      version: currentVersion,
      onCreate: _onCreate,
      onUpgrade: _onUpgrade,
    );
    return AppDatabase._(db);
  }

  /// 打开纯内存数据库（专供单元测试与 Widget 测试使用，无 Isolate 阻塞）
  static Future<AppDatabase> openInMemory() async {
    sqfliteFfiInit();
    final db = await databaseFactoryFfiNoIsolate.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: currentVersion,
        onCreate: _onCreate,
        onUpgrade: _onUpgrade,
      ),
    );
    return AppDatabase._(db);
  }

  static void _ensureDesktopFactory() {
    if (!kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS)) {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
    }
  }

  static Future<void> _onCreate(Database db, int version) async {
    await db.execute('''
      CREATE TABLE watch_history (
        media_uid         TEXT PRIMARY KEY,
        media_type        TEXT NOT NULL,
        media_title       TEXT NOT NULL,
        poster_url        TEXT DEFAULT '',
        year              TEXT DEFAULT '',
        provider_id       TEXT NOT NULL,
        provider_name     TEXT NOT NULL,
        provider_item_id  TEXT NOT NULL,
        route_name        TEXT DEFAULT '',
        episode_index     INTEGER NOT NULL,
        episode_id        TEXT NOT NULL,
        episode_title     TEXT DEFAULT '',
        position_ms       INTEGER NOT NULL DEFAULT 0,
        duration_ms       INTEGER NOT NULL DEFAULT 0,
        is_completed      INTEGER NOT NULL DEFAULT 0,
        updated_at        INTEGER NOT NULL
      );
    ''');
    await db.execute(
      'CREATE INDEX idx_watch_history_updated ON watch_history(updated_at DESC);',
    );

    await db.execute('''
      CREATE TABLE favorites (
        media_uid         TEXT PRIMARY KEY,
        media_type        TEXT NOT NULL,
        title             TEXT NOT NULL,
        poster_url        TEXT DEFAULT '',
        year              TEXT DEFAULT '',
        rating            REAL DEFAULT 0,
        overview          TEXT DEFAULT '',
        created_at        INTEGER NOT NULL
      );
    ''');

    await db.execute('''
      CREATE TABLE plugin_subscriptions (
        id                TEXT PRIMARY KEY,
        name              TEXT NOT NULL,
        index_url         TEXT NOT NULL,
        mirror_prefix     TEXT DEFAULT '',
        enabled           INTEGER NOT NULL DEFAULT 1,
        last_synced_at    INTEGER DEFAULT 0
      );
    ''');

    await db.execute('''
      CREATE TABLE cloud_mounts (
        id                TEXT PRIMARY KEY,
        name              TEXT NOT NULL,
        protocol          TEXT NOT NULL,
        base_url          TEXT NOT NULL,
        root_path         TEXT DEFAULT '/',
        username          TEXT DEFAULT '',
        secret_token      TEXT DEFAULT '',
        enabled           INTEGER NOT NULL DEFAULT 1,
        created_at        INTEGER NOT NULL
      );
    ''');

    await db.execute('''
      CREATE TABLE app_settings (
        key               TEXT PRIMARY KEY,
        value             TEXT NOT NULL
      );
    ''');
  }

  static Future<void> _onUpgrade(Database db, int oldVersion, int newVersion) async {
    // 预留后续版本迁移逻辑
  }

  /// 导出完整业务数据快照为 JSON（用于本地备份或后续 WebDAV 跨端同步）
  Future<String> exportSnapshotJson({bool includeSecrets = false}) async {
    final history = await db.query('watch_history', orderBy: 'updated_at DESC');
    final favorites = await db.query('favorites', orderBy: 'created_at DESC');
    final subscriptions = await db.query('plugin_subscriptions');
    final mountsRaw = await db.query('cloud_mounts');
    final mounts = mountsRaw.map((row) {
      final copy = Map<String, Object?>.from(row);
      if (!includeSecrets) {
        copy['secret_token'] = '';
      }
      return copy;
    }).toList();

    return const JsonEncoder.withIndent('  ').convert(<String, dynamic>{
      'schemaVersion': currentVersion,
      'exportedAt': DateTime.now().millisecondsSinceEpoch,
      'watch_history': history,
      'favorites': favorites,
      'plugin_subscriptions': subscriptions,
      'cloud_mounts': mounts,
    });
  }

  /// 从快照 JSON 增量合并恢复（历史记录按 updated_at 保留最新一条）
  Future<int> importSnapshotJson(String rawJson) async {
    final decoded = jsonDecode(rawJson) as Map<String, dynamic>;
    var mergedCount = 0;

    await db.transaction((txn) async {
      final historyList = decoded['watch_history'] as List<dynamic>? ?? const <dynamic>[];
      for (final item in historyList) {
        if (item is! Map<String, dynamic>) continue;
        final mediaUid = item['media_uid']?.toString() ?? '';
        if (mediaUid.isEmpty) continue;
        final incomingUpdated = (item['updated_at'] as num?)?.toInt() ?? 0;

        final existing = await txn.query(
          'watch_history',
          columns: <String>['updated_at'],
          where: 'media_uid = ?',
          whereArgs: <Object>[mediaUid],
          limit: 1,
        );
        final existingUpdated =
            existing.isNotEmpty ? ((existing.first['updated_at'] as int?) ?? 0) : -1;
        if (incomingUpdated >= existingUpdated) {
          await txn.insert(
            'watch_history',
            Map<String, Object?>.from(item),
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
          mergedCount++;
        }
      }

      final favList = decoded['favorites'] as List<dynamic>? ?? const <dynamic>[];
      for (final item in favList) {
        if (item is! Map<String, dynamic>) continue;
        await txn.insert(
          'favorites',
          Map<String, Object?>.from(item),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        mergedCount++;
      }

      final subList = decoded['plugin_subscriptions'] as List<dynamic>? ?? const <dynamic>[];
      for (final item in subList) {
        if (item is! Map<String, dynamic>) continue;
        await txn.insert(
          'plugin_subscriptions',
          Map<String, Object?>.from(item),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        mergedCount++;
      }
    });

    return mergedCount;
  }

  Future<void> close() => db.close();
}
