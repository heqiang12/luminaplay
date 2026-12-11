import 'package:dio/dio.dart';

/// 统一网络客户端工厂（供元数据中心、插件引擎、远程规则更新与 WebDAV 共用）
class DioFactory {
  DioFactory._();

  static Dio create({
    Duration connectTimeout = const Duration(seconds: 12),
    Duration receiveTimeout = const Duration(seconds: 18),
    Map<String, dynamic>? headers,
  }) {
    return Dio(
      BaseOptions(
        connectTimeout: connectTimeout,
        receiveTimeout: receiveTimeout,
        followRedirects: true,
        maxRedirects: 5,
        headers: <String, dynamic>{
          'User-Agent': 'LuminaPlay/1.0 (https://github.com/luminaplay/luminaplay)',
          'Accept': 'application/json, text/html, application/xml, */*',
          ...?headers,
        },
        validateStatus: (status) => status != null && status < 500,
      ),
    );
  }
}
