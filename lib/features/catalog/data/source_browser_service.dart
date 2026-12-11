import 'dart:async';

import '../../../core/models/media_models.dart';
import '../../detail/domain/match_relevance_filter.dart';
import '../../plugins/domain/media_provider.dart';

/// 分组聚合片源直览：统一语义大类
enum SourceSemanticCategory {
  latest('latest', '最新'),
  movie('movie', '电影'),
  tv('tv', '电视剧'),
  anime('anime', '动漫'),
  variety('variety', '综艺'),
  documentary('documentary', '纪录片'),
  shortDrama('short_drama', '短剧');

  const SourceSemanticCategory(this.code, this.label);

  final String code;
  final String label;
}

/// 分组聚合片源直览：统一语义细分标签（题材 / 地区）
enum SourceSemanticTag {
  all('all', '全部'),
  comedy('comedy', '喜剧'),
  action('action', '动作'),
  scifi('scifi', '科幻'),
  mystery('mystery', '悬疑'),
  romance('romance', '爱情'),
  horror('horror', '恐怖'),
  domestic('domestic', '国产'),
  hkTw('hk_tw', '港台'),
  jpKr('jp_kr', '日韩'),
  west('west', '欧美');

  const SourceSemanticTag(this.code, this.label);

  final String code;
  final String label;
}

/// 片源直览单条结果（自带原始 `ProviderMediaMatch`，点击可 0 等待直达选集）
class SourceBrowseEntry {
  const SourceBrowseEntry({
    required this.match,
    required this.mediaItem,
  });

  final ProviderMediaMatch match;
  final MediaItem mediaItem;
}

/// 片源直览分页汇总
class SourceBrowseResult {
  const SourceBrowseResult({
    required this.entries,
    this.page = 1,
    this.hasMore = false,
    this.activeSourceCount = 0,
    this.noticeMessage,
  });

  final List<SourceBrowseEntry> entries;
  final int page;
  final bool hasMore;
  final int activeSourceCount;
  final String? noticeMessage;
}

/// 将统一语义大类与细分标签映射到各播放源原生分类 ID（如「喜剧片」「国产剧」「大陆综艺」）
class SourceCategoryMatcher {
  const SourceCategoryMatcher._();

  static const Map<SourceSemanticCategory, List<String>> _categoryKeywords =
      <SourceSemanticCategory, List<String>>{
    SourceSemanticCategory.movie: <String>['电影', '动作片', '喜剧片', '科幻片', '爱情片', '剧情片', '恐怖片', '战争片', '开源电影'],
    SourceSemanticCategory.tv: <String>['电视剧', '连续剧', '国产剧', '大陆剧', '欧美剧', '韩剧', '日剧', '港剧', '台剧', '剧集'],
    SourceSemanticCategory.anime: <String>['动漫', '动画', '番剧', '国漫', '日漫', '欧美动漫'],
    SourceSemanticCategory.variety: <String>['综艺', '真人秀', '脱口秀'],
    SourceSemanticCategory.documentary: <String>['纪录片', '记录片', '纪实'],
    SourceSemanticCategory.shortDrama: <String>['短剧', '微短剧', '爽剧'],
  };

  static const Map<SourceSemanticTag, List<String>> _tagKeywords =
      <SourceSemanticTag, List<String>>{
    SourceSemanticTag.comedy: <String>['喜剧'],
    SourceSemanticTag.action: <String>['动作', '武侠', '冒险'],
    SourceSemanticTag.scifi: <String>['科幻', '奇幻', '魔幻'],
    SourceSemanticTag.mystery: <String>['悬疑', '犯罪', '惊悚', '推理'],
    SourceSemanticTag.romance: <String>['爱情', '言情', '恋爱'],
    SourceSemanticTag.horror: <String>['恐怖', '惊悚', '灵异'],
    SourceSemanticTag.domestic: <String>['国产', '大陆', '内地', '中国', '华语'],
    SourceSemanticTag.hkTw: <String>['港剧', '台剧', '香港', '台湾', '港台'],
    SourceSemanticTag.jpKr: <String>['日剧', '韩剧', '日本', '韩国', '日韩', '日漫'],
    SourceSemanticTag.west: <String>['欧美', '美剧', '英剧', '美国', '英国'],
  };

  /// 从源的原生分类列表里找出最匹配的 `categoryId`；若无匹配则返回 `null`（跳过该源避免混入无关片）
  static String? resolveCategoryId(
    List<ProviderCategory> nativeCategories, {
    required SourceSemanticCategory category,
    required SourceSemanticTag tag,
  }) {
    if (category == SourceSemanticCategory.latest && tag == SourceSemanticTag.all) {
      return '';
    }

    final nonRoot = nativeCategories.where((c) => c.id.isNotEmpty).toList();
    if (nonRoot.isEmpty) return null;

    final catKws = _categoryKeywords[category] ?? const <String>[];
    final tagKws = _tagKeywords[tag] ?? const <String>[];

    String? bestId;
    var bestScore = 0;

    for (final c in nonRoot) {
      final name = c.name.trim();
      var catHit = false;
      var tagHit = false;
      var score = 0;

      if (catKws.isNotEmpty) {
        for (var i = 0; i < catKws.length; i++) {
          if (name.contains(catKws[i])) {
            catHit = true;
            // 排在前面的主类名称（如「电影」「电视剧」「动漫」）权重更高
            score += (i == 0 ? 40 : 25);
            if (name == catKws[i]) score += 15;
            break;
          }
        }
      }

      if (tagKws.isNotEmpty) {
        for (final kw in tagKws) {
          if (name.contains(kw)) {
            tagHit = true;
            score += 55;
            break;
          }
        }
      }

      // 同时选了大类与细分标签时：必须命中细分标签，且大类匹配时额外加分（例如「电影 + 喜剧」优先选「喜剧片」）
      if (tag != SourceSemanticTag.all) {
        if (!tagHit) continue;
        if (category == SourceSemanticCategory.movie && name.endsWith('片')) {
          score += 20;
        } else if (category == SourceSemanticCategory.tv && name.endsWith('剧')) {
          score += 20;
        } else if (category != SourceSemanticCategory.latest && !catHit) {
          // 如果该源分类明确属于其它互斥大类（比如选了电影+国产，但分类是「国产动漫」/「大陆综艺」），跳过
          if (_belongsToOtherCategory(name, category)) continue;
        }
      } else {
        if (!catHit) continue;
      }

      if (score > bestScore) {
        bestScore = score;
        bestId = c.id;
      }
    }

    return bestId;
  }

  static bool _belongsToOtherCategory(String name, SourceSemanticCategory desired) {
    for (final entry in _categoryKeywords.entries) {
      if (entry.key == desired) continue;
      final primary = entry.value.first;
      if (name.contains(primary)) return true;
    }
    return false;
  }
}

/// 跨源「片源直览」核心服务（支持单源原生全部分类直览 + 分组多源语义聚合直览）
class SourceBrowserService {
  final Map<String, List<ProviderCategory>> _categoryCache = <String, List<ProviderCategory>>{};

  void clearCache() => _categoryCache.clear();

  /// 获取单个播放源的原生分类列表（带会话级内存缓存）
  Future<List<ProviderCategory>> getCategories(BrowsableMediaProvider provider) async {
    final cached = _categoryCache[provider.id];
    if (cached != null && cached.isNotEmpty) return cached;

    final fetched = await provider.fetchCategories().timeout(const Duration(seconds: 10));
    if (fetched.isNotEmpty) {
      _categoryCache[provider.id] = fetched;
    }
    return fetched;
  }

  /// 单源原生分类直览
  Future<SourceBrowseResult> browseSingleSource({
    required BrowsableMediaProvider provider,
    String categoryId = '',
    int page = 1,
  }) async {
    final res = await provider
        .browseCategory(categoryId: categoryId, page: page)
        .timeout(const Duration(seconds: 12));
    final entries = res.items
        .where((m) => !MatchRelevanceFilter.isNoiseTitle(m.title))
        .map(_toBrowseEntry)
        .toList();
    return SourceBrowseResult(
      entries: entries,
      page: res.page,
      hasMore: res.hasMore,
      activeSourceCount: 1,
    );
  }

  /// 分组多源并发语义聚合直览（仅查询所选分组内的源，按语义分类精确映射并去重交错合并）
  Future<SourceBrowseResult> browseGroup({
    required List<BrowsableMediaProvider> providers,
    required SourceSemanticCategory category,
    required SourceSemanticTag tag,
    int page = 1,
  }) async {
    if (providers.isEmpty) {
      return const SourceBrowseResult(
        entries: <SourceBrowseEntry>[],
        noticeMessage: '当前分组下暂无支持分类直览的已启用源（CMS / T4 / JS 源支持直览）',
      );
    }

    final futures = providers.map((provider) async {
      try {
        String? targetCatId = '';
        if (category != SourceSemanticCategory.latest || tag != SourceSemanticTag.all) {
          final nativeCats = await getCategories(provider);
          targetCatId = SourceCategoryMatcher.resolveCategoryId(
            nativeCats,
            category: category,
            tag: tag,
          );
          if (targetCatId == null) {
            return const ProviderBrowsePage(items: <ProviderMediaMatch>[]);
          }
        }
        return await provider
            .browseCategory(categoryId: targetCatId, page: page)
            .timeout(const Duration(seconds: 12));
      } catch (_) {
        return const ProviderBrowsePage(items: <ProviderMediaMatch>[]);
      }
    });

    final pages = await Future.wait(futures);
    final nonEmptyLists = <List<ProviderMediaMatch>>[];
    var anyHasMore = false;
    for (final p in pages) {
      if (p.hasMore) anyHasMore = true;
      final cleaned = p.items.where((m) => !MatchRelevanceFilter.isNoiseTitle(m.title)).toList();
      if (cleaned.isNotEmpty) {
        nonEmptyLists.add(cleaned);
      }
    }

    // 轮询交错合并 + 按归一化片名去重，让各源内容均匀呈现
    final merged = <SourceBrowseEntry>[];
    final seenTitles = <String>{};
    var maxLen = 0;
    for (final list in nonEmptyLists) {
      if (list.length > maxLen) maxLen = list.length;
    }
    for (var i = 0; i < maxLen; i++) {
      for (final list in nonEmptyLists) {
        if (i >= list.length) continue;
        final m = list[i];
        final key = MatchRelevanceFilter.normalize(m.title);
        if (key.isEmpty || !seenTitles.add(key)) continue;
        merged.add(_toBrowseEntry(m));
      }
    }

    return SourceBrowseResult(
      entries: merged,
      page: page,
      hasMore: anyHasMore && merged.isNotEmpty,
      activeSourceCount: nonEmptyLists.length,
      noticeMessage: merged.isEmpty
          ? '所选源在该分类下暂无内容，可切换其他分类或切换至「单源模式」查看该源全部分类'
          : null,
    );
  }

  static SourceBrowseEntry _toBrowseEntry(ProviderMediaMatch m) {
    return SourceBrowseEntry(
      match: m,
      mediaItem: MediaItem(
        uid: 'src:${m.providerId}:${m.itemId}',
        category: _inferMediaCategory(m),
        title: m.title,
        posterUrl: m.posterUrl,
        year: m.year,
        overview: m.remarks.isNotEmpty ? '来源：${m.providerName} · ${m.remarks}' : '来源：${m.providerName}',
        genres: <String>[
          m.providerName,
          if (m.remarks.isNotEmpty) m.remarks,
        ],
        totalEpisodes: m.totalEpisodesCount > 0 ? m.totalEpisodesCount : null,
        metadataSource: m.providerName,
        directProviderId: m.providerId,
        directProviderItemId: m.itemId,
      ),
    );
  }

  static MediaCategory _inferMediaCategory(ProviderMediaMatch m) {
    final text = '${m.title} ${m.remarks}'.toLowerCase();
    if (text.contains('动漫') || text.contains('番')) return MediaCategory.anime;
    if (text.contains('期') || text.contains('综艺')) return MediaCategory.variety;
    if (m.totalEpisodesCount > 1 || text.contains('集')) return MediaCategory.tv;
    return MediaCategory.movie;
  }
}
