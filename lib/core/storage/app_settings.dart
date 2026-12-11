import 'package:sqflite/sqflite.dart';

import '../constants/app_constants.dart';
import 'app_database.dart';

/// 应用配置强类型实体
class AppSettings {
  const AppSettings({
    this.metadataSource = 'auto',
    this.tmdbApiKey = '',
    this.tmdbApiBase = AppConstants.defaultTmdbApiBase,
    this.tmdbImageBase = AppConstants.defaultTmdbImageBase,
    this.tmdbBackdropBase = AppConstants.defaultTmdbBackdropBase,
    this.bangumiApiBase = AppConstants.defaultBangumiApiBase,
    this.autoUpdatePlugins = true,
    this.autoCheckAppUpdate = true,
    this.updateMirrorPrefix = '',
    this.defaultPlaybackSpeed = 1.0,
    this.autoPlayNextEpisode = true,
    this.darkMode = true,
    this.quarkCookie = '',
    this.quarkTempFolder = 'LuminaPlay临时播放',
    this.quarkMaxTempFiles = 15,
    this.quarkPreferOriginal = true,
  });

  /// 发现页影视榜单来源偏好：'auto'（智能回退）| 'douban'（国内直连豆瓣）| 'tmdb'（优先 TMDB）
  final String metadataSource;
  final String tmdbApiKey;
  final String tmdbApiBase;
  final String tmdbImageBase;
  final String tmdbBackdropBase;
  final String bangumiApiBase;
  final bool autoUpdatePlugins;
  final bool autoCheckAppUpdate;
  final String updateMirrorPrefix;
  final double defaultPlaybackSpeed;
  final bool autoPlayNextEpisode;
  final bool darkMode;

  /// 夸克网盘直连配置（用于个人盘搜索、网盘影视源分享展开与 VIP 原画直链播放）
  final String quarkCookie;
  final String quarkTempFolder;
  final int quarkMaxTempFiles;
  final bool quarkPreferOriginal;

  bool get hasTmdbApiKey => tmdbApiKey.trim().isNotEmpty;
  bool get hasQuarkCookie => quarkCookie.trim().isNotEmpty;

  AppSettings copyWith({
    String? metadataSource,
    String? tmdbApiKey,
    String? tmdbApiBase,
    String? tmdbImageBase,
    String? tmdbBackdropBase,
    String? bangumiApiBase,
    bool? autoUpdatePlugins,
    bool? autoCheckAppUpdate,
    String? updateMirrorPrefix,
    double? defaultPlaybackSpeed,
    bool? autoPlayNextEpisode,
    bool? darkMode,
    String? quarkCookie,
    String? quarkTempFolder,
    int? quarkMaxTempFiles,
    bool? quarkPreferOriginal,
  }) {
    return AppSettings(
      metadataSource: metadataSource ?? this.metadataSource,
      tmdbApiKey: tmdbApiKey ?? this.tmdbApiKey,
      tmdbApiBase: tmdbApiBase ?? this.tmdbApiBase,
      tmdbImageBase: tmdbImageBase ?? this.tmdbImageBase,
      tmdbBackdropBase: tmdbBackdropBase ?? this.tmdbBackdropBase,
      bangumiApiBase: bangumiApiBase ?? this.bangumiApiBase,
      autoUpdatePlugins: autoUpdatePlugins ?? this.autoUpdatePlugins,
      autoCheckAppUpdate: autoCheckAppUpdate ?? this.autoCheckAppUpdate,
      updateMirrorPrefix: updateMirrorPrefix ?? this.updateMirrorPrefix,
      defaultPlaybackSpeed: defaultPlaybackSpeed ?? this.defaultPlaybackSpeed,
      autoPlayNextEpisode: autoPlayNextEpisode ?? this.autoPlayNextEpisode,
      darkMode: darkMode ?? this.darkMode,
      quarkCookie: quarkCookie ?? this.quarkCookie,
      quarkTempFolder: quarkTempFolder ?? this.quarkTempFolder,
      quarkMaxTempFiles: quarkMaxTempFiles ?? this.quarkMaxTempFiles,
      quarkPreferOriginal: quarkPreferOriginal ?? this.quarkPreferOriginal,
    );
  }
}

/// 基于 SQLite `app_settings` 表的键值配置仓储
class SettingsRepository {
  SettingsRepository(this._database);

  final AppDatabase _database;

  Future<AppSettings> load() async {
    final rows = await _database.db.query('app_settings');
    final map = <String, String>{
      for (final row in rows) (row['key'] as String): (row['value'] as String),
    };

    String nonEmpty(String key, String fallback) {
      final v = (map[key] ?? '').trim();
      return v.isEmpty ? fallback : v;
    }

    return AppSettings(
      metadataSource: nonEmpty('metadata_source', 'auto'),
      tmdbApiKey: map['tmdb_api_key'] ?? '',
      tmdbApiBase: nonEmpty('tmdb_api_base', AppConstants.defaultTmdbApiBase),
      tmdbImageBase: nonEmpty('tmdb_image_base', AppConstants.defaultTmdbImageBase),
      tmdbBackdropBase: nonEmpty('tmdb_backdrop_base', AppConstants.defaultTmdbBackdropBase),
      bangumiApiBase: nonEmpty('bangumi_api_base', AppConstants.defaultBangumiApiBase),
      autoUpdatePlugins: (map['auto_update_plugins'] ?? 'true') == 'true',
      autoCheckAppUpdate: (map['auto_check_app_update'] ?? 'true') == 'true',
      updateMirrorPrefix: (map['update_mirror_prefix'] ?? '').trim(),
      defaultPlaybackSpeed: double.tryParse(map['default_playback_speed'] ?? '') ?? 1.0,
      autoPlayNextEpisode: (map['auto_play_next_episode'] ?? 'true') == 'true',
      darkMode: (map['dark_mode'] ?? 'true') == 'true',
      quarkCookie: (map['quark_cookie'] ?? '').trim(),
      quarkTempFolder: nonEmpty('quark_temp_folder', 'LuminaPlay临时播放'),
      quarkMaxTempFiles: int.tryParse(map['quark_max_temp_files'] ?? '') ?? 15,
      quarkPreferOriginal: (map['quark_prefer_original'] ?? 'true') == 'true',
    );
  }

  Future<void> save(AppSettings settings) async {
    final entries = <String, String>{
      'metadata_source': settings.metadataSource.trim().isEmpty
          ? 'auto'
          : settings.metadataSource.trim(),
      'tmdb_api_key': settings.tmdbApiKey.trim(),
      'tmdb_api_base': settings.tmdbApiBase.trim(),
      'tmdb_image_base': settings.tmdbImageBase.trim(),
      'tmdb_backdrop_base': settings.tmdbBackdropBase.trim(),
      'bangumi_api_base': settings.bangumiApiBase.trim(),
      'auto_update_plugins': settings.autoUpdatePlugins.toString(),
      'auto_check_app_update': settings.autoCheckAppUpdate.toString(),
      'update_mirror_prefix': settings.updateMirrorPrefix.trim(),
      'default_playback_speed': settings.defaultPlaybackSpeed.toString(),
      'auto_play_next_episode': settings.autoPlayNextEpisode.toString(),
      'dark_mode': settings.darkMode.toString(),
      'quark_cookie': settings.quarkCookie.trim(),
      'quark_temp_folder': settings.quarkTempFolder.trim().isEmpty
          ? 'LuminaPlay临时播放'
          : settings.quarkTempFolder.trim(),
      'quark_max_temp_files': settings.quarkMaxTempFiles.clamp(3, 100).toString(),
      'quark_prefer_original': settings.quarkPreferOriginal.toString(),
    };

    await _database.db.transaction((txn) async {
      for (final entry in entries.entries) {
        await txn.insert(
          'app_settings',
          <String, Object?>{'key': entry.key, 'value': entry.value},
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    });
  }
}
