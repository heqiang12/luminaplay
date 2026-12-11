import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:xml/xml.dart';

import '../../../core/models/media_models.dart';
import '../../../core/utils/formatters.dart';
import '../domain/media_provider.dart';

/// AList / OpenList / 标准 WebDAV 网盘兼容适配器：
/// - 将网盘影视文件统一接入 MediaProvider 体系（详情页自动置顶）
/// - 支持 WebDAV PROPFIND 浏览与 AList API 搜索/直链换取
/// - 内置文件名季集与画质刮削（MediaFilenameParser），历史记录仅存路径不存过期直链
class WebDavAlistProvider implements MediaProvider {
  WebDavAlistProvider({
    required this.mount,
    required this.dio,
  });

  final CloudMountConfig mount;
  final Dio dio;

  @override
  String get id => 'cloud:${mount.id}';

  @override
  String get name => mount.name;

  @override
  ProviderKind get kind => ProviderKind.cloudDrive;

  /// 网盘挂载源默认高优先级（数值越小越靠前）
  @override
  int get priority => 10;

  Map<String, String> get _authHeaders {
    if (mount.protocol == CloudMountProtocol.alistApi) {
      if (mount.secretToken.trim().isEmpty) return const <String, String>{};
      return <String, String>{'Authorization': mount.secretToken.trim()};
    }
    if (mount.username.isNotEmpty || mount.secretToken.isNotEmpty) {
      final token = base64Encode(utf8.encode('${mount.username}:${mount.secretToken}'));
      return <String, String>{'Authorization': 'Basic $token'};
    }
    return const <String, String>{};
  }

  String get _cleanBaseUrl => mount.baseUrl.replaceAll(RegExp(r'/+$'), '');

  /// 连通性自检（供片库/网盘配置页测试服务器可用性）
  Future<bool> testConnection() async {
    try {
      if (mount.protocol == CloudMountProtocol.alistApi) {
        final res = await dio.post<dynamic>(
          '$_cleanBaseUrl/api/fs/list',
          data: <String, dynamic>{
            'path': mount.rootPath.isEmpty ? '/' : mount.rootPath,
            'page': 1,
            'per_page': 5,
          },
          options: Options(headers: _authHeaders),
        );
        return res.statusCode == 200 &&
            res.data is Map<String, dynamic> &&
            (res.data as Map<String, dynamic>)['code'] == 200;
      }
      final url = _joinUrl(_cleanBaseUrl, mount.rootPath);
      final res = await dio.request<dynamic>(
        url,
        options: Options(
          method: 'PROPFIND',
          headers: <String, dynamic>{..._authHeaders, 'Depth': '0'},
        ),
      );
      return res.statusCode == 207 || res.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<List<ProviderMediaMatch>> search(String keyword) async {
    final trimmed = keyword.trim();
    if (trimmed.isEmpty || mount.baseUrl.trim().isEmpty) {
      return const <ProviderMediaMatch>[];
    }

    if (mount.protocol == CloudMountProtocol.alistApi) {
      return _searchAlist(trimmed);
    }
    if (mount.protocol == CloudMountProtocol.webdav) {
      return _searchWebDav(trimmed);
    }
    // quark_native 预留协议扩展位
    return const <ProviderMediaMatch>[];
  }

  @override
  Future<ProviderMediaMatch> getDetail(ProviderMediaMatch baseMatch) async {
    return baseMatch;
  }

  @override
  Future<PlayStream> resolvePlayStream(
    EpisodeItem episode, {
    ProviderMediaMatch? match,
  }) async {
    if (mount.protocol == CloudMountProtocol.alistApi) {
      // AList 每次播前实时调用 /api/fs/get 换取最新直链，绝不依赖历史过期 URL
      final res = await dio.post<dynamic>(
        '$_cleanBaseUrl/api/fs/get',
        data: <String, dynamic>{'path': episode.id},
        options: Options(headers: _authHeaders),
      );
      if (res.statusCode == 200 && res.data is Map<String, dynamic>) {
        final data = (res.data as Map<String, dynamic>)['data'];
        if (data is Map<String, dynamic>) {
          final rawUrl = (data['raw_url'] ?? '').toString().trim();
          if (rawUrl.isNotEmpty) {
            return PlayStream(
              url: rawUrl,
              headers: _authHeaders,
              title: episode.title,
              quality: episode.quality,
            );
          }
        }
      }
      throw Exception('AList 获取文件直链失败：${episode.id}');
    }

    // WebDAV 直接构造带 Basic Auth 的资源 URL，由 libmpv 原生流式 Range 播放
    final streamUrl = episode.playUrl.isNotEmpty
        ? episode.playUrl
        : _joinUrl(_cleanBaseUrl, episode.id);
    return PlayStream(
      url: streamUrl,
      headers: _authHeaders,
      title: episode.title,
      quality: episode.quality,
    );
  }

  Future<List<ProviderMediaMatch>> _searchAlist(String keyword) async {
    final res = await dio.post<dynamic>(
      '$_cleanBaseUrl/api/fs/search',
      data: <String, dynamic>{
        'parent': mount.rootPath.isEmpty ? '/' : mount.rootPath,
        'keywords': keyword,
        'scope': 2, // 仅搜文件
        'page': 1,
        'per_page': 50,
      },
      options: Options(headers: _authHeaders),
    );
    if (res.statusCode != 200 || res.data is! Map<String, dynamic>) {
      return const <ProviderMediaMatch>[];
    }

    final data = (res.data as Map<String, dynamic>)['data'];
    final content = (data is Map<String, dynamic> ? data['content'] : null) as List<dynamic>? ??
        const <dynamic>[];

    final files = <_CloudVideoFile>[];
    for (final item in content) {
      if (item is! Map<String, dynamic>) continue;
      if (item['is_dir'] == true) continue;
      final fileName = (item['name'] ?? '').toString();
      if (!MediaFilenameParser.isVideoFile(fileName)) continue;
      final parent = (item['parent'] ?? '/').toString().replaceAll(RegExp(r'/+$'), '');
      final fullPath = '$parent/$fileName';
      files.add(_CloudVideoFile(fileName: fileName, relativePath: fullPath, playUrl: ''));
    }

    return _groupFilesToMatches(files, fallbackTitle: keyword);
  }

  Future<List<ProviderMediaMatch>> _searchWebDav(String keyword) async {
    final files = await _listWebDavVideos(mount.rootPath, maxDepth: 2);
    final lowerKeyword = keyword.toLowerCase();
    final matched = files.where((f) {
      final parsed = MediaFilenameParser.parse(f.fileName);
      return f.fileName.toLowerCase().contains(lowerKeyword) ||
          f.relativePath.toLowerCase().contains(lowerKeyword) ||
          parsed.cleanTitle.toLowerCase().contains(lowerKeyword);
    }).toList();

    return _groupFilesToMatches(matched, fallbackTitle: keyword);
  }

  Future<List<_CloudVideoFile>> _listWebDavVideos(
    String path, {
    required int maxDepth,
  }) async {
    final targetUrl = _joinUrl(_cleanBaseUrl, path);
    final res = await dio.request<String>(
      targetUrl,
      options: Options(
        method: 'PROPFIND',
        headers: <String, dynamic>{..._authHeaders, 'Depth': '1'},
        responseType: ResponseType.plain,
      ),
    );
    if ((res.statusCode != 207 && res.statusCode != 200) || res.data == null) {
      return const <_CloudVideoFile>[];
    }

    final xmlDoc = XmlDocument.parse(res.data!);
    final responses = xmlDoc.findAllElements('response', namespaceUri: '*');
    final targetPathNormalized = Uri.parse(targetUrl).path.replaceAll(RegExp(r'/+$'), '');

    final videos = <_CloudVideoFile>[];
    final subDirs = <String>[];

    for (final resp in responses) {
      final hrefNode = resp.findAllElements('href', namespaceUri: '*').firstOrNull;
      if (hrefNode == null) continue;
      final hrefRaw = hrefNode.innerText.trim();
      final decodedPath = Uri.decodeComponent(Uri.parse(hrefRaw).path);
      final normalized = decodedPath.replaceAll(RegExp(r'/+$'), '');
      if (normalized == targetPathNormalized) continue; // 跳过当前目录本身

      final isCollection = resp.findAllElements('collection', namespaceUri: '*').isNotEmpty;
      if (isCollection) {
        if (maxDepth > 1) subDirs.add(decodedPath);
        continue;
      }

      final segments = normalized.split('/').where((s) => s.isNotEmpty).toList();
      if (segments.isEmpty) continue;
      final fileName = segments.last;
      if (!MediaFilenameParser.isVideoFile(fileName)) continue;

      videos.add(
        _CloudVideoFile(
          fileName: fileName,
          relativePath: decodedPath,
          playUrl: _joinUrl(_cleanBaseUrl, decodedPath),
        ),
      );
    }

    for (final dir in subDirs) {
      videos.addAll(await _listWebDavVideos(dir, maxDepth: maxDepth - 1));
    }

    return videos;
  }

  List<ProviderMediaMatch> _groupFilesToMatches(
    List<_CloudVideoFile> files, {
    required String fallbackTitle,
  }) {
    if (files.isEmpty) return const <ProviderMediaMatch>[];

    final grouped = <String, List<_CloudVideoFile>>{};
    for (final f in files) {
      final parsed = MediaFilenameParser.parse(f.fileName);
      final key = parsed.cleanTitle.isNotEmpty ? parsed.cleanTitle : fallbackTitle;
      grouped.putIfAbsent(key, () => <_CloudVideoFile>[]).add(f);
    }

    final matches = <ProviderMediaMatch>[];
    for (final entry in grouped.entries) {
      final episodes = entry.value.map((file) {
        final parsed = MediaFilenameParser.parse(file.fileName);
        final label = entry.value.length == 1
            ? (parsed.quality.isNotEmpty ? '正片 (${parsed.quality})' : '正片')
            : '第${parsed.episode}集${parsed.quality.isNotEmpty ? ' · ${parsed.quality}' : ''}';
        return EpisodeItem(
          index: parsed.episode,
          id: file.relativePath,
          title: label,
          playUrl: file.playUrl,
          season: parsed.season,
          quality: parsed.quality,
        );
      }).toList()
        ..sort((a, b) {
          if (a.season != b.season) return a.season.compareTo(b.season);
          return a.index.compareTo(b.index);
        });

      matches.add(
        ProviderMediaMatch(
          providerId: id,
          providerName: name,
          providerKind: ProviderKind.cloudDrive,
          itemId: entry.key,
          title: entry.key,
          remarks: '网盘直连 · ${episodes.length} 集',
          routes: <PlayRoute>[
            PlayRoute(name: '${mount.protocol.label} 原画', episodes: episodes),
          ],
        ),
      );
    }
    return matches;
  }

  String _joinUrl(String base, String path) {
    final cleanPath = path.startsWith('/') ? path : '/$path';
    return '$base$cleanPath';
  }
}

class _CloudVideoFile {
  const _CloudVideoFile({
    required this.fileName,
    required this.relativePath,
    required this.playUrl,
  });

  final String fileName;
  final String relativePath;
  final String playUrl;
}
