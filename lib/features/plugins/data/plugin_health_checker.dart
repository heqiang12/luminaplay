import 'dart:async';

import 'package:dio/dio.dart';

import '../../../core/models/media_models.dart';
import '../domain/media_provider.dart';
import '../domain/plugin_models.dart';
import '../engines/cms_json_engine.dart';
import '../engines/js_rule_engine.dart';
import '../engines/quark_cloud_client.dart';
import '../engines/quark_pan_search_engine.dart';
import '../engines/static_catalog_engine.dart';
import '../engines/tvbox_t4_engine.dart';
import '../engines/webdav_alist_provider.dart';
import '../engines/webview_media_sniffer.dart';
import '../engines/xpath_engine.dart';

/// 单条插件规则的测活状态
enum PluginHealthStatus {
  healthy('可用'),
  empty('无结果'),
  timeout('超时'),
  error('异常');

  const PluginHealthStatus(this.label);

  final String label;

  bool get isFailure => this == PluginHealthStatus.timeout || this == PluginHealthStatus.error;
}

/// 单条插件测活结果报告
class PluginHealthReport {
  const PluginHealthReport({
    required this.pluginId,
    required this.pluginName,
    required this.status,
    required this.latencyMs,
    required this.message,
  });

  final String pluginId;
  final String pluginName;
  final PluginHealthStatus status;
  final int latencyMs;
  final String message;
}

/// 批量测活实时进度
class PluginHealthProgress {
  const PluginHealthProgress({
    required this.completed,
    required this.total,
    required this.healthyCount,
    required this.failedCount,
    this.latest,
  });

  final int completed;
  final int total;
  final int healthyCount;
  final int failedCount;
  final PluginHealthReport? latest;

  double get ratio => total > 0 ? (completed / total).clamp(0.0, 1.0) : 0;
}

typedef PluginHealthProgressCallback = void Function(PluginHealthProgress progress);

/// 插件批量并发测活器（支持限流并发、单源超时隔离与实时进度回调）
class PluginHealthChecker {
  const PluginHealthChecker();

  MediaProvider _buildEngine(
    PluginManifest manifest, {
    required Dio dio,
    MediaStreamSniffer? sniffer,
  }) {
    switch (manifest.engine) {
      case PluginEngineType.cmsJson:
        return CmsJsonPluginEngine(manifest: manifest, dio: dio);
      case PluginEngineType.xpath:
        return XPathPluginEngine(manifest: manifest, dio: dio, sniffer: sniffer);
      case PluginEngineType.tvboxT4:
        return TvBoxT4PluginEngine(manifest: manifest, dio: dio, sniffer: sniffer);
      case PluginEngineType.jsRule:
        return JsRulePluginEngine(manifest: manifest, dio: dio, sniffer: sniffer);
      case PluginEngineType.quarkPanSearch:
        return QuarkPanSearchPluginEngine(
          manifest: manifest,
          dio: dio,
          quarkClient: QuarkCloudClient(dio: dio, cookie: ''),
        );
      case PluginEngineType.staticCatalog:
        return StaticCatalogPluginEngine(manifest: manifest);
      case PluginEngineType.alistWebdav:
        return WebDavAlistProvider(
          mount: CloudMountConfig(
            id: manifest.id,
            name: manifest.name,
            protocol: CloudMountProtocol.fromCode(manifest.config['protocol']?.toString()),
            baseUrl: manifest.baseUrl,
            rootPath: (manifest.config['rootPath'] ?? '/').toString(),
            username: (manifest.config['username'] ?? '').toString(),
            secretToken: (manifest.config['secretToken'] ?? '').toString(),
            createdAt: 0,
          ),
          dio: dio,
        );
    }
  }

  /// 对单条插件执行测活（优先探测分类/最新列表或关键词检索）
  Future<PluginHealthReport> checkOne(
    PluginManifest manifest, {
    required Dio dio,
    MediaStreamSniffer? sniffer,
    String probeKeyword = '喜剧',
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final sw = Stopwatch()..start();
    try {
      final engine = _buildEngine(manifest, dio: dio, sniffer: sniffer);
      if (engine is StaticCatalogPluginEngine) {
        final page = await engine.browseCategory(page: 1).timeout(timeout);
        sw.stop();
        return PluginHealthReport(
          pluginId: manifest.id,
          pluginName: manifest.name,
          status: page.items.isNotEmpty ? PluginHealthStatus.healthy : PluginHealthStatus.empty,
          latencyMs: sw.elapsedMilliseconds,
          message: '内置开源源 · ${page.items.length} 条可播',
        );
      }

      if (engine is BrowsableMediaProvider) {
        final cats = await engine.fetchCategories().timeout(timeout);
        final realCatCount = cats.where((c) => c.id.isNotEmpty).length;
        if (realCatCount > 0) {
          sw.stop();
          return PluginHealthReport(
            pluginId: manifest.id,
            pluginName: manifest.name,
            status: PluginHealthStatus.healthy,
            latencyMs: sw.elapsedMilliseconds,
            message: '正常 · $realCatCount 个分类',
          );
        }
      }

      final matches = await engine.search(probeKeyword).timeout(timeout);
      sw.stop();
      if (matches.isNotEmpty) {
        return PluginHealthReport(
          pluginId: manifest.id,
          pluginName: manifest.name,
          status: PluginHealthStatus.healthy,
          latencyMs: sw.elapsedMilliseconds,
          message: '正常 · 搜到 ${matches.length} 条',
        );
      }
      return PluginHealthReport(
        pluginId: manifest.id,
        pluginName: manifest.name,
        status: PluginHealthStatus.empty,
        latencyMs: sw.elapsedMilliseconds,
        message: '接口可通但未命中「$probeKeyword」',
      );
    } on TimeoutException {
      sw.stop();
      return PluginHealthReport(
        pluginId: manifest.id,
        pluginName: manifest.name,
        status: PluginHealthStatus.timeout,
        latencyMs: sw.elapsedMilliseconds,
        message: '请求超时 (>${timeout.inSeconds}s)',
      );
    } catch (e) {
      sw.stop();
      final shortMsg = e.toString().replaceFirst('Exception: ', '');
      return PluginHealthReport(
        pluginId: manifest.id,
        pluginName: manifest.name,
        status: PluginHealthStatus.error,
        latencyMs: sw.elapsedMilliseconds,
        message: shortMsg.length > 60 ? '${shortMsg.substring(0, 60)}...' : shortMsg,
      );
    }
  }

  /// 并发限流批量测活
  Future<List<PluginHealthReport>> checkBatch(
    List<PluginManifest> manifests, {
    required Dio dio,
    MediaStreamSniffer? sniffer,
    String probeKeyword = '喜剧',
    int maxConcurrency = 5,
    Duration timeout = const Duration(seconds: 10),
    PluginHealthProgressCallback? onProgress,
  }) async {
    if (manifests.isEmpty) return const <PluginHealthReport>[];

    final reports = <PluginHealthReport>[];
    final batchSize = maxConcurrency < 1 ? 1 : maxConcurrency;
    var completed = 0;
    var healthyCount = 0;
    var failedCount = 0;

    for (var i = 0; i < manifests.length; i += batchSize) {
      final end = (i + batchSize > manifests.length) ? manifests.length : i + batchSize;
      final chunk = manifests.sublist(i, end);

      await Future.wait(
        chunk.map((m) async {
          final report = await checkOne(
            m,
            dio: dio,
            sniffer: sniffer,
            probeKeyword: probeKeyword,
            timeout: timeout,
          );
          reports.add(report);
          completed++;
          if (report.status == PluginHealthStatus.healthy) {
            healthyCount++;
          } else if (report.status.isFailure) {
            failedCount++;
          }
          onProgress?.call(
            PluginHealthProgress(
              completed: completed,
              total: manifests.length,
              healthyCount: healthyCount,
              failedCount: failedCount,
              latest: report,
            ),
          );
        }),
      );
    }

    // 排序：可用且延迟低优先 -> 空结果 -> 超时/异常
    reports.sort((a, b) {
      final statusCmp = a.status.index.compareTo(b.status.index);
      if (statusCmp != 0) return statusCmp;
      return a.latencyMs.compareTo(b.latencyMs);
    });
    return reports;
  }
}
