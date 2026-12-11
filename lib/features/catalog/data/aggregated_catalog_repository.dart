import '../../../core/models/media_models.dart';
import 'bangumi_metadata_provider.dart';
import 'metadata_provider.dart';
import 'tmdb_metadata_provider.dart';

/// 聚合元数据仓储：融合 TMDB（全影视电影/剧集/综艺/动漫）与 Bangumi（免 Key 动画+三次元影视检索与详情补全）
class AggregatedCatalogRepository {
  AggregatedCatalogRepository({
    required this.tmdbProvider,
    required this.bangumiProvider,
  });

  final TmdbMetadataProvider tmdbProvider;
  final BangumiMetadataProvider bangumiProvider;

  /// 获取聚合发现页列表（无 TMDB Key 时自动降级至 Bangumi 公开接口并给出轻量引导）
  Future<CatalogPageResult> discover(CatalogFilter filter) async {
    if (tmdbProvider.isConfigured) {
      try {
        final tmdbResult = await tmdbProvider.discover(filter);
        if (filter.category == MediaCategory.anime &&
            filter.page == 1 &&
            !filter.hasSubFilters) {
          try {
            final bgmResult = await bangumiProvider.discover(filter);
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
        if (filter.category == MediaCategory.all || filter.category == MediaCategory.anime) {
          final fallback = await _safeBangumiDiscover(filter);
          if (fallback.items.isNotEmpty) {
            return CatalogPageResult(
              items: fallback.items,
              noticeMessage: 'TMDB 连接失败，已自动切换至 Bangumi 放送列表（可在设置页配置 TMDB 反代）',
            );
          }
        }
        return CatalogPageResult(
          items: const <MediaItem>[],
          noticeMessage: '加载元数据失败：$e（可在设置页配置 TMDB 反代镜像或直接使用聚合搜索）',
        );
      }
    }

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

  /// 并发聚合搜索元数据（无 TMDB Key 时依然可检索 Bangumi 动画与三次元剧集）
  Future<List<MediaItem>> search(
    String keyword, {
    MediaCategory category = MediaCategory.all,
  }) async {
    final trimmed = keyword.trim();
    if (trimmed.isEmpty) return const <MediaItem>[];

    final futures = <Future<List<MediaItem>>>[];
    if (tmdbProvider.isConfigured) {
      futures.add(
        tmdbProvider
            .search(trimmed, category: category)
            .catchError((_) => const <MediaItem>[]),
      );
    }
    futures.add(
      bangumiProvider
          .search(trimmed, category: category)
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
          final detailed = await bangumiProvider.fetchSubjectDetail(subjectId);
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

  Future<CatalogPageResult> _safeBangumiDiscover(CatalogFilter filter) async {
    try {
      return await bangumiProvider.discover(filter);
    } catch (e) {
      return CatalogPageResult(
        items: const <MediaItem>[],
        noticeMessage: '无法连接 Bangumi 元数据服务：$e',
      );
    }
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
