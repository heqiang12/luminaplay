import '../../../core/models/media_models.dart';

/// 同一播放源下的聚合分组（将同源多条匹配归并到一个 Tab 下，避免满屏刷屏）
class ProviderMatchGroup {
  const ProviderMatchGroup({
    required this.providerId,
    required this.providerName,
    required this.providerKind,
    required this.matches,
    required this.bestScore,
  });

  final String providerId;
  final String providerName;
  final ProviderKind providerKind;
  final List<ProviderMediaMatch> matches;
  final int bestScore;
}

/// 详情页多源筛选汇总结果
class FilteredMatchResult {
  const FilteredMatchResult({
    required this.relevantMatches,
    required this.weakMatches,
    required this.droppedNoiseCount,
    required this.usedWeakFallback,
  });

  /// 默认展示的高相关结果（按网盘 > 历史 > 相关度排序）
  final List<ProviderMediaMatch> relevantMatches;

  /// 低相关候选（默认折叠，支持用户一键展开查看）
  final List<ProviderMediaMatch> weakMatches;

  /// 被拦截的 CSS/JS/导航栏等明显脏数据条数
  final int droppedNoiseCount;

  /// 当高相关为空时是否已自动回退展示弱匹配
  final bool usedWeakFallback;
}

/// 详情页多源搜索结果降噪、相关性评分与按播放源分组工具：
/// 1. 过滤规则误抓的 CSS/JS 代码片段（`:root {...}`、`@media`、`!function`）与超长网页导航栏文本
/// 2. 识别季数后缀（如「第四季」「Season 2」「S04」），对核心剧名与完整片名做 0~100 相关性评分
/// 3. 将低相关首页推荐自动折叠，并对同播放源内的重复片名去重
class MatchRelevanceFilter {
  const MatchRelevanceFilter._();

  static final RegExp _codeNoiseRe = RegExp(
    r'(:root\s*\{|@media\b|!function\s*\(|function\s*\(|\blocalStorage\b|\bdocument\.|--[a-z]+-[a-z]+:|<script|<style|\}\s*else\s*\{)',
    caseSensitive: false,
  );

  static final RegExp _seasonSuffixRe = RegExp(
    r'(?:第[一二三四五六七八九十百\d]+[季部期话]|season\s*\d+|\bs0?\d+\b)\s*$',
    caseSensitive: false,
  );

  static final RegExp _punctAndSpaceRe = RegExp(
    r'''[\s\p{P}\p{S}]+''',
    unicode: true,
  );

  /// 判断是否为规则误抓的 CSS/JS 代码或网页导航条垃圾文本
  static bool isNoiseTitle(String rawTitle) {
    final t = rawTitle.trim();
    if (t.isEmpty) return true;
    if (_codeNoiseRe.hasMatch(t)) return true;
    if (t.contains('{') && t.contains('}') && t.contains(':')) return true;
    // 网页导航条/整段公告特征：分段过多或含明显导航关键词
    final spaceSegments = t.split(RegExp(r'\s+')).where((s) => s.isNotEmpty).length;
    if (t.length > 55 && spaceSegments >= 8) return true;
    if (t.contains('首页') && (t.contains('公告') || t.contains('导航'))) return true;
    if (t.length > 140) return true;
    return false;
  }

  /// 归一化标题（去标点与空白、转小写）
  static String normalize(String text) {
    return text.toLowerCase().replaceAll(_punctAndSpaceRe, '').trim();
  }

  /// 去除末尾季数后缀得到核心剧名（如「现在就出发 第四季」->「现在就出发」）
  static String extractCoreTitle(String text) {
    final trimmed = text.trim();
    final stripped = trimmed.replaceFirst(_seasonSuffixRe, '').trim();
    return stripped.isNotEmpty ? stripped : trimmed;
  }

  /// 计算候选条目与查询词的相关性得分（0 ~ 100）
  static int scoreMatch({
    required String query,
    required String candidateTitle,
    String originalQuery = '',
  }) {
    final bestPrimary = _scoreAgainst(query, candidateTitle);
    if (originalQuery.trim().isEmpty || originalQuery.trim() == query.trim()) {
      return bestPrimary;
    }
    final altScore = _scoreAgainst(originalQuery, candidateTitle);
    return altScore > bestPrimary ? altScore : bestPrimary;
  }

  static int _scoreAgainst(String query, String candidateTitle) {
    final normQ = normalize(query);
    final normT = normalize(candidateTitle);
    if (normQ.isEmpty || normT.isEmpty) return 0;

    if (normT == normQ) return 100;
    if (normT.contains(normQ)) return 88;
    if (normQ.contains(normT) && normT.length >= 2) return 82;

    final coreQ = normalize(extractCoreTitle(query));
    final coreT = normalize(extractCoreTitle(candidateTitle));
    if (coreQ.length >= 2 && coreT.isNotEmpty) {
      if (coreT == coreQ) return 76;
      if (coreT.contains(coreQ) || (coreQ.contains(coreT) && coreT.length >= 2)) {
        return 68;
      }
    }

    // 字符集合重合率（兼顾简繁差异、译名微调与中英混排）
    final qChars = coreQ.isNotEmpty ? coreQ.runes.toSet() : normQ.runes.toSet();
    final tChars = normT.runes.toSet();
    if (qChars.isEmpty) return 0;
    var overlap = 0;
    for (final c in qChars) {
      if (tChars.contains(c)) overlap++;
    }
    final ratio = overlap / qChars.length;
    if (ratio >= 0.75 && overlap >= 2) return 58;
    if (ratio >= 0.5 && overlap >= 2) return 46;
    return (ratio * 35).round();
  }

  /// 执行完整降噪、去重、相关性分级与排序
  static FilteredMatchResult filterAndSort({
    required List<ProviderMediaMatch> rawMatches,
    required String query,
    String originalTitle = '',
    WatchHistoryEntry? history,
    String? directProviderId,
    String? directProviderItemId,
    int minRelevantScore = 45,
  }) {
    var droppedNoise = 0;
    final deduped = <ProviderMediaMatch>[];
    final seenKeys = <String>{};

    for (final m in rawMatches) {
      final isProtected = m.providerKind == ProviderKind.cloudDrive ||
          (history != null &&
              m.providerId == history.providerId &&
              m.itemId == history.providerItemId) ||
          (directProviderId != null && m.providerId == directProviderId);

      if (!isProtected && isNoiseTitle(m.title)) {
        droppedNoise++;
        continue;
      }

      final dedupKey = '${m.providerId}::${normalize(m.title)}';
      if (!seenKeys.add(dedupKey)) continue;
      deduped.add(m);
    }

    final scores = <ProviderMediaMatch, int>{};
    final relevant = <ProviderMediaMatch>[];
    final weak = <ProviderMediaMatch>[];

    for (final m in deduped) {
      final isCloud = m.providerKind == ProviderKind.cloudDrive;
      final isExactHist = history != null &&
          m.providerId == history.providerId &&
          m.itemId == history.providerItemId;
      final isDirect = directProviderId != null &&
          m.providerId == directProviderId &&
          (directProviderItemId == null || m.itemId == directProviderItemId);

      final score = scoreMatch(
        query: query,
        candidateTitle: m.title,
        originalQuery: originalTitle,
      );
      scores[m] = score;

      if (isCloud || isExactHist || isDirect || score >= minRelevantScore) {
        relevant.add(m);
      } else {
        weak.add(m);
      }
    }

    int compareMatches(ProviderMediaMatch a, ProviderMediaMatch b) {
      final aCloud = a.providerKind == ProviderKind.cloudDrive ? 0 : 1;
      final bCloud = b.providerKind == ProviderKind.cloudDrive ? 0 : 1;
      if (aCloud != bCloud) return aCloud.compareTo(bCloud);

      if (history != null) {
        final aExactHist =
            (a.providerId == history.providerId && a.itemId == history.providerItemId) ? 0 : 1;
        final bExactHist =
            (b.providerId == history.providerId && b.itemId == history.providerItemId) ? 0 : 1;
        if (aExactHist != bExactHist) return aExactHist.compareTo(bExactHist);

        final aLast = a.providerId == history.providerId ? 0 : 1;
        final bLast = b.providerId == history.providerId ? 0 : 1;
        if (aLast != bLast) return aLast.compareTo(bLast);
      }

      final scoreDiff = (scores[b] ?? 0).compareTo(scores[a] ?? 0);
      if (scoreDiff != 0) return scoreDiff;
      return a.title.length.compareTo(b.title.length);
    }

    relevant.sort(compareMatches);
    weak.sort(compareMatches);

    if (relevant.isEmpty && weak.isNotEmpty) {
      return FilteredMatchResult(
        relevantMatches: weak.take(12).toList(),
        weakMatches: const <ProviderMediaMatch>[],
        droppedNoiseCount: droppedNoise,
        usedWeakFallback: true,
      );
    }

    return FilteredMatchResult(
      relevantMatches: relevant,
      weakMatches: weak,
      droppedNoiseCount: droppedNoise,
      usedWeakFallback: false,
    );
  }

  /// 按播放源（providerId）分组，保持每组内已排好的相关性顺序，并按组内最高分排序
  static List<ProviderMatchGroup> groupByProvider({
    required List<ProviderMediaMatch> matches,
    required String query,
    String originalTitle = '',
  }) {
    final map = <String, List<ProviderMediaMatch>>{};
    final order = <String>[];

    for (final m in matches) {
      if (!map.containsKey(m.providerId)) {
        map[m.providerId] = <ProviderMediaMatch>[];
        order.add(m.providerId);
      }
      map[m.providerId]!.add(m);
    }

    return order.map((pid) {
      final list = map[pid]!;
      var best = 0;
      for (final m in list) {
        final s = scoreMatch(
          query: query,
          candidateTitle: m.title,
          originalQuery: originalTitle,
        );
        if (s > best) best = s;
      }
      return ProviderMatchGroup(
        providerId: pid,
        providerName: list.first.providerName,
        providerKind: list.first.providerKind,
        matches: list,
        bestScore: best,
      );
    }).toList();
  }
}
