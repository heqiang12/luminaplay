import '../../../core/models/media_models.dart';
import '../domain/media_provider.dart';
import '../domain/plugin_models.dart';

/// 内置静态直连片源引擎（用于开源公共版权影院 / 本地测试验证，零外部刮削依赖）
class StaticCatalogPluginEngine implements BrowsableMediaProvider {
  StaticCatalogPluginEngine({required this.manifest});

  final PluginManifest manifest;

  @override
  String get id => manifest.id;

  @override
  String get name => manifest.name;

  @override
  ProviderKind get kind => ProviderKind.plugin;

  @override
  int get priority => manifest.priority;

  @override
  Future<List<ProviderMediaMatch>> search(String keyword) async {
    final trimmed = keyword.trim().toLowerCase();
    if (trimmed.isEmpty) return const <ProviderMediaMatch>[];

    final rawItems = manifest.config['items'] as List<dynamic>? ?? const <dynamic>[];
    final results = <ProviderMediaMatch>[];
    final wildcardMatch =
        trimmed == '开源' || trimmed == '测试' || trimmed == 'open' || trimmed == 'demo';

    for (final raw in rawItems) {
      if (raw is! Map<String, dynamic>) continue;
      final title = (raw['title'] ?? '').toString().trim();
      final aliases = (raw['aliases'] as List<dynamic>? ?? const <dynamic>[])
          .map((e) => e.toString().toLowerCase())
          .toList();
      if (title.isEmpty) continue;

      final matched = wildcardMatch ||
          title.toLowerCase().contains(trimmed) ||
          trimmed.contains(title.toLowerCase()) ||
          aliases.any((a) => a.contains(trimmed) || trimmed.contains(a));
      if (!matched) continue;

      results.add(_parseItem(raw));
    }
    return results;
  }

  @override
  Future<List<ProviderCategory>> fetchCategories() async {
    return const <ProviderCategory>[
      ProviderCategory(id: '', name: '最新更新'),
      ProviderCategory(id: 'movie', name: '开源电影'),
    ];
  }

  @override
  Future<ProviderBrowsePage> browseCategory({
    String categoryId = '',
    int page = 1,
  }) async {
    if (page > 1) {
      return ProviderBrowsePage(items: const <ProviderMediaMatch>[], page: page, hasMore: false);
    }
    final rawItems = manifest.config['items'] as List<dynamic>? ?? const <dynamic>[];
    final items = rawItems.whereType<Map<String, dynamic>>().map(_parseItem).toList();
    return ProviderBrowsePage(items: items, page: 1, hasMore: false);
  }

  @override
  Future<ProviderMediaMatch> getDetail(ProviderMediaMatch baseMatch) async => baseMatch;

  @override
  Future<PlayStream> resolvePlayStream(
    EpisodeItem episode, {
    ProviderMediaMatch? match,
  }) async {
    final url = episode.playUrl.isNotEmpty ? episode.playUrl : episode.id;
    if (url.trim().isEmpty) {
      throw Exception('剧集「${episode.title}」缺少播放地址');
    }
    return PlayStream(
      url: url.trim(),
      headers: manifest.playHeaders,
      title: episode.title,
      quality: episode.quality,
    );
  }

  ProviderMediaMatch _parseItem(Map<String, dynamic> raw) {
    final rawRoutes = raw['routes'] as List<dynamic>? ?? const <dynamic>[];
    final routes = <PlayRoute>[];

    for (final r in rawRoutes) {
      if (r is! Map<String, dynamic>) continue;
      final routeName = (r['name'] ?? '默认线路').toString();
      final rawEps = r['episodes'] as List<dynamic>? ?? const <dynamic>[];
      final eps = <EpisodeItem>[];
      var idx = 1;
      for (final e in rawEps) {
        if (e is! Map<String, dynamic>) continue;
        final url = (e['url'] ?? '').toString().trim();
        if (url.isEmpty) continue;
        eps.add(
          EpisodeItem(
            index: (e['index'] is int) ? e['index'] as int : idx,
            id: (e['id'] ?? '$routeName:$idx').toString(),
            title: (e['title'] ?? '第$idx集').toString(),
            playUrl: url,
            quality: (e['quality'] ?? '').toString(),
          ),
        );
        idx++;
      }
      if (eps.isNotEmpty) {
        routes.add(PlayRoute(name: routeName, episodes: eps));
      }
    }

    return ProviderMediaMatch(
      providerId: manifest.id,
      providerName: manifest.name,
      providerKind: ProviderKind.plugin,
      itemId: (raw['id'] ?? raw['title']).toString(),
      title: (raw['title'] ?? '').toString(),
      posterUrl: (raw['poster'] ?? '').toString(),
      remarks: (raw['remarks'] ?? '').toString(),
      year: (raw['year'] ?? '').toString(),
      routes: routes,
    );
  }
}
