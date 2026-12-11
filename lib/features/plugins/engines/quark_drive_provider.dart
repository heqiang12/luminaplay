import '../../../core/models/media_models.dart';
import '../../../core/utils/formatters.dart';
import '../domain/media_provider.dart';
import 'quark_cloud_client.dart';

/// 个人夸克网盘直连播放源（无需 AList/WebDAV 服务器，直连夸克官方 API）：
/// - 详情页自动置顶检索个人网盘里的影视文件
/// - 「片源直览」自动按个人网盘一级目录浏览视频
/// - 历史记录仅存 `quark://file/{fid}` 稳定标识，播前实时换取 VIP 满速原画直链
class QuarkDriveProvider implements BrowsableMediaProvider {
  QuarkDriveProvider({
    required this.client,
    this.mountId = 'quark_native_default',
    this.mountName = '我的夸克网盘',
    this.rootFolderFid = '0',
  });

  final QuarkCloudClient client;
  final String mountId;
  final String mountName;
  final String rootFolderFid;

  @override
  String get id => 'cloud:$mountId';

  @override
  String get name => mountName;

  @override
  ProviderKind get kind => ProviderKind.cloudDrive;

  /// 个人夸克网盘享有最高置顶优先级（排在在线源前）
  @override
  int get priority => 8;

  @override
  Future<List<ProviderCategory>> fetchCategories() async {
    final categories = <ProviderCategory>[
      ProviderCategory(id: rootFolderFid, name: '全部目录'),
    ];
    if (!client.hasCookie) return categories;

    try {
      final items = await client.listFolder(pdirFid: rootFolderFid, page: 1, size: 100);
      for (final item in items) {
        if (!item.isDir) continue;
        if (item.fileName == client.tempFolderName) continue;
        categories.add(ProviderCategory(id: item.fid, name: item.fileName));
      }
    } catch (_) {
      // 忽略临时网络异常
    }
    return categories;
  }

  @override
  Future<ProviderBrowsePage> browseCategory({
    String categoryId = '',
    int page = 1,
  }) async {
    if (!client.hasCookie) {
      return ProviderBrowsePage(items: const <ProviderMediaMatch>[], page: page);
    }
    final targetFid = categoryId.trim().isEmpty ? rootFolderFid : categoryId.trim();
    final items = await client.listFolder(pdirFid: targetFid, page: page, size: 60);
    final videos = items
        .where((e) => !e.isDir && MediaFilenameParser.isVideoFile(e.fileName))
        .toList();

    // 若所选目录首层只有子目录（例如剧集分季目录），自动展开一层子目录中的视频
    if (videos.isEmpty && page == 1) {
      final subDirs = items
          .where((e) => e.isDir && e.fileName != client.tempFolderName)
          .take(8)
          .toList();
      for (final dir in subDirs) {
        try {
          final children = await client.listFolder(pdirFid: dir.fid, page: 1, size: 50);
          for (final c in children) {
            if (!c.isDir && MediaFilenameParser.isVideoFile(c.fileName)) {
              videos.add(
                QuarkFileItem(
                  fid: c.fid,
                  fileName: c.fileName,
                  isDir: false,
                  size: c.size,
                  folderPath: dir.fileName,
                  updatedAt: c.updatedAt,
                ),
              );
            }
          }
        } catch (_) {}
      }
    }

    final grouped = _groupVideosToMatches(videos);
    return ProviderBrowsePage(
      items: grouped,
      page: page,
      hasMore: items.length >= 60,
    );
  }

  @override
  Future<List<ProviderMediaMatch>> search(String keyword) async {
    final trimmed = keyword.trim();
    if (trimmed.isEmpty || !client.hasCookie) {
      return const <ProviderMediaMatch>[];
    }
    final files = await client.searchPersonalDrive(trimmed);
    if (files.isEmpty) return const <ProviderMediaMatch>[];
    return _groupVideosToMatches(files);
  }

  @override
  Future<ProviderMediaMatch> getDetail(ProviderMediaMatch baseMatch) async {
    return baseMatch;
  }

  @override
  Future<PlayStream> resolvePlayStream(
    EpisodeItem episode, {
    ProviderMediaMatch? match,
  }) {
    return client.resolveEpisodePlayStream(episode);
  }

  List<ProviderMediaMatch> _groupVideosToMatches(List<QuarkFileItem> files) {
    final byTitle = <String, List<QuarkFileItem>>{};
    for (final file in files) {
      final parsed = MediaFilenameParser.parse(file.fileName);
      final titleKey = parsed.cleanTitle.isNotEmpty
          ? parsed.cleanTitle
          : (file.folderPath.isNotEmpty ? file.folderPath : file.fileName);
      byTitle.putIfAbsent(titleKey, () => <QuarkFileItem>[]).add(file);
    }

    final matches = <ProviderMediaMatch>[];
    for (final entry in byTitle.entries) {
      final list = List<QuarkFileItem>.from(entry.value)
        ..sort((a, b) {
          final pa = MediaFilenameParser.parse(a.fileName);
          final pb = MediaFilenameParser.parse(b.fileName);
          if (pa.season != pb.season) return pa.season.compareTo(pb.season);
          if (pa.episode != pb.episode) return pa.episode.compareTo(pb.episode);
          return a.fileName.compareTo(b.fileName);
        });

      final episodes = <EpisodeItem>[];
      var idx = 1;
      for (final file in list) {
        final parsed = MediaFilenameParser.parse(file.fileName);
        final uri = QuarkCloudClient.encodePersonalFileUri(file.fid);
        final epNum = parsed.episode > 0 ? parsed.episode : idx;
        final qualityTag = parsed.quality.isNotEmpty ? ' [${parsed.quality}]' : '';
        final epTitle = list.length == 1
            ? '${entry.key}$qualityTag'
            : (parsed.episode > 0
                ? '第${parsed.episode}集$qualityTag'
                : '${file.fileName}$qualityTag');
        episodes.add(
          EpisodeItem(
            index: epNum,
            id: uri,
            title: epTitle,
            playUrl: uri,
            season: parsed.season,
            quality: parsed.quality,
          ),
        );
        idx++;
      }

      matches.add(
        ProviderMediaMatch(
          providerId: id,
          providerName: name,
          providerKind: ProviderKind.cloudDrive,
          itemId: 'quark_group:${entry.key}',
          title: entry.key,
          remarks: '夸克个人盘 · ${episodes.length} 个视频',
          routes: <PlayRoute>[
            PlayRoute(name: '夸克原画', episodes: episodes),
          ],
        ),
      );
    }
    return matches;
  }
}

/// 夸克分享直连虚拟播放源（供「粘贴任意夸克分享链接直看」与观看历史精确续播使用，不参与普通关键词搜索）
class QuarkShareDirectProvider implements MediaProvider {
  QuarkShareDirectProvider({required this.client});

  static const String providerId = 'quark:share';

  final QuarkCloudClient client;

  @override
  String get id => providerId;

  @override
  String get name => '夸克分享直连';

  @override
  ProviderKind get kind => ProviderKind.cloudDrive;

  @override
  int get priority => 9;

  @override
  Future<List<ProviderMediaMatch>> search(String keyword) async =>
      const <ProviderMediaMatch>[];

  @override
  Future<ProviderMediaMatch> getDetail(ProviderMediaMatch baseMatch) async {
    if (baseMatch.routes.isNotEmpty) return baseMatch;
    final ref = QuarkCloudClient.parseShareUrl(baseMatch.itemId);
    if (ref == null) return baseMatch;
    final routes = await client.expandShareToRoutes(ref.canonicalUrl, passcode: ref.passcode);
    return baseMatch.copyWith(routes: routes);
  }

  @override
  Future<PlayStream> resolvePlayStream(
    EpisodeItem episode, {
    ProviderMediaMatch? match,
  }) {
    return client.resolveEpisodePlayStream(episode);
  }
}
