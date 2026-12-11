/// 图片防盗链请求头辅助工具（解决豆瓣海报 img*.doubanio.com 无 Referer 返回 HTTP 418 问题）
class ImageHeaders {
  ImageHeaders._();

  static const String _browserUserAgent =
      'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/126.0.0.0 Mobile Safari/537.36';

  static const Map<String, String> _doubanHeaders = <String, String>{
    'Referer': 'https://movie.douban.com/',
    'User-Agent': _browserUserAgent,
  };

  /// 按图片 URL 返回所需的 HTTP 请求头；无需特殊请求头时返回 null
  static Map<String, String>? forUrl(String url) {
    final trimmed = url.trim();
    if (trimmed.isEmpty) return null;
    final uri = Uri.tryParse(trimmed);
    final host = uri?.host.toLowerCase() ?? '';
    if (host.endsWith('doubanio.com') || host.endsWith('douban.com')) {
      return _doubanHeaders;
    }
    return null;
  }
}
