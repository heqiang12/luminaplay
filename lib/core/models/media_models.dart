import 'dart:convert';

/// 影视品类枚举（覆盖全品类聚合）
enum MediaCategory {
  all('all', '全部'),
  movie('movie', '电影'),
  tv('tv', '电视剧'),
  anime('anime', '动漫'),
  variety('variety', '综艺');

  const MediaCategory(this.code, this.label);

  final String code;
  final String label;

  static MediaCategory fromCode(String? code) {
    return MediaCategory.values.firstWhere(
      (e) => e.code == code,
      orElse: () => MediaCategory.tv,
    );
  }
}

/// 播放源分类（用于详情页排序与标签标识：网盘优先置顶）
enum ProviderKind {
  cloudDrive('cloud_drive', '网盘'),
  plugin('plugin', '在线源');

  const ProviderKind(this.code, this.label);

  final String code;
  final String label;

  static ProviderKind fromCode(String? code) {
    return ProviderKind.values.firstWhere(
      (e) => e.code == code,
      orElse: () => ProviderKind.plugin,
    );
  }
}

/// 统一影视元数据卡片模型（元数据优先架构核心对象）
class MediaItem {
  const MediaItem({
    required this.uid,
    required this.category,
    required this.title,
    this.originalTitle = '',
    this.posterUrl = '',
    this.backdropUrl = '',
    this.year = '',
    this.rating = 0.0,
    this.overview = '',
    this.genres = const <String>[],
    this.totalEpisodes,
    this.metadataSource = 'unknown',
    this.directProviderId,
    this.directProviderItemId,
  });

  /// 统一媒体标识，例如 tmdb:movie:550 / tmdb:tv:1399 / bgm:425998 / plugin:xxx:101
  final String uid;
  final MediaCategory category;
  final String title;
  final String originalTitle;
  final String posterUrl;
  final String backdropUrl;
  final String year;
  final double rating;
  final String overview;
  final List<String> genres;
  final int? totalEpisodes;
  final String metadataSource;

  /// 若直接由某个源搜索进入（非元数据中心），记录源定位信息
  final String? directProviderId;
  final String? directProviderItemId;

  MediaItem copyWith({
    String? uid,
    MediaCategory? category,
    String? title,
    String? originalTitle,
    String? posterUrl,
    String? backdropUrl,
    String? year,
    double? rating,
    String? overview,
    List<String>? genres,
    int? totalEpisodes,
    String? metadataSource,
    String? directProviderId,
    String? directProviderItemId,
  }) {
    return MediaItem(
      uid: uid ?? this.uid,
      category: category ?? this.category,
      title: title ?? this.title,
      originalTitle: originalTitle ?? this.originalTitle,
      posterUrl: posterUrl ?? this.posterUrl,
      backdropUrl: backdropUrl ?? this.backdropUrl,
      year: year ?? this.year,
      rating: rating ?? this.rating,
      overview: overview ?? this.overview,
      genres: genres ?? this.genres,
      totalEpisodes: totalEpisodes ?? this.totalEpisodes,
      metadataSource: metadataSource ?? this.metadataSource,
      directProviderId: directProviderId ?? this.directProviderId,
      directProviderItemId: directProviderItemId ?? this.directProviderItemId,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'uid': uid,
        'category': category.code,
        'title': title,
        'originalTitle': originalTitle,
        'posterUrl': posterUrl,
        'backdropUrl': backdropUrl,
        'year': year,
        'rating': rating,
        'overview': overview,
        'genres': genres,
        'totalEpisodes': totalEpisodes,
        'metadataSource': metadataSource,
        'directProviderId': directProviderId,
        'directProviderItemId': directProviderItemId,
      };

  factory MediaItem.fromJson(Map<String, dynamic> json) {
    return MediaItem(
      uid: (json['uid'] ?? '').toString(),
      category: MediaCategory.fromCode(json['category']?.toString()),
      title: (json['title'] ?? '').toString(),
      originalTitle: (json['originalTitle'] ?? '').toString(),
      posterUrl: (json['posterUrl'] ?? '').toString(),
      backdropUrl: (json['backdropUrl'] ?? '').toString(),
      year: (json['year'] ?? '').toString(),
      rating: (json['rating'] is num) ? (json['rating'] as num).toDouble() : 0.0,
      overview: (json['overview'] ?? '').toString(),
      genres: (json['genres'] as List<dynamic>? ?? const <dynamic>[])
          .map((e) => e.toString())
          .toList(),
      totalEpisodes: json['totalEpisodes'] is int ? json['totalEpisodes'] as int : null,
      metadataSource: (json['metadataSource'] ?? 'unknown').toString(),
      directProviderId: json['directProviderId']?.toString(),
      directProviderItemId: json['directProviderItemId']?.toString(),
    );
  }
}

/// 单集信息模型
class EpisodeItem {
  const EpisodeItem({
    required this.index,
    required this.id,
    required this.title,
    this.playUrl = '',
    this.season = 1,
    this.quality = '',
  });

  /// 1-based 集数序号（用于跨源无缝对齐）
  final int index;

  /// 该源下唯一集标识或网盘相对路径（不存会过期的临时直链）
  final String id;
  final String title;

  /// 可选预解析地址或播放页 URL
  final String playUrl;
  final int season;
  final String quality;
}

/// 某播放源下的一条线路（含分集列表）
class PlayRoute {
  const PlayRoute({
    required this.name,
    required this.episodes,
  });

  final String name;
  final List<EpisodeItem> episodes;
}

/// 单个播放源匹配到的资源详情
class ProviderMediaMatch {
  const ProviderMediaMatch({
    required this.providerId,
    required this.providerName,
    required this.providerKind,
    required this.itemId,
    required this.title,
    this.posterUrl = '',
    this.remarks = '',
    this.year = '',
    this.routes = const <PlayRoute>[],
  });

  final String providerId;
  final String providerName;
  final ProviderKind providerKind;
  final String itemId;
  final String title;
  final String posterUrl;
  final String remarks;
  final String year;
  final List<PlayRoute> routes;

  int get totalEpisodesCount {
    if (routes.isEmpty) return 0;
    return routes.map((r) => r.episodes.length).reduce((a, b) => a > b ? a : b);
  }

  ProviderMediaMatch copyWith({
    String? providerId,
    String? providerName,
    ProviderKind? providerKind,
    String? itemId,
    String? title,
    String? posterUrl,
    String? remarks,
    String? year,
    List<PlayRoute>? routes,
  }) {
    return ProviderMediaMatch(
      providerId: providerId ?? this.providerId,
      providerName: providerName ?? this.providerName,
      providerKind: providerKind ?? this.providerKind,
      itemId: itemId ?? this.itemId,
      title: title ?? this.title,
      posterUrl: posterUrl ?? this.posterUrl,
      remarks: remarks ?? this.remarks,
      year: year ?? this.year,
      routes: routes ?? this.routes,
    );
  }
}

/// 最终交给 media_kit 播放器的流媒体描述
class PlayStream {
  const PlayStream({
    required this.url,
    this.headers = const <String, String>{},
    this.title = '',
    this.quality = '',
  });

  final String url;
  final Map<String, String> headers;
  final String title;
  final String quality;
}

/// 观看历史记录实体（核心续播与跨源对齐数据结构）
class WatchHistoryEntry {
  const WatchHistoryEntry({
    required this.mediaUid,
    required this.mediaType,
    required this.mediaTitle,
    this.posterUrl = '',
    this.year = '',
    required this.providerId,
    required this.providerName,
    required this.providerItemId,
    this.routeName = '',
    required this.episodeIndex,
    required this.episodeId,
    this.episodeTitle = '',
    this.positionMs = 0,
    this.durationMs = 0,
    this.isCompleted = false,
    required this.updatedAt,
  });

  final String mediaUid;
  final MediaCategory mediaType;
  final String mediaTitle;
  final String posterUrl;
  final String year;
  final String providerId;
  final String providerName;
  final String providerItemId;
  final String routeName;
  final int episodeIndex;
  final String episodeId;
  final String episodeTitle;
  final int positionMs;
  final int durationMs;
  final bool isCompleted;
  final int updatedAt;

  /// 播放进度比例（0.0 ~ 1.0）
  double get progressRatio {
    if (durationMs <= 0) return 0.0;
    return (positionMs / durationMs).clamp(0.0, 1.0);
  }

  WatchHistoryEntry copyWith({
    String? mediaUid,
    MediaCategory? mediaType,
    String? mediaTitle,
    String? posterUrl,
    String? year,
    String? providerId,
    String? providerName,
    String? providerItemId,
    String? routeName,
    int? episodeIndex,
    String? episodeId,
    String? episodeTitle,
    int? positionMs,
    int? durationMs,
    bool? isCompleted,
    int? updatedAt,
  }) {
    return WatchHistoryEntry(
      mediaUid: mediaUid ?? this.mediaUid,
      mediaType: mediaType ?? this.mediaType,
      mediaTitle: mediaTitle ?? this.mediaTitle,
      posterUrl: posterUrl ?? this.posterUrl,
      year: year ?? this.year,
      providerId: providerId ?? this.providerId,
      providerName: providerName ?? this.providerName,
      providerItemId: providerItemId ?? this.providerItemId,
      routeName: routeName ?? this.routeName,
      episodeIndex: episodeIndex ?? this.episodeIndex,
      episodeId: episodeId ?? this.episodeId,
      episodeTitle: episodeTitle ?? this.episodeTitle,
      positionMs: positionMs ?? this.positionMs,
      durationMs: durationMs ?? this.durationMs,
      isCompleted: isCompleted ?? this.isCompleted,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, Object?> toDbMap() => <String, Object?>{
        'media_uid': mediaUid,
        'media_type': mediaType.code,
        'media_title': mediaTitle,
        'poster_url': posterUrl,
        'year': year,
        'provider_id': providerId,
        'provider_name': providerName,
        'provider_item_id': providerItemId,
        'route_name': routeName,
        'episode_index': episodeIndex,
        'episode_id': episodeId,
        'episode_title': episodeTitle,
        'position_ms': positionMs,
        'duration_ms': durationMs,
        'is_completed': isCompleted ? 1 : 0,
        'updated_at': updatedAt,
      };

  factory WatchHistoryEntry.fromDbMap(Map<String, Object?> map) {
    return WatchHistoryEntry(
      mediaUid: (map['media_uid'] ?? '').toString(),
      mediaType: MediaCategory.fromCode(map['media_type']?.toString()),
      mediaTitle: (map['media_title'] ?? '').toString(),
      posterUrl: (map['poster_url'] ?? '').toString(),
      year: (map['year'] ?? '').toString(),
      providerId: (map['provider_id'] ?? '').toString(),
      providerName: (map['provider_name'] ?? '').toString(),
      providerItemId: (map['provider_item_id'] ?? '').toString(),
      routeName: (map['route_name'] ?? '').toString(),
      episodeIndex: (map['episode_index'] as int?) ?? 1,
      episodeId: (map['episode_id'] ?? '').toString(),
      episodeTitle: (map['episode_title'] ?? '').toString(),
      positionMs: (map['position_ms'] as int?) ?? 0,
      durationMs: (map['duration_ms'] as int?) ?? 0,
      isCompleted: ((map['is_completed'] as int?) ?? 0) == 1,
      updatedAt: (map['updated_at'] as int?) ?? 0,
    );
  }

  MediaItem toMediaItem() => MediaItem(
        uid: mediaUid,
        category: mediaType,
        title: mediaTitle,
        posterUrl: posterUrl,
        year: year,
        directProviderId: providerId,
        directProviderItemId: providerItemId,
      );
}

/// 追剧收藏模型
class FavoriteEntry {
  const FavoriteEntry({
    required this.mediaUid,
    required this.mediaType,
    required this.title,
    this.posterUrl = '',
    this.year = '',
    this.rating = 0.0,
    this.overview = '',
    required this.createdAt,
  });

  final String mediaUid;
  final MediaCategory mediaType;
  final String title;
  final String posterUrl;
  final String year;
  final double rating;
  final String overview;
  final int createdAt;

  Map<String, Object?> toDbMap() => <String, Object?>{
        'media_uid': mediaUid,
        'media_type': mediaType.code,
        'title': title,
        'poster_url': posterUrl,
        'year': year,
        'rating': rating,
        'overview': overview,
        'created_at': createdAt,
      };

  factory FavoriteEntry.fromDbMap(Map<String, Object?> map) {
    return FavoriteEntry(
      mediaUid: (map['media_uid'] ?? '').toString(),
      mediaType: MediaCategory.fromCode(map['media_type']?.toString()),
      title: (map['title'] ?? '').toString(),
      posterUrl: (map['poster_url'] ?? '').toString(),
      year: (map['year'] ?? '').toString(),
      rating: (map['rating'] is num) ? (map['rating'] as num).toDouble() : 0.0,
      overview: (map['overview'] ?? '').toString(),
      createdAt: (map['created_at'] as int?) ?? 0,
    );
  }

  MediaItem toMediaItem() => MediaItem(
        uid: mediaUid,
        category: mediaType,
        title: title,
        posterUrl: posterUrl,
        year: year,
        rating: rating,
        overview: overview,
      );
}

/// 远程规则仓库订阅配置
class PluginSubscription {
  const PluginSubscription({
    required this.id,
    required this.name,
    required this.indexUrl,
    this.mirrorPrefix = '',
    this.enabled = true,
    this.lastSyncedAt = 0,
  });

  final String id;
  final String name;
  final String indexUrl;
  final String mirrorPrefix;
  final bool enabled;
  final int lastSyncedAt;

  PluginSubscription copyWith({
    String? id,
    String? name,
    String? indexUrl,
    String? mirrorPrefix,
    bool? enabled,
    int? lastSyncedAt,
  }) {
    return PluginSubscription(
      id: id ?? this.id,
      name: name ?? this.name,
      indexUrl: indexUrl ?? this.indexUrl,
      mirrorPrefix: mirrorPrefix ?? this.mirrorPrefix,
      enabled: enabled ?? this.enabled,
      lastSyncedAt: lastSyncedAt ?? this.lastSyncedAt,
    );
  }

  Map<String, Object?> toDbMap() => <String, Object?>{
        'id': id,
        'name': name,
        'index_url': indexUrl,
        'mirror_prefix': mirrorPrefix,
        'enabled': enabled ? 1 : 0,
        'last_synced_at': lastSyncedAt,
      };

  factory PluginSubscription.fromDbMap(Map<String, Object?> map) {
    return PluginSubscription(
      id: (map['id'] ?? '').toString(),
      name: (map['name'] ?? '').toString(),
      indexUrl: (map['index_url'] ?? '').toString(),
      mirrorPrefix: (map['mirror_prefix'] ?? '').toString(),
      enabled: ((map['enabled'] as int?) ?? 1) == 1,
      lastSyncedAt: (map['last_synced_at'] as int?) ?? 0,
    );
  }
}

/// 网盘协议类型（兼容 WebDAV / AList / 预留夸克原生直连）
enum CloudMountProtocol {
  webdav('webdav', 'WebDAV'),
  alistApi('alist_api', 'AList / OpenList'),
  quarkNative('quark_native', '夸克原生（预留）');

  const CloudMountProtocol(this.code, this.label);

  final String code;
  final String label;

  static CloudMountProtocol fromCode(String? code) {
    return CloudMountProtocol.values.firstWhere(
      (e) => e.code == code,
      orElse: () => CloudMountProtocol.webdav,
    );
  }
}

/// 网盘 / AList / WebDAV 挂载配置模型
class CloudMountConfig {
  const CloudMountConfig({
    required this.id,
    required this.name,
    required this.protocol,
    required this.baseUrl,
    this.rootPath = '/',
    this.username = '',
    this.secretToken = '',
    this.enabled = true,
    required this.createdAt,
  });

  final String id;
  final String name;
  final CloudMountProtocol protocol;
  final String baseUrl;
  final String rootPath;
  final String username;
  final String secretToken;
  final bool enabled;
  final int createdAt;

  CloudMountConfig copyWith({
    String? id,
    String? name,
    CloudMountProtocol? protocol,
    String? baseUrl,
    String? rootPath,
    String? username,
    String? secretToken,
    bool? enabled,
    int? createdAt,
  }) {
    return CloudMountConfig(
      id: id ?? this.id,
      name: name ?? this.name,
      protocol: protocol ?? this.protocol,
      baseUrl: baseUrl ?? this.baseUrl,
      rootPath: rootPath ?? this.rootPath,
      username: username ?? this.username,
      secretToken: secretToken ?? this.secretToken,
      enabled: enabled ?? this.enabled,
      createdAt: createdAt ?? this.createdAt,
    );
  }

  Map<String, Object?> toDbMap() => <String, Object?>{
        'id': id,
        'name': name,
        'protocol': protocol.code,
        'base_url': baseUrl,
        'root_path': rootPath,
        'username': username,
        'secret_token': secretToken,
        'enabled': enabled ? 1 : 0,
        'created_at': createdAt,
      };

  factory CloudMountConfig.fromDbMap(Map<String, Object?> map) {
    return CloudMountConfig(
      id: (map['id'] ?? '').toString(),
      name: (map['name'] ?? '').toString(),
      protocol: CloudMountProtocol.fromCode(map['protocol']?.toString()),
      baseUrl: (map['base_url'] ?? '').toString(),
      rootPath: (map['root_path'] ?? '/').toString(),
      username: (map['username'] ?? '').toString(),
      secretToken: (map['secret_token'] ?? '').toString(),
      enabled: ((map['enabled'] as int?) ?? 1) == 1,
      createdAt: (map['created_at'] as int?) ?? 0,
    );
  }

  String toJsonString() => jsonEncode(toDbMap());
}
