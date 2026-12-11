/// 时长格式化：毫秒转 `mm:ss` 或 `HH:mm:ss`
String formatDurationMs(int milliseconds) {
  if (milliseconds <= 0) return '00:00';
  final totalSeconds = milliseconds ~/ 1000;
  final hours = totalSeconds ~/ 3600;
  final minutes = (totalSeconds % 3600) ~/ 60;
  final seconds = totalSeconds % 60;
  final mm = minutes.toString().padLeft(2, '0');
  final ss = seconds.toString().padLeft(2, '0');
  if (hours > 0) {
    final hh = hours.toString().padLeft(2, '0');
    return '$hh:$mm:$ss';
  }
  return '$mm:$ss';
}

/// 语义化版本号比较：返回 > 0 表示 a > b，0 表示相等，< 0 表示 a < b
int compareSemVer(String a, String b) {
  List<int> parse(String v) {
    final cleaned = v.trim().replaceFirst(RegExp(r'^[vV]'), '').split('-').first;
    final parts = cleaned.split('.');
    return List<int>.generate(
      3,
      (i) => i < parts.length ? (int.tryParse(parts[i]) ?? 0) : 0,
    );
  }

  final pa = parse(a);
  final pb = parse(b);
  for (var i = 0; i < 3; i++) {
    if (pa[i] != pb[i]) return pa[i].compareTo(pb[i]);
  }
  return 0;
}

/// 网盘视频文件名刮削结果
class ParsedMediaFilename {
  const ParsedMediaFilename({
    required this.cleanTitle,
    required this.season,
    required this.episode,
    this.quality = '',
    this.year = '',
  });

  final String cleanTitle;
  final int season;
  final int episode;
  final String quality;
  final String year;
}

/// 通用视频文件名季集与画质解析器（用于 AList / WebDAV / 夸克网盘文件自动刮削）
class MediaFilenameParser {
  MediaFilenameParser._();

  static const Set<String> videoExtensions = <String>{
    '.mp4',
    '.mkv',
    '.webm',
    '.avi',
    '.mov',
    '.ts',
    '.m3u8',
    '.flv',
    '.wmv',
    '.rmvb',
  };

  /// 判断路径是否为常见视频文件
  static bool isVideoFile(String fileNameOrPath) {
    final lower = fileNameOrPath.toLowerCase();
    return videoExtensions.any(lower.endsWith);
  }

  /// 解析文件名中的规范片名、季号、集号与画质标签
  static ParsedMediaFilename parse(String fileName) {
    // 去掉扩展名
    final withoutExt = fileName.replaceFirst(RegExp(r'\.[a-zA-Z0-9]{2,5}$'), '');

    var season = 1;
    var episode = 1;
    var quality = '';
    var year = '';

    // 1. 提取画质标签
    final qualityMatch = RegExp(
      r'\b(2160p|4K|UHD|1080p|720p|HDR|DV|REMUX)\b',
      caseSensitive: false,
    ).firstMatch(withoutExt);
    if (qualityMatch != null) {
      quality = qualityMatch.group(1)!.toUpperCase();
    }

    // 2. 提取年份 (1950~2039)
    final yearMatch = RegExp(r'(?<!\d)(19[5-9]\d|20[0-3]\d)(?!\d)').firstMatch(withoutExt);
    if (yearMatch != null) {
      year = yearMatch.group(1)!;
    }

    // 3. 提取季/集信息（优先 S01E05，其次 EP05 / 第05集 / [05]）
    var cutIndex = withoutExt.length;
    final seMatch = RegExp(r'[Ss](\d{1,2})[Ee](\d{1,4})').firstMatch(withoutExt);
    if (seMatch != null) {
      season = int.tryParse(seMatch.group(1)!) ?? 1;
      episode = int.tryParse(seMatch.group(2)!) ?? 1;
      cutIndex = seMatch.start;
    } else {
      final zhMatch = RegExp(r'第\s*(\d{1,4})\s*[集话話回]').firstMatch(withoutExt);
      if (zhMatch != null) {
        episode = int.tryParse(zhMatch.group(1)!) ?? 1;
        cutIndex = zhMatch.start;
      } else {
        final epMatch = RegExp(r'\b(?:EP|E)(\d{1,4})\b', caseSensitive: false)
            .firstMatch(withoutExt);
        if (epMatch != null) {
          episode = int.tryParse(epMatch.group(1)!) ?? 1;
          cutIndex = epMatch.start;
        } else {
          final bracketMatch = RegExp(r'[\[\(【](\d{1,4})[\]\)】]').firstMatch(withoutExt);
          if (bracketMatch != null) {
            episode = int.tryParse(bracketMatch.group(1)!) ?? 1;
            cutIndex = bracketMatch.start;
          }
        }
      }
    }

    // 4. 清洗片名
    var titlePart = withoutExt.substring(0, cutIndex);
    titlePart = titlePart
        .replaceAll(RegExp(r'^\[[^\]]+\]\s*'), '') // 去掉字幕组前缀 [SubGroup]
        .replaceAll(RegExp(r'[._]+'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (titlePart.isEmpty) {
      titlePart = withoutExt.trim();
    }

    return ParsedMediaFilename(
      cleanTitle: titlePart,
      season: season,
      episode: episode,
      quality: quality,
      year: year,
    );
  }
}
