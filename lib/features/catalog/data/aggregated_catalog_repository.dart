import 'dart:async';

import 'package:dio/dio.dart';

import '../../../core/models/media_models.dart';
import 'bangumi_metadata_provider.dart';
import 'douban_metadata_provider.dart';
import 'metadata_provider.dart';
import 'tmdb_metadata_provider.dart';

/// 聚合元数据仓储：融合豆瓣（国内免代理直连）、TMDB（全球影视）与 Bangumi（动画/三次元补全）
class AggregatedCatalogRepository {
  AggregatedCatalogRepository({
    required this.tmdbProvider,
    required this.bangumiProvider,
    this.doubanProvider,
    this.metadataSource = 'auto',
    this.tmdbAutoTimeout = const Duration(seconds: 6),
  });

  final TmdbMetadataProvider tmdbProvider;
  final BangumiMetadataProvider bangumiProvider;
  final DoubanMetadataProvider? doubanProvider;

  /// 'auto' | 'douban' | 'tmdb'
  final String metadataSource;

  /// 智能模式下 TMDB 快速探测超时（国内未开代理时快速回退至豆瓣，避免干等 12 秒）
  final Duration tmdbAutoTimeout;

  /// 获取聚合发现页列表
  Future<CatalogPageResult> discover(CatalogFilter filter) async {
    final mode = metadataSource.trim().toLowerCase();

    // 1. 用户明确选择「豆瓣直连」：直接走国内豆瓣榜单，零超时等待
    if (mode == 'douban' && doubanProvider != null) {
      final douban = await _safeDoubanDiscover(filter);
      if (douban.items.isNotEmpty || douban.noticeMessage == null) {
        return douban;
      }
      return _fallbackWhenPrimaryFailed(filter, primaryLabel: '豆瓣', errorNotice: douban.noticeMessage);
    }

    // 2. 配置了 TMDB API Key（智能模式 / TMDB 优先模式）
    if (tmdbProvider.isConfigured) {
      try {
        final tmdbFuture = tmdbProvider.discover(filter);
        final tmdbResult = mode == 'auto' && doubanProvider != null
            ? await tmdbFuture.timeout(tmdbAutoTimeout)
            : await tmdbFuture;

        if (filter.category == MediaCategory.anime &&
            filter.page == 1 &&
            !filter.hasSubFilters) {
          try {
            final bgmResult = await bangumiProvider
                .discover(filter)
                .timeout(const Duration(seconds: 4));
            final merged = _mergeUniqueByTitle(tmdbResult.items, bgmResult.items);
            return CatalogPageResult(
              items: merged,
              page: tmdbResult.page,
              hasMore: tmdbResult.hasMore,
            );
          } catch (_) {
            return tmdbResult;
          }
        }
        return tmdbResult;
      } catch (e) {
        // TMDB 连接超时/被阻断时，优先无缝回退至国内直连豆瓣榜单
        if (doubanProvider != null) {
          final douban = await _safeDoubanDiscover(filter);
          if (douban.items.isNotEmpty) {
            return CatalogPageResult(
              items: douban.items,
              page: douban.page,
              hasMore: douban.hasMore,
              noticeMessage:
                  'TMDB 暂不可达（${formatNetworkError(e)}），已自动切换至国内直连豆瓣榜单；可在设置中选「豆瓣直连」免去等待。',
            );
          }
        }
        return _fallbackWhenPrimaryFailed(
          filter,
          primaryLabel: 'TMDB',
          errorNotice: 'TMDB 加载失败：${formatNetworkError(e)}（可在设置切换「豆瓣直连」或直接切到顶部「片源直览」）',
        );
      }
    }

    // 3. 未配置 TMDB Key 且启用了豆瓣适配器：默认使用国内免代理豆瓣全品类榜单
    if (doubanProvider != null) {
      final douban = await _safeDoubanDiscover(filter);
      if (douban.items.isNotEmpty || douban.noticeMessage == null) {
        return douban;
      }
      return _fallbackWhenPrimaryFailed(
        filter,
        primaryLabel: '豆瓣',
        errorNotice: douban.noticeMessage,
      );
    }

    // 4. 兼容无豆瓣适配器时的旧兜底路径（Bangumi + 开源影院）
    if (filter.category == MediaCategory.all || filter.category == MediaCategory.anime) {
      final bgm = await _safeBangumiDiscover(filter);
      final items = filter.category == MediaCategory.all
          ? _mergeUniqueByTitle(_openCinemaCatalogItems, bgm.items)
          : bgm.items;
      return CatalogPageResult(
        items: items,
        page: bgm.page,
        hasMore: bgm.hasMore,
        suggestConfigureTmdb: true,
        noticeMessage: bgm.noticeMessage,
      );
    }

    if (filter.category == MediaCategory.movie) {
      return const CatalogPageResult(
        items: _openCinemaCatalogItems,
        suggestConfigureTmdb: true,
        noticeMessage: '当前展示开箱可播的 CC 公共版权开源影院；在「设置」填入免费 TMDB API Key 可解锁全球海量电影榜单。',
      );
    }

    return const CatalogPageResult(
      items: <MediaItem>[],
      suggestConfigureTmdb: true,
      noticeMessage: '配置免费的 TMDB API Key 后即可浏览海量电影、电视剧与综艺聚合榜单，也可直接前往「搜索」页免 Key 搜索 Bangumi 与已安装插件。',
    );
  }

  Future<CatalogPageResult> _fallbackWhenPrimaryFailed(
    CatalogFilter filter, {
    required String primaryLabel,
    String? errorNotice,
  }) async {
    if (filter.category == MediaCategory.all || filter.category == MediaCategory.anime) {
      final bgm = await _safeBangumiDiscover(filter);
      if (bgm.items.isNotEmpty) {
        return CatalogPageResult(
          items: bgm.items,
          page: bgm.page,
          hasMore: bgm.hasMore,
          noticeMessage: '$primaryLabel 暂不可达，已自动切换至 Bangumi 放送列表',
        );
      }
    }
    final fallbackItems =
        filter.category == MediaCategory.all || filter.category == MediaCategory.movie
            ? _openCinemaCatalogItems
            : const <MediaItem>[];
    return CatalogPageResult(
      items: fallbackItems,
      suggestConfigureTmdb: !tmdbProvider.isConfigured,
      noticeMessage: errorNotice ?? '$primaryLabel 连接失败，请检查网络或切换顶部「片源直览」直接看片。',
    );
  }

  /// 内置 100% 合法开箱即播开源影院条目（对应 assets/plugins/open_cinema_demo.json）
  static const List<MediaItem> _openCinemaCatalogItems = <MediaItem>[
    MediaItem(
      uid: 'open:bbb',
      category: MediaCategory.movie,
      title: '大雄兔 (Big Buck Bunny)',
      originalTitle: 'Big Buck Bunny',
      year: '2008',
      rating: 8.6,
      overview: 'Blender Foundation 出品的 CC-BY 开源 3D 动画电影，内置双线路 1080P HLS 自适应流与 MP4 备用线，开箱即可直接播放与测试续播。',
      genres: <String>['开源影院', '动画', 'CC-BY'],
      totalEpisodes: 2,
      metadataSource: '开源影院',
      directProviderId: 'open_cinema_cc',
      directProviderItemId: 'open_bbb',
    ),
    MediaItem(
      uid: 'open:sintel',
      category: MediaCategory.movie,
      title: '辛特尔 (Sintel)',
      originalTitle: 'Sintel',
      year: '2010',
      rating: 8.8,
      overview: 'Blender 开源奇幻短片，讲述少女辛特尔踏上寻龙旅途的故事，开箱即可验证 MP4 流媒体播放。',
      genres: <String>['开源影院', '奇幻', 'CC-BY'],
      totalEpisodes: 1,
      metadataSource: '开源影院',
      directProviderId: 'open_cinema_cc',
      directProviderItemId: 'open_sintel',
    ),
    MediaItem(
      uid: 'open:apple_bipbop',
      category: MediaCategory.movie,
      title: 'Apple 多音轨字幕测试流 (fMP4 HLS)',
      originalTitle: 'Apple BipBop fMP4',
      year: '2024',
      rating: 9.0,
      overview: 'Apple 官方多码率、多音轨、多字幕 fMP4 HLS 标准测试流，可用于实测 libmpv 音轨与字幕轨切换功能。',
      genres: <String>['HLS测试', '多音轨', '多字幕'],
      totalEpisodes: 2,
      metadataSource: '开源影院',
      directProviderId: 'open_cinema_cc',
      directProviderItemId: 'open_apple_bipbop',
    ),
  ];

  /// 并发聚合搜索元数据（融合豆瓣、TMDB、Bangumi，单源超时不拖慢整体结果）
  Future<List<MediaItem>> search(
    String keyword, {
    MediaCategory category = MediaCategory.all,
  }) async {
    final trimmed = keyword.trim();
    if (trimmed.isEmpty) return const <MediaItem>[];

    final mode = metadataSource.trim().toLowerCase();
    final futures = <Future<List<MediaItem>>>[];

    if (doubanProvider != null) {
      futures.add(
        doubanProvider!
            .search(trimmed, category: category)
            .timeout(const Duration(seconds: 6))
            .catchError((_) => const <MediaItem>[]),
      );
    }
    if (tmdbProvider.isConfigured && mode != 'douban') {
      futures.add(
        tmdbProvider
            .search(trimmed, category: category)
            .timeout(const Duration(seconds: 6))
            .catchError((_) => const <MediaItem>[]),
      );
    }
    futures.add(
      bangumiProvider
          .search(trimmed, category: category)
          .timeout(const Duration(seconds: 5))
          .catchError((_) => const <MediaItem>[]),
    );

    final batches = await Future.wait(futures);
    var merged = const <MediaItem>[];
    for (final batch in batches) {
      merged = _mergeUniqueByTitle(merged, batch);
    }
    return merged;
  }

  /// 补全详情元数据（例如从 Bangumi /calendar 进入详情页时自动拉取完整中文简介与总集数）
  Future<MediaItem> enrichDetail(MediaItem item) async {
    if (item.overview.isNotEmpty && item.genres.length >= 2) {
      return item;
    }
    if (item.uid.startsWith('bgm:')) {
      final subjectId = int.tryParse(item.uid.substring(4));
      if (subjectId != null) {
        try {
          final detailed = await bangumiProvider
              .fetchSubjectDetail(subjectId)
              .timeout(const Duration(seconds: 6));
          if (detailed != null) {
            return item.copyWith(
              overview: detailed.overview.isNotEmpty ? detailed.overview : item.overview,
              genres: detailed.genres.isNotEmpty ? detailed.genres : item.genres,
              totalEpisodes: detailed.totalEpisodes ?? item.totalEpisodes,
              rating: detailed.rating > 0 ? detailed.rating : item.rating,
              posterUrl: item.posterUrl.isNotEmpty ? item.posterUrl : detailed.posterUrl,
            );
          }
        } catch (_) {
          // 补全失败不影响详情页正常播片
        }
      }
    }
    return item;
  }

  Future<CatalogPageResult> _safeDoubanDiscover(CatalogFilter filter) async {
    try {
      return await doubanProvider!.discover(filter);
    } catch (e) {
      return CatalogPageResult(
        items: const <MediaItem>[],
        noticeMessage: '无法连接豆瓣影视榜单（${formatNetworkError(e)}），请稍后重试或切到「片源直览」。',
      );
    }
  }

  Future<CatalogPageResult> _safeBangumiDiscover(CatalogFilter filter) async {
    try {
      return await bangumiProvider.discover(filter);
    } catch (e) {
      return CatalogPageResult(
        items: const <MediaItem>[],
        noticeMessage: '无法连接 Bangumi 元数据服务（${formatNetworkError(e)}），建议切换国内豆瓣榜单或顶部「片源直览」。',
      );
    }
  }

  /// 将底层 Dio/Socket 异常转化为简洁易懂的中文提示，避免在移动端界面堆砌英文堆栈
  static String formatNetworkError(Object error) {
    if (error is TimeoutException) {
      return '请求超时，当前网络可能无法直连';
    }
    if (error is DioException) {
      switch (error.type) {
        case DioExceptionType.connectionTimeout:
        case DioExceptionType.sendTimeout:
        case DioExceptionType.receiveTimeout:
          return '连接超时，当前网络可能无法直连';
        case DioExceptionType.connectionError:
          final raw = '${error.message ?? ''} ${error.error ?? ''}'.toLowerCase();
          if (raw.contains('connection reset')) {
            return '连接被网络重置（国内直连受限）';
          }
          if (raw.contains('failed host lookup')) {
            return '域名解析失败，请检查网络连接';
          }
          return '网络连接失败';
        case DioExceptionType.badResponse:
          return '服务端返回异常状态 (HTTP ${error.response?.statusCode ?? "?"})';
        case DioExceptionType.badCertificate:
          return 'SSL 证书校验失败';
        case DioExceptionType.cancel:
          return '请求已取消';
        case DioExceptionType.unknown:
        default:
          return '网络请求异常';
      }
    }
    final text = error.toString().replaceFirst(RegExp(r'^Exception:\s*'), '').trim();
    if (text.length > 60) {
      return '${text.substring(0, 60)}...';
    }
    return text.isEmpty ? '网络异常' : text;
  }

  List<MediaItem> _mergeUniqueByTitle(List<MediaItem> primary, List<MediaItem> secondary) {
    final seenTitles = primary.map((e) => e.title.toLowerCase().trim()).toSet();
    final result = List<MediaItem>.from(primary);
    for (final item in secondary) {
      final key = item.title.toLowerCase().trim();
      if (seenTitles.add(key)) {
        result.add(item);
      }
    }
    return result;
  }
}
