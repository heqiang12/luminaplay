import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';

import '../../../core/constants/app_constants.dart';
import '../../../core/models/media_models.dart';
import '../../../core/utils/formatters.dart';
import '../../history/data/history_repository.dart';
import '../domain/plugin_models.dart';
import 'plugin_storage_service.dart';

/// 远程规则仓库拉取与启动自动增量热更新管理器（兼容星幕、KazumiRules 与 GitHub 网页链接自动转 Raw）
class PluginUpdateManager {
  PluginUpdateManager({
    required this.dio,
    required this.storage,
    required this.subscriptionRepo,
    this.clientApiLevel = AppConstants.currentPluginApiLevel,
  });

  final Dio dio;
  final PluginStorageService storage;
  final SubscriptionRepository subscriptionRepo;
  final int clientApiLevel;

  /// 拉取单个远程订阅仓库的 `index.json` 清单（自动兼容 GitHub `/blob/` 链接与单规则文件）
  Future<RemotePluginIndex> fetchRemoteIndex(PluginSubscription subscription) async {
    final normalizedIndex = normalizeRemoteUrl(subscription.indexUrl);
    final targetUrl = applyMirror(subscription.mirrorPrefix, normalizedIndex);
    final res = await dio.get<String>(
      targetUrl,
      options: Options(responseType: ResponseType.plain),
    );
    if (res.statusCode != 200 || res.data == null) {
      throw Exception('拉取规则索引失败 (${subscription.name}, HTTP ${res.statusCode})');
    }

    final body = res.data!.trimLeft();
    if (body.startsWith('<!DOCTYPE') || body.startsWith('<html') || body.startsWith('<HTML')) {
      throw const FormatException(
        '远程地址返回的是 HTML 网页而非 JSON 文件，请确认链接指向原始 JSON（Raw 地址）或网络代理未被拦截',
      );
    }

    final decoded = jsonDecode(body);
    return RemotePluginIndex.fromDynamic(decoded);
  }

  /// 从远程订阅仓库安装或更新指定单条规则（支持内联单文件、apiLevel 校验与可选 SHA-256 校验）
  Future<PluginManifest> installRemoteEntry(
    PluginSubscription subscription,
    RemotePluginIndexEntry entry, {
    bool preserveLocalState = true,
  }) async {
    if (entry.apiLevel > clientApiLevel) {
      throw Exception(
        '规则「${entry.name}」需要插件引擎 apiLevel ${entry.apiLevel}（当前客户端仅支持 $clientApiLevel），请先升级客户端',
      );
    }

    // 单规则文件直连订阅场景：直接使用已解析的 inlineManifest
    if (entry.inlineManifest != null) {
      final manifest = entry.inlineManifest!;
      await storage.upsertPlugin(manifest, preserveLocalState: preserveLocalState);
      return manifest;
    }

    final fileUrl = resolveRuleFileUrl(subscription, entry.file);
    final res = await dio.get<String>(
      fileUrl,
      options: Options(responseType: ResponseType.plain),
    );
    if (res.statusCode != 200 || res.data == null) {
      throw Exception('下载规则文件失败 (${entry.file}, HTTP ${res.statusCode})');
    }

    final rawText = res.data!;
    final trimmed = rawText.trimLeft();
    if (trimmed.startsWith('<!DOCTYPE') || trimmed.startsWith('<html')) {
      throw const FormatException('下载规则文件时返回了 HTML 网页而非 JSON，请检查仓库链接或镜像前缀');
    }

    if (entry.sha256.isNotEmpty) {
      final actualHash = sha256.convert(utf8.encode(rawText)).toString().toLowerCase();
      if (actualHash != entry.sha256.toLowerCase()) {
        throw Exception('规则「${entry.name}」SHA-256 校验未通过，已拒绝写入');
      }
    }

    final decoded = jsonDecode(rawText) as Map<String, dynamic>;
    final manifest = PluginManifest.fromJson(decoded);
    if (manifest.apiLevel > clientApiLevel) {
      throw Exception('规则文件实际 apiLevel (${manifest.apiLevel}) 超出客户端支持范围');
    }

    await storage.upsertPlugin(manifest, preserveLocalState: preserveLocalState);
    return manifest;
  }

  /// 遍历所有已启用的订阅仓库，对本地已安装的规则执行增量版本号检查与热更新
  Future<PluginUpdateReport> checkAndUpdateInstalled() async {
    final subscriptions = await subscriptionRepo.getEnabled();
    if (subscriptions.isEmpty) {
      return const PluginUpdateReport();
    }

    final localPlugins = await storage.loadAll();
    final localMap = <String, PluginManifest>{
      for (final p in localPlugins) p.id: p,
    };

    final updatedIds = <String>[];
    final skippedIncompatibleIds = <String>[];
    final errors = <String>[];

    for (final sub in subscriptions) {
      try {
        final remoteIndex = await fetchRemoteIndex(sub);
        for (final entry in remoteIndex.plugins) {
          final local = localMap[entry.id];
          if (local == null) {
            continue;
          }
          if (entry.apiLevel > clientApiLevel) {
            skippedIncompatibleIds.add(entry.id);
            continue;
          }
          if (compareSemVer(entry.version, local.version) > 0) {
            final updated = await installRemoteEntry(
              sub,
              entry,
              preserveLocalState: true,
            );
            localMap[updated.id] = updated;
            updatedIds.add(updated.id);
          }
        }
        await subscriptionRepo.updateLastSyncedAt(
          sub.id,
          DateTime.now().millisecondsSinceEpoch,
        );
      } catch (e) {
        errors.add('${sub.name}: $e');
      }
    }

    return PluginUpdateReport(
      checkedRepos: subscriptions.length,
      updatedIds: updatedIds,
      skippedIncompatibleIds: skippedIncompatibleIds,
      errors: errors,
    );
  }

  /// 智能规范化常见 GitHub 网页链接为 Raw 原始 JSON 地址：
  /// 1. `https://github.com/owner/repo/blob/branch/path.json` -> `https://raw.githubusercontent.com/owner/repo/branch/path.json`
  /// 2. `https://github.com/owner/repo` -> `https://raw.githubusercontent.com/owner/repo/main/index.json`
  static String normalizeRemoteUrl(String rawUrl) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) return trimmed;

    final blobMatch = RegExp(
      r'^https?://github\.com/([^/]+)/([^/]+)/blob/([^/]+)/(.+)$',
      caseSensitive: false,
    ).firstMatch(trimmed);
    if (blobMatch != null) {
      return 'https://raw.githubusercontent.com/${blobMatch.group(1)}/${blobMatch.group(2)}/${blobMatch.group(3)}/${blobMatch.group(4)}';
    }

    final repoRootMatch = RegExp(
      r'^https?://github\.com/([^/]+)/([^/]+)/?$',
      caseSensitive: false,
    ).firstMatch(trimmed);
    if (repoRootMatch != null) {
      final repo = repoRootMatch.group(2)!.replaceFirst(RegExp(r'\.git$'), '');
      return 'https://raw.githubusercontent.com/${repoRootMatch.group(1)}/$repo/main/index.json';
    }

    return trimmed;
  }

  /// 拼接国内 GitHub 加速镜像前缀
  static String applyMirror(String mirrorPrefix, String rawUrl) {
    final prefix = mirrorPrefix.trim();
    if (prefix.isEmpty) return rawUrl;
    final normalizedPrefix = prefix.endsWith('/') ? prefix : '$prefix/';
    return '$normalizedPrefix$rawUrl';
  }

  /// 将 index.json 中的相对 `file` 路径解析为完整下载地址
  static String resolveRuleFileUrl(PluginSubscription subscription, String filePath) {
    if (filePath.startsWith('http://') || filePath.startsWith('https://')) {
      return applyMirror(subscription.mirrorPrefix, normalizeRemoteUrl(filePath));
    }
    final normalizedIndex = normalizeRemoteUrl(subscription.indexUrl);
    final resolved = Uri.parse(normalizedIndex).resolve(filePath).toString();
    return applyMirror(subscription.mirrorPrefix, resolved);
  }
}
