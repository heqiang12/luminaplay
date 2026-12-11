import '../../../core/models/media_models.dart';

/// 统一播放源抽象接口：
/// 在线规则插件（CMS JSON / XPath）与网盘挂载源（AList / WebDAV / 未来夸克原生）均实现同一契约，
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
