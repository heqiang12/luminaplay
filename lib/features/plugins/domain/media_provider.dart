import '../../../core/models/media_models.dart';

/// 播放源站内分类条目（如 CMS `type_id`/`type_name`、T4 `class`、DRPY `class_name`/`class_url`）
class ProviderCategory {
  const ProviderCategory({
    required this.id,
    required this.name,
  });

  final String id;
  final String name;
}

/// 播放源分类直览分页结果（返回条目已带真实源标识，CMS 等引擎还会附带完整线路与选集）
class ProviderBrowsePage {
  const ProviderBrowsePage({
    required this.items,
    this.page = 1,
    this.hasMore = false,
  });

  final List<ProviderMediaMatch> items;
  final int page;
  final bool hasMore;
}

/// 统一播放源抽象接口：
/// 在线规则插件（CMS JSON / XPath / T4 / JS）与网盘挂载源（AList / WebDAV）均实现同一契约，
/// 上层详情页、搜索页与播放器完全无感知差异。
abstract class MediaProvider {
  String get id;
  String get name;
  ProviderKind get kind;
  int get priority;

  /// 按关键词检索该源下匹配的资源（可预先附带线路，也可延后至 getDetail 拉取）
  Future<List<ProviderMediaMatch>> search(String keyword);

  /// 拉取该资源的完整线路与分集列表
  Future<ProviderMediaMatch> getDetail(ProviderMediaMatch baseMatch);

  /// 按单集标识实时解析最终可播放流（带鉴权/防盗链 Headers）
  Future<PlayStream> resolvePlayStream(
    EpisodeItem episode, {
    ProviderMediaMatch? match,
  });
}

/// 支持「按源直览分类片单」的可选扩展接口（CMS JSON/XML、TVBox T4、跨平台 JS、内置开源影院均实现）
abstract interface class BrowsableMediaProvider implements MediaProvider {
  /// 拉取该播放源的原生分类列表（通常首项为 id='' 的「最新更新」）
  Future<List<ProviderCategory>> fetchCategories();

  /// 按分类 ID 与页码拉取该源真实存在的片单列表
  Future<ProviderBrowsePage> browseCategory({
    String categoryId = '',
    int page = 1,
  });
}
