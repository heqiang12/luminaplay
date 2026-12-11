import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';

import '../../../core/models/media_models.dart';
import '../../../core/utils/formatters.dart';

/// 夸克网盘账号与会员信息
class QuarkAccountInfo {
  const QuarkAccountInfo({
    required this.nickname,
    required this.memberType,
    required this.isVip,
    this.usedBytes = 0,
    this.totalBytes = 0,
  });

  final String nickname;
  final String memberType;
  final bool isVip;
  final int usedBytes;
  final int totalBytes;

  String get memberLabel {
    final upper = memberType.toUpperCase();
    if (upper.contains('SVIP') || upper.contains('SUPER')) return '超级会员 (SVIP)';
    if (upper.contains('VIP') || isVip) return '夸克会员 (VIP)';
    return '普通用户';
  }

  String get capacitySummary {
    if (totalBytes <= 0) return '';
    return '${_fmtBytes(usedBytes)} / ${_fmtBytes(totalBytes)}';
  }

  static String _fmtBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    const units = <String>['B', 'KB', 'MB', 'GB', 'TB'];
    var v = bytes.toDouble();
    var idx = 0;
    while (v >= 1024 && idx < units.length - 1) {
      v /= 1024;
      idx++;
    }
    return '${v.toStringAsFixed(idx >= 3 ? 2 : 1)} ${units[idx]}';
  }
}

/// 夸克网盘文件/目录条目
class QuarkFileItem {
  const QuarkFileItem({
    required this.fid,
    required this.fileName,
    required this.isDir,
    this.size = 0,
    this.shareFidToken = '',
    this.pwdId = '',
    this.stoken = '',
    this.folderPath = '',
    this.updatedAt = 0,
  });

  final String fid;
  final String fileName;
  final bool isDir;
  final int size;
  final String shareFidToken;
  final String pwdId;
  final String stoken;
  final String folderPath;
  final int updatedAt;
}

/// 夸克分享链接解析引用
class QuarkShareRef {
  const QuarkShareRef({
    required this.pwdId,
    this.passcode = '',
    required this.canonicalUrl,
  });

  final String pwdId;
  final String passcode;
  final String canonicalUrl;
}

/// 夸克公开分享展开结果
class QuarkShareDetail {
  const QuarkShareDetail({
    required this.pwdId,
    required this.stoken,
    required this.title,
    required this.videoFiles,
  });

  final String pwdId;
  final String stoken;
  final String title;
  final List<QuarkFileItem> videoFiles;
}

/// 原生夸克网盘直连客户端（Windows + Android 双端直连，无需 AList 或中转服务器）：
/// - 支持 Cookie 鉴权、VIP 会员与空间容量校验、响应 `Set-Cookie` 令牌热合并
/// - 支持个人网盘关键词搜索与目录浏览
/// - 支持任意 `https://pan.quark.cn/s/{pwdId}` 公开分享链接递归展开全部视频分集
/// - 支持播前自动转存至专属临时目录（同名文件秒复用 + 超限自动清理旧缓存）并优先换取 VIP 满速原画直链
class QuarkCloudClient {
  QuarkCloudClient({
    required this.dio,
    required String cookie,
    this.tempFolderName = defaultTempFolderName,
    this.maxTempFiles = 15,
    this.preferOriginalStream = true,
    this.driveApiBase = defaultDriveApiBase,
    this.accountApiBase = defaultAccountApiBase,
    this.onCookieUpdated,
  }) : _cookie = _sanitizeCookie(cookie);

  static const String defaultDriveApiBase = 'https://drive-pc.quark.cn';
  static const String defaultAccountApiBase = 'https://pan.quark.cn';
  static const String defaultTempFolderName = 'LuminaPlay临时播放';

  /// 夸克桌面客户端标准 User-Agent（原画直链接口校验 UA）
  static const String quarkClientUserAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) quark-cloud-drive/3.14.2 Chrome/112.0.5615.165 '
      'Electron/24.1.3.8 Safari/537.36 Channel/pckk_other_ch';

  static const String _commonQuery = 'pr=ucpro&fr=pc&uc_param_str=';

  final Dio dio;
  final String tempFolderName;
  final int maxTempFiles;
  final bool preferOriginalStream;
  final String driveApiBase;
  final String accountApiBase;
  final void Function(String updatedCookie)? onCookieUpdated;

  String _cookie;
  String? _cachedTempDirFid;

  String get cookie => _cookie;
  bool get hasCookie => _cookie.trim().isNotEmpty;

  /// 提供给 libmpv 播放器的鉴权防盗链 Headers
  Map<String, String> get playbackHeaders => <String, String>{
        'User-Agent': quarkClientUserAgent,
        'Referer': 'https://pan.quark.cn/',
        if (_cookie.isNotEmpty) 'Cookie': _cookie,
      };

  Map<String, String> get _apiHeaders => <String, String>{
        'User-Agent': quarkClientUserAgent,
        'Referer': 'https://pan.quark.cn/',
        'Origin': 'https://pan.quark.cn',
        'Accept': 'application/json, text/plain, */*',
        if (_cookie.isNotEmpty) 'Cookie': _cookie,
      };

  static String _sanitizeCookie(String raw) {
    return raw.replaceAll(RegExp(r'[\r\n]+'), ' ').trim();
  }

  /// 从任意文本或链接中提取夸克分享引用（支持 `?pwd=xxxx`、提取码文本、`push://` 前缀）
  static QuarkShareRef? parseShareUrl(String rawInput) {
    final cleaned = rawInput.trim();
    if (cleaned.isEmpty) return null;

    final match = RegExp(
      r'https?://pan\.quark\.cn/s/([a-zA-Z0-9]+)',
      caseSensitive: false,
    ).firstMatch(cleaned);
    if (match == null) return null;

    final pwdId = match.group(1)!;
    var passcode = '';

    final pwdQuery = RegExp(r'[?&#](?:pwd|passcode|code)=([a-zA-Z0-9]{4})', caseSensitive: false)
        .firstMatch(cleaned);
    if (pwdQuery != null) {
      passcode = pwdQuery.group(1)!;
    } else {
      final cnPwd = RegExp(r'(?:提取码|密码|访问码)[：:\s]*([a-zA-Z0-9]{4})').firstMatch(cleaned);
      if (cnPwd != null) {
        passcode = cnPwd.group(1)!;
      }
    }

    return QuarkShareRef(
      pwdId: pwdId,
      passcode: passcode,
      canonicalUrl: 'https://pan.quark.cn/s/$pwdId',
    );
  }

  /// 从一段 HTML / 文本中批量提取去重后的夸克分享链接
  static List<QuarkShareRef> extractAllShareUrls(String text) {
    final matches = RegExp(
      r'https?://pan\.quark\.cn/s/[a-zA-Z0-9]+(?:\?[^\s"<>]+)?',
      caseSensitive: false,
    ).allMatches(text);
    final seen = <String>{};
    final out = <QuarkShareRef>[];
    for (final m in matches) {
      final ref = parseShareUrl(m.group(0)!);
      if (ref != null && seen.add(ref.pwdId)) {
        out.add(ref);
      }
    }
    return out;
  }

  /// 校验当前 Cookie 是否有效，并返回账号昵称、会员等级与网盘容量
  Future<QuarkAccountInfo> verifyAccount() async {
    _ensureCookie();

    var nickname = '夸克用户';
    try {
      final accRes = await _requestJson(
        '$accountApiBase/account/info?fr=pc&platform=pc',
        method: 'GET',
      );
      final data = accRes['data'];
      if (data is Map) {
        final name = (data['nickname'] ?? data['user_name'] ?? '').toString().trim();
        if (name.isNotEmpty) nickname = name;
      }
    } catch (_) {
      // 部分地区/风控下 account/info 可能略慢，下面继续以 member 接口作为权威鉴权校验
    }

    final memRes = await _requestJson(
      '$driveApiBase/1/clouddrive/member?$_commonQuery&fetch_subscribe=true&_ch=home',
      method: 'GET',
    );
    final code = memRes['code'] ?? memRes['status'];
    if (code != 0 && code != 200) {
      final msg = (memRes['message'] ?? 'Cookie 已过期或无效，请重新获取').toString();
      throw Exception('夸克账号校验失败：$msg');
    }

    final data = memRes['data'] is Map
        ? Map<String, dynamic>.from(memRes['data'] as Map)
        : const <String, dynamic>{};
    final memberType = (data['member_type'] ?? 'NORMAL').toString();
    final upperType = memberType.toUpperCase();
    final isVip = upperType.contains('VIP') || upperType.contains('SUPER');
    final usedBytes = _toInt(data['use_capacity']);
    final totalBytes = _toInt(data['total_capacity']);

    return QuarkAccountInfo(
      nickname: nickname,
      memberType: memberType,
      isVip: isVip,
      usedBytes: usedBytes,
      totalBytes: totalBytes,
    );
  }

  /// 浏览个人网盘目录（根目录 `pdirFid = '0'`）
  Future<List<QuarkFileItem>> listFolder({
    String pdirFid = '0',
    int page = 1,
    int size = 100,
  }) async {
    _ensureCookie();
    final res = await _requestJson(
      '$driveApiBase/1/clouddrive/file/sort?$_commonQuery'
      '&pdir_fid=${Uri.encodeQueryComponent(pdirFid)}'
      '&_page=$page&_size=$size&_fetch_total=1&_fetch_sub_dirs=0'
      '&_sort=file_type:asc,file_name:asc',
      method: 'GET',
    );
    return _parseFileList(res);
  }

  /// 搜索个人夸克网盘内的视频文件
  Future<List<QuarkFileItem>> searchPersonalDrive(
    String keyword, {
    int page = 1,
    int size = 50,
  }) async {
    _ensureCookie();
    final q = keyword.trim();
    if (q.isEmpty) return const <QuarkFileItem>[];

    final res = await _requestJson(
      '$driveApiBase/1/clouddrive/file/search?$_commonQuery'
      '&q=${Uri.encodeQueryComponent(q)}'
      '&_page=$page&_size=$size&_fetch_total=1'
      '&_sort=file_type:asc,updated_at:desc&_is_hl=0',
      method: 'GET',
    );
    return _parseFileList(res)
        .where((item) => !item.isDir && MediaFilenameParser.isVideoFile(item.fileName))
        .toList();
  }

  /// 递归解析任意夸克分享链接（`https://pan.quark.cn/s/xxxx`）内的全部视频文件
  Future<QuarkShareDetail> resolveShareFiles(
    String shareUrl, {
    String passcode = '',
    int maxDepth = 3,
  }) async {
    final ref = parseShareUrl(shareUrl);
    if (ref == null) {
      throw const FormatException('无法识别的夸克分享链接，请提供 pan.quark.cn/s/... 格式链接');
    }
    final effectivePasscode = passcode.trim().isNotEmpty ? passcode.trim() : ref.passcode;

    // 1. 换取 stoken
    final tokenRes = await _requestJson(
      '$driveApiBase/1/clouddrive/share/sharepage/token?$_commonQuery',
      method: 'POST',
      data: <String, dynamic>{
        'pwd_id': ref.pwdId,
        'passcode': effectivePasscode,
      },
    );
    final code = tokenRes['code'] ?? tokenRes['status'];
    if (code != 0 && code != 200) {
      final msg = (tokenRes['message'] ?? '分享链接已失效或需要提取码').toString();
      throw Exception('解析夸克分享失败：$msg');
    }

    final tokenData = tokenRes['data'] is Map
        ? Map<String, dynamic>.from(tokenRes['data'] as Map)
        : const <String, dynamic>{};
    final stoken = (tokenData['stoken'] ?? '').toString().trim();
    final title = (tokenData['title'] ?? '夸克网盘分享').toString().trim();
    if (stoken.isEmpty) {
      throw Exception('未能获取夸克分享令牌 (stoken)');
    }

    // 2. 递归收集所有视频文件
    final collected = <QuarkFileItem>[];
    await _walkShareFolder(
      pwdId: ref.pwdId,
      stoken: stoken,
      pdirFid: '0',
      folderPath: '',
      depth: 0,
      maxDepth: maxDepth,
      out: collected,
    );

    // 按自然季集排序
    collected.sort((a, b) {
      final pa = MediaFilenameParser.parse(a.fileName);
      final pb = MediaFilenameParser.parse(b.fileName);
      if (a.folderPath != b.folderPath) {
        return a.folderPath.compareTo(b.folderPath);
      }
      if (pa.season != pb.season) return pa.season.compareTo(pb.season);
      if (pa.episode != pb.episode) return pa.episode.compareTo(pb.episode);
      return a.fileName.compareTo(b.fileName);
    });

    return QuarkShareDetail(
      pwdId: ref.pwdId,
      stoken: stoken,
      title: title,
      videoFiles: collected,
    );
  }

  Future<void> _walkShareFolder({
    required String pwdId,
    required String stoken,
    required String pdirFid,
    required String folderPath,
    required int depth,
    required int maxDepth,
    required List<QuarkFileItem> out,
  }) async {
    if (depth > maxDepth || out.length >= 200) return;

    final res = await _requestJson(
      '$driveApiBase/1/clouddrive/share/sharepage/detail?$_commonQuery'
      '&pwd_id=${Uri.encodeQueryComponent(pwdId)}'
      '&stoken=${Uri.encodeQueryComponent(stoken)}'
      '&pdir_fid=${Uri.encodeQueryComponent(pdirFid)}'
      '&force=0&_page=1&_size=100&_fetch_banner=0&_fetch_share=0&_fetch_total=1'
      '&_sort=file_type:asc,file_name:asc',
      method: 'GET',
    );
    final items = _parseFileList(
      res,
      pwdId: pwdId,
      stoken: stoken,
      folderPath: folderPath,
    );

    final subDirs = <QuarkFileItem>[];
    for (final item in items) {
      if (item.isDir) {
        subDirs.add(item);
      } else if (MediaFilenameParser.isVideoFile(item.fileName)) {
        out.add(item);
      }
    }

    for (final dir in subDirs) {
      if (out.length >= 200) break;
      final subPath = folderPath.isEmpty ? dir.fileName : '$folderPath/${dir.fileName}';
      await _walkShareFolder(
        pwdId: pwdId,
        stoken: stoken,
        pdirFid: dir.fid,
        folderPath: subPath,
        depth: depth + 1,
        maxDepth: maxDepth,
        out: out,
      );
    }
  }

  /// 将夸克分享链接展开为标准播放线路列表（按子目录自动分组，并生成稳定的 `quark://share?...` 集标识）
  Future<List<PlayRoute>> expandShareToRoutes(
    String shareUrl, {
    String passcode = '',
  }) async {
    final detail = await resolveShareFiles(shareUrl, passcode: passcode);
    if (detail.videoFiles.isEmpty) return const <PlayRoute>[];

    final grouped = <String, List<QuarkFileItem>>{};
    for (final f in detail.videoFiles) {
      final groupKey = f.folderPath.isEmpty ? '夸克原画' : '夸克 · ${f.folderPath}';
      grouped.putIfAbsent(groupKey, () => <QuarkFileItem>[]).add(f);
    }

    final routes = <PlayRoute>[];
    for (final entry in grouped.entries) {
      final episodes = <EpisodeItem>[];
      var idx = 1;
      for (final file in entry.value) {
        final parsed = MediaFilenameParser.parse(file.fileName);
        final uri = encodeShareFileUri(file);
        final epNum = parsed.episode > 0 ? parsed.episode : idx;
        final qualityTag = parsed.quality.isNotEmpty ? ' [${parsed.quality}]' : '';
        final displayTitle = entry.value.length == 1
            ? '${parsed.cleanTitle.isNotEmpty ? parsed.cleanTitle : file.fileName}$qualityTag'
            : (parsed.episode > 0
                ? '第${parsed.episode}集$qualityTag'
                : '${file.fileName}$qualityTag');
        episodes.add(
          EpisodeItem(
            index: epNum,
            id: uri,
            title: displayTitle,
            playUrl: uri,
            season: parsed.season,
            quality: parsed.quality,
          ),
        );
        idx++;
      }
      routes.add(PlayRoute(name: entry.key, episodes: episodes));
    }
    return routes;
  }

  /// 生成稳定的夸克分享文件内部 URI（供历史续播持久化，永不存会过期的临时直链）
  static String encodeShareFileUri(QuarkFileItem file) {
    return Uri(
      scheme: 'quark',
      host: 'share',
      queryParameters: <String, String>{
        'pwd_id': file.pwdId,
        'fid': file.fid,
        'token': file.shareFidToken,
        'stoken': file.stoken,
        'name': file.fileName,
        'size': '${file.size}',
      },
    ).toString();
  }

  /// 生成个人网盘文件内部 URI
  static String encodePersonalFileUri(String fid) => 'quark://file/$fid';

  /// 统一解析任意夸克剧集条目为最终可播放流（支持个人盘 `quark://file/...`、已展开分享 `quark://share?...` 及原始分享链接）
  Future<PlayStream> resolveEpisodePlayStream(EpisodeItem episode) async {
    _ensureCookie();
    final raw = episode.playUrl.trim().isNotEmpty ? episode.playUrl.trim() : episode.id.trim();

    // 1. 个人网盘文件直连
    if (raw.startsWith('quark://file/')) {
      final fid = raw.substring('quark://file/'.length).trim();
      return resolvePersonalFileStream(
        fid,
        title: episode.title,
        quality: episode.quality,
      );
    }

    // 2. 已展开的夸克分享文件 -> 自动转存至临时目录 + 换取 VIP 原画直链
    if (raw.startsWith('quark://share')) {
      final uri = Uri.parse(raw);
      final q = uri.queryParameters;
      return resolveShareFileStream(
        pwdId: q['pwd_id'] ?? '',
        fid: q['fid'] ?? '',
        shareFidToken: q['token'] ?? '',
        stoken: q['stoken'] ?? '',
        fileName: q['name'] ?? episode.title,
        fileSize: int.tryParse(q['size'] ?? '') ?? 0,
        title: episode.title,
        quality: episode.quality,
      );
    }

    // 3. 原始未展开的夸克分享链接 -> 自动展开取首个视频播放
    final shareRef = parseShareUrl(raw);
    if (shareRef != null) {
      final detail = await resolveShareFiles(shareRef.canonicalUrl, passcode: shareRef.passcode);
      if (detail.videoFiles.isEmpty) {
        throw Exception('该夸克分享链接中未找到可播放视频文件');
      }
      final first = detail.videoFiles.first;
      return resolveShareFileStream(
        pwdId: first.pwdId,
        fid: first.fid,
        shareFidToken: first.shareFidToken,
        stoken: first.stoken,
        fileName: first.fileName,
        fileSize: first.size,
        title: episode.title.isNotEmpty ? episode.title : first.fileName,
        quality: episode.quality,
      );
    }

    throw Exception('不支持的夸克播放标识：$raw');
  }

  /// 将公开分享中的单个视频转存至用户专属临时目录（同名文件秒复用 + 超限自动清理），再换取原画直链
  Future<PlayStream> resolveShareFileStream({
    required String pwdId,
    required String fid,
    required String shareFidToken,
    required String stoken,
    required String fileName,
    int fileSize = 0,
    String title = '',
    String quality = '',
  }) async {
    _ensureCookie();
    if (pwdId.isEmpty || fid.isEmpty) {
      throw Exception('夸克分享文件参数不完整');
    }

    // 若 stoken 过期或缺失，即时重新换取
    var effectiveStoken = stoken;
    if (effectiveStoken.isEmpty) {
      final detail = await resolveShareFiles('https://pan.quark.cn/s/$pwdId');
      effectiveStoken = detail.stoken;
    }

    final tempDirFid = await ensureTempFolder();
    final existingFiles = await listFolder(pdirFid: tempDirFid, page: 1, size: 100);

    // 1. 同名同大小秒复用（避免反复转存）
    for (final existing in existingFiles) {
      if (!existing.isDir &&
          existing.fileName == fileName &&
          (fileSize <= 0 || existing.size == fileSize)) {
        return resolvePersonalFileStream(
          existing.fid,
          title: title.isNotEmpty ? title : fileName,
          quality: quality,
        );
      }
    }

    // 2. 自动清理超出上限的最旧临时文件，防止塞满用户网盘
    if (maxTempFiles > 0 && existingFiles.length >= maxTempFiles) {
      final sortedOldest = List<QuarkFileItem>.from(existingFiles)
        ..sort((a, b) => a.updatedAt.compareTo(b.updatedAt));
      final removeCount = existingFiles.length - maxTempFiles + 1;
      final toDelete = sortedOldest.take(removeCount).map((e) => e.fid).toList();
      if (toDelete.isNotEmpty) {
        try {
          await deleteFiles(toDelete);
        } catch (_) {
          // 清理失败不阻断本次观看
        }
      }
    }

    // 3. 发起异步转存任务
    final saveRes = await _requestJson(
      '$driveApiBase/1/clouddrive/share/sharepage/save?$_commonQuery',
      method: 'POST',
      data: <String, dynamic>{
        'fid_list': <String>[fid],
        'fid_token_list': <String>[shareFidToken],
        'to_pdir_fid': tempDirFid,
        'pwd_id': pwdId,
        'stoken': effectiveStoken,
        'pdir_fid': '0',
        'scene': 'link',
      },
    );
    final saveCode = saveRes['code'] ?? saveRes['status'];
    if (saveCode != 0 && saveCode != 200) {
      final msg = (saveRes['message'] ?? '转存失败，请检查夸克空间或 Cookie').toString();
      throw Exception('夸克转存失败：$msg');
    }

    final saveData = saveRes['data'] is Map
        ? Map<String, dynamic>.from(saveRes['data'] as Map)
        : const <String, dynamic>{};
    final taskId = (saveData['task_id'] ?? '').toString().trim();
    if (taskId.isEmpty) {
      throw Exception('夸克转存未返回任务 ID');
    }

    // 4. 轮询转存任务直至完成，提取新文件 fid
    String? savedFid;
    for (var retry = 0; retry < 15; retry++) {
      final taskRes = await _requestJson(
        '$driveApiBase/1/clouddrive/task?$_commonQuery'
        '&task_id=${Uri.encodeQueryComponent(taskId)}&retry_index=$retry',
        method: 'GET',
      );
      final taskData = taskRes['data'] is Map
          ? Map<String, dynamic>.from(taskRes['data'] as Map)
          : const <String, dynamic>{};
      final status = _toInt(taskData['status']);
      if (status == 2) {
        final saveAs = taskData['save_as'];
        if (saveAs is Map && saveAs['save_as_top_fids'] is List) {
          final fids = saveAs['save_as_top_fids'] as List;
          if (fids.isNotEmpty) {
            savedFid = fids.first.toString();
          }
        }
        break;
      }
      if (status == 3) {
        throw Exception('夸克转存任务异常中止');
      }
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }

    // 若 task 接口未直接回传 fid，在临时目录中按文件名兜底查找
    if (savedFid == null || savedFid.isEmpty) {
      final refreshed = await listFolder(pdirFid: tempDirFid, page: 1, size: 100);
      for (final f in refreshed) {
        if (!f.isDir && f.fileName == fileName) {
          savedFid = f.fid;
          break;
        }
      }
    }

    if (savedFid == null || savedFid.isEmpty) {
      throw Exception('夸克转存完成但未定位到目标文件：$fileName');
    }

    return resolvePersonalFileStream(
      savedFid,
      title: title.isNotEmpty ? title : fileName,
      quality: quality,
    );
  }

  /// 为个人网盘文件换取最终可播放流（优先 VIP 满速原画直链，失败自动回退高码率转码流）
  Future<PlayStream> resolvePersonalFileStream(
    String fid, {
    String title = '',
    String quality = '',
  }) async {
    _ensureCookie();
    if (preferOriginalStream) {
      try {
        final dlRes = await _requestJson(
          '$driveApiBase/1/clouddrive/file/download?$_commonQuery',
          method: 'POST',
          data: <String, dynamic>{
            'fids': <String>[fid],
          },
        );
        final dlData = dlRes['data'];
        if (dlData is List && dlData.isNotEmpty && dlData.first is Map) {
          final item = Map<String, dynamic>.from(dlData.first as Map);
          final url = (item['download_url'] ?? '').toString().trim();
          if (url.isNotEmpty) {
            return PlayStream(
              url: url,
              headers: playbackHeaders,
              title: title,
              quality: quality.isNotEmpty ? quality : '夸克原画',
            );
          }
        }
      } catch (_) {
        // 原画直链受限时自动回退官方多码率转码流
      }
    }

    final playRes = await _requestJson(
      '$driveApiBase/1/clouddrive/file/v2/play?$_commonQuery',
      method: 'POST',
      data: <String, dynamic>{
        'fid': fid,
        'resolutions': 'normal,low,high,super,2k,4k',
        'supports': 'fmp4,m3u8',
      },
    );
    final playData = playRes['data'] is Map
        ? Map<String, dynamic>.from(playRes['data'] as Map)
        : const <String, dynamic>{};
    final videoList = playData['video_list'] as List<dynamic>? ?? const <dynamic>[];

    const order = <String>['4k', '2k', 'super', 'high', 'low', 'normal'];
    String bestUrl = '';
    String bestRes = '';
    for (final target in order) {
      for (final raw in videoList.whereType<Map<dynamic, dynamic>>()) {
        final resName = (raw['resolution'] ?? '').toString().toLowerCase();
        final info = raw['video_info'] is Map ? raw['video_info'] as Map : const <dynamic, dynamic>{};
        final url = (info['url'] ?? '').toString().trim();
        if (resName == target && url.isNotEmpty) {
          bestUrl = url;
          bestRes = target.toUpperCase();
          break;
        }
      }
      if (bestUrl.isNotEmpty) break;
    }

    if (bestUrl.isEmpty) {
      throw Exception('夸克网盘未能获取可播放地址，请检查 Cookie 有效性或 VIP 权限');
    }

    return PlayStream(
      url: bestUrl,
      headers: playbackHeaders,
      title: title,
      quality: quality.isNotEmpty ? quality : '夸克 $bestRes',
    );
  }

  /// 确保专属临时转存目录存在，返回其 fid
  Future<String> ensureTempFolder() async {
    if (_cachedTempDirFid != null && _cachedTempDirFid!.isNotEmpty) {
      return _cachedTempDirFid!;
    }
    final rootItems = await listFolder(pdirFid: '0', page: 1, size: 100);
    for (final item in rootItems) {
      if (item.isDir && item.fileName == tempFolderName) {
        _cachedTempDirFid = item.fid;
        return item.fid;
      }
    }

    final createRes = await _requestJson(
      '$driveApiBase/1/clouddrive/file?$_commonQuery',
      method: 'POST',
      data: <String, dynamic>{
        'pdir_fid': '0',
        'file_name': tempFolderName,
        'dir_path': '',
        'dir_init_lock': false,
      },
    );
    final data = createRes['data'] is Map
        ? Map<String, dynamic>.from(createRes['data'] as Map)
        : const <String, dynamic>{};
    final fid = (data['fid'] ?? '').toString().trim();
    if (fid.isEmpty) {
      throw Exception('创建夸克临时播放目录「$tempFolderName」失败');
    }
    _cachedTempDirFid = fid;
    return fid;
  }

  /// 一键清空专属临时播放目录，返回清理的文件数
  Future<int> clearTempFolder() async {
    _ensureCookie();
    final dirFid = await ensureTempFolder();
    final items = await listFolder(pdirFid: dirFid, page: 1, size: 100);
    if (items.isEmpty) return 0;
    await deleteFiles(items.map((e) => e.fid).toList());
    return items.length;
  }

  /// 批量删除指定 fid 文件
  Future<void> deleteFiles(List<String> fids) async {
    if (fids.isEmpty) return;
    _ensureCookie();
    await _requestJson(
      '$driveApiBase/1/clouddrive/file/delete?$_commonQuery',
      method: 'POST',
      data: <String, dynamic>{
        'action_type': 2,
        'filelist': fids,
        'exclude_fids': const <String>[],
      },
    );
  }

  void _ensureCookie() {
    if (!hasCookie) {
      throw Exception('请先在「设置中心 → 夸克网盘直连」填入夸克 Cookie');
    }
  }

  Future<Map<String, dynamic>> _requestJson(
    String url, {
    required String method,
    dynamic data,
  }) async {
    final res = await dio.request<dynamic>(
      url,
      data: data,
      options: Options(
        method: method,
        headers: _apiHeaders,
        contentType: method == 'POST' ? Headers.jsonContentType : null,
        validateStatus: (code) => code != null && code < 500,
      ),
    );
    _mergeSetCookies(res.headers['set-cookie']);

    final raw = res.data;
    if (raw is Map<String, dynamic>) return raw;
    if (raw is Map) return Map<String, dynamic>.from(raw);
    if (raw is String && raw.trim().isNotEmpty) {
      final decoded = jsonDecode(raw);
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    }
    return const <String, dynamic>{};
  }

  /// 合并夸克响应中的 `Set-Cookie`（自动同步 `__puus` 令牌轮换）
  void _mergeSetCookies(List<String>? setCookies) {
    if (setCookies == null || setCookies.isEmpty || _cookie.isEmpty) return;
    final map = <String, String>{};
    for (final part in _cookie.split(';')) {
      final idx = part.indexOf('=');
      if (idx <= 0) continue;
      map[part.substring(0, idx).trim()] = part.substring(idx + 1).trim();
    }
    var changed = false;
    for (final header in setCookies) {
      final first = header.split(';').first.trim();
      final idx = first.indexOf('=');
      if (idx <= 0) continue;
      final k = first.substring(0, idx).trim();
      final v = first.substring(idx + 1).trim();
      if (k.isNotEmpty && v.isNotEmpty && map[k] != v) {
        map[k] = v;
        changed = true;
      }
    }
    if (changed) {
      _cookie = map.entries.map((e) => '${e.key}=${e.value}').join('; ');
      onCookieUpdated?.call(_cookie);
    }
  }

  List<QuarkFileItem> _parseFileList(
    Map<String, dynamic> res, {
    String pwdId = '',
    String stoken = '',
    String folderPath = '',
  }) {
    final data = res['data'];
    if (data is! Map) return const <QuarkFileItem>[];
    final list = data['list'] as List<dynamic>? ?? const <dynamic>[];
    final out = <QuarkFileItem>[];
    for (final raw in list.whereType<Map<dynamic, dynamic>>()) {
      final fid = (raw['fid'] ?? '').toString().trim();
      final name = (raw['file_name'] ?? '').toString().trim();
      if (fid.isEmpty || name.isEmpty) continue;
      final isDir = raw['dir'] == true || raw['file'] == false || raw['file_type'] == 0;
      out.add(
        QuarkFileItem(
          fid: fid,
          fileName: name,
          isDir: isDir,
          size: _toInt(raw['size']),
          shareFidToken: (raw['share_fid_token'] ?? '').toString().trim(),
          pwdId: pwdId,
          stoken: stoken,
          folderPath: folderPath,
          updatedAt: _toInt(raw['updated_at'] ?? raw['l_updated_at']),
        ),
      );
    }
    return out;
  }

  static int _toInt(dynamic v) {
    if (v is int) return v;
    if (v is num) return v.toInt();
    return int.tryParse(v?.toString() ?? '') ?? 0;
  }
}
