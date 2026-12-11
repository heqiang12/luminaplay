import 'dart:convert';

import 'package:dio/dio.dart';

import '../../../core/constants/app_constants.dart';
import '../../../core/models/media_models.dart';
import '../domain/plugin_models.dart';
import 'plugin_update_manager.dart';

/// 解析后的 GitHub 仓库定位信息
class ParsedGitHubRepoRef {
  const ParsedGitHubRepoRef({
    required this.owner,
    required this.repo,
    this.branch,
    this.subPath = '',
    this.directFileUrl,
  });

  final String owner;
  final String repo;
  final String? branch;
  final String subPath;
  final String? directFileUrl;
}

/// 批量导入实时进度快照
class GitHubImportProgress {
  const GitHubImportProgress({
    required this.stage,
    this.completed = 0,
    this.total = 0,
    this.successCount = 0,
    this.failedCount = 0,
  });

  final String stage;
  final int completed;
  final int total;
  final int successCount;
  final int failedCount;

  double? get ratio => total > 0 ? (completed / total).clamp(0.0, 1.0) : null;
}

/// 一键导入结果汇总
class GitHubImportResult {
  const GitHubImportResult({
    required this.manifests,
    this.resolvedIndexUrl,
    this.suggestedRepoName = '',
    this.skippedIncompatibleCount = 0,
    this.failedItems = const <String>[],
  });

  final List<PluginManifest> manifests;
  final String? resolvedIndexUrl;
  final String suggestedRepoName;
  final int skippedIncompatibleCount;
  final List<String> failedItems;
}

typedef GitHubImportProgressCallback = void Function(GitHubImportProgress progress);

/// 通用 GitHub 规则仓库一键导入引擎：
/// - 自动识别仓库主页（`github.com/owner/repo`）、子目录（`/tree/branch/dir`）或 `index.json` 直链
/// - 优先拉取 `index.json`（自动探测 `main`/`master`），若无索引则回退扫描 GitHub Contents API 中的所有 `.json`
/// - 自动兼容星幕标准规则与 Kazumi 原生规则格式，并发限流拉取并回调实时进度
class GitHubRepoRuleImporter {
  const GitHubRepoRuleImporter({
    this.rawHostBase = 'https://raw.githubusercontent.com',
    this.apiHostBase = 'https://api.github.com',
    this.clientApiLevel = AppConstants.currentPluginApiLevel,
  });

  final String rawHostBase;
  final String apiHostBase;
  final int clientApiLevel;

  static const Set<String> _ignoredJsonNames = <String>{
    'index.json',
    'package.json',
    'package-lock.json',
    'tsconfig.json',
    'composer.json',
  };

  static const Set<String> _ignoredJsNames = <String>{
    'drpy.js',
    'drpy2.js',
    'drpy2.min.js',
    'cheerio.js',
    'cheerio.min.js',
    'crypto-js.js',
    'crypto-js.min.js',
    'gbk.js',
    'jinja.js',
    'cat.js',
    '模版.js',
    '模板.js',
    'template.js',
  };

  /// 解析用户输入的 GitHub 仓库或 Raw 链接
  static ParsedGitHubRepoRef? parseRepoInput(String rawInput) {
    final trimmed = rawInput.trim();
    if (trimmed.isEmpty) return null;

    // 1. https://github.com/owner/repo/blob/branch/path.json -> 直接单文件或 index.json
    final blobMatch = RegExp(
      r'^https?://github\.com/([^/]+)/([^/]+)/blob/([^/]+)/(.+)$',
      caseSensitive: false,
    ).firstMatch(trimmed);
    if (blobMatch != null) {
      final owner = blobMatch.group(1)!;
      final repo = blobMatch.group(2)!.replaceFirst(RegExp(r'\.git$'), '');
      final branch = blobMatch.group(3)!;
      final path = blobMatch.group(4)!;
      return ParsedGitHubRepoRef(
        owner: owner,
        repo: repo,
        branch: branch,
        subPath: path,
        directFileUrl: PluginUpdateManager.normalizeRemoteUrl(trimmed),
      );
    }

    // 2. https://github.com/owner/repo/tree/branch(/subPath)
    final treeMatch = RegExp(
      r'^https?://github\.com/([^/]+)/([^/]+)/tree/([^/]+)(?:/(.*))?$',
      caseSensitive: false,
    ).firstMatch(trimmed);
    if (treeMatch != null) {
      final owner = treeMatch.group(1)!;
      final repo = treeMatch.group(2)!.replaceFirst(RegExp(r'\.git$'), '');
      final branch = treeMatch.group(3)!;
      final sub = (treeMatch.group(4) ?? '').replaceAll(RegExp(r'^/+|/+$'), '');
      return ParsedGitHubRepoRef(
        owner: owner,
        repo: repo,
        branch: branch,
        subPath: sub,
      );
    }

    // 3. https://github.com/owner/repo(.git)?
    final rootMatch = RegExp(
      r'^https?://github\.com/([^/]+)/([^/]+)/?$',
      caseSensitive: false,
    ).firstMatch(trimmed);
    if (rootMatch != null) {
      final owner = rootMatch.group(1)!;
      final repo = rootMatch.group(2)!.replaceFirst(RegExp(r'\.git$'), '');
      return ParsedGitHubRepoRef(owner: owner, repo: repo);
    }

    // 4. 其它直接指向 index.json 或规则 JSON 的 URL（如 raw.githubusercontent.com / 自建仓库）
    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      final uri = Uri.tryParse(trimmed);
      final segs = uri?.pathSegments.where((s) => s.isNotEmpty).toList() ?? const <String>[];
      return ParsedGitHubRepoRef(
        owner: segs.isNotEmpty ? segs.first : 'custom',
        repo: segs.length >= 2 ? segs[1] : (uri?.host ?? 'rules'),
        directFileUrl: trimmed,
      );
    }

    return null;
  }

  /// 一键扫描并批量下载解析仓库中的所有 JSON 规则
  Future<GitHubImportResult> importFromUrl({
    required Dio dio,
    required String repoUrl,
    String mirrorPrefix = '',
    bool enableImported = true,
    int maxConcurrency = 5,
    GitHubImportProgressCallback? onProgress,
  }) async {
    final parsed = parseRepoInput(repoUrl);
    if (parsed == null) {
      throw const FormatException('请输入有效的 GitHub 仓库地址或规则 JSON 链接');
    }

    final repoDisplayName = parsed.repo;
    onProgress?.call(const GitHubImportProgress(stage: '正在探测仓库规则清单...'));

    // 如果用户直接传入了单个 `.js` 规则文件链接（例如 DRPY JS 规则）
    if (parsed.directFileUrl != null &&
        parsed.directFileUrl!.toLowerCase().split('?').first.endsWith('.js')) {
      final dlUrl = PluginUpdateManager.applyMirror(mirrorPrefix, parsed.directFileUrl!);
      final res = await dio.get<String>(
        dlUrl,
        options: Options(responseType: ResponseType.plain),
      );
      if (res.statusCode != 200 || res.data == null || res.data!.trim().isEmpty) {
        throw Exception('拉取远程 JS 规则失败 (HTTP ${res.statusCode})');
      }
      final fileName = Uri.tryParse(parsed.directFileUrl!)?.pathSegments.lastOrNull ?? 'JS 规则';
      final manifest = PluginManifest.fromJsScript(
        script: res.data!,
        fallbackName: Uri.decodeComponent(fileName),
        sourceUrl: parsed.directFileUrl,
        enabled: enableImported,
      );
      return GitHubImportResult(
        manifests: <PluginManifest>[manifest],
        suggestedRepoName: repoDisplayName,
      );
    }

    // 通道 1：如果传入的是直链（如 index.json 或单文件），或尝试探测 main/master 的 index.json
    final indexCandidates = <String>[];
    if (parsed.directFileUrl != null) {
      indexCandidates.add(parsed.directFileUrl!);
    } else {
      final branches = parsed.branch != null ? <String>[parsed.branch!] : <String>['main', 'master'];
      final prefixPath = parsed.subPath.isEmpty ? '' : '${parsed.subPath}/';
      for (final b in branches) {
        indexCandidates.add('$rawHostBase/${parsed.owner}/${parsed.repo}/$b/${prefixPath}index.json');
      }
    }

    RemotePluginIndex? discoveredIndex;
    String? activeIndexUrl;

    for (final candidate in indexCandidates) {
      try {
        final fetchUrl = PluginUpdateManager.applyMirror(mirrorPrefix, candidate);
        final res = await dio.get<String>(
          fetchUrl,
          options: Options(responseType: ResponseType.plain),
        );
        if (res.statusCode == 200 && res.data != null) {
          final body = res.data!.trimLeft();
          if (!body.startsWith('<')) {
            final decoded = jsonDecode(body);
            final idx = RemotePluginIndex.fromDynamic(decoded);
            if (idx.plugins.isNotEmpty) {
              discoveredIndex = idx;
              activeIndexUrl = candidate;
              break;
            }
          }
        }
      } catch (_) {
        // 尝试下一个分支或回退至 GitHub Contents API
      }
    }

    final downloadTargets = <_RuleDownloadTask>[];
    final immediateManifests = <PluginManifest>[];
    var skippedIncompatible = 0;

    if (discoveredIndex != null && activeIndexUrl != null) {
      final virtualSub = PluginSubscription(
        id: 'tmp',
        name: repoDisplayName,
        indexUrl: activeIndexUrl,
        mirrorPrefix: mirrorPrefix,
      );
      for (final entry in discoveredIndex.plugins) {
        if (entry.apiLevel > clientApiLevel) {
          skippedIncompatible++;
          continue;
        }
        if (entry.inlineManifest != null) {
          immediateManifests.add(entry.inlineManifest!.copyWith(enabled: enableImported));
        } else {
          final url = PluginUpdateManager.resolveRuleFileUrl(virtualSub, entry.file);
          downloadTargets.add(_RuleDownloadTask(label: entry.name, url: url));
        }
      }
    } else if (parsed.directFileUrl == null) {
      // 通道 2：无 index.json 时，自动调用 GitHub Contents API 扫描目录下全部 *.json 与 *.js（DRPY/标准 JS 规则）
      onProgress?.call(
        const GitHubImportProgress(stage: '未检测到 index.json，正在扫描仓库内全部 JSON / JS 规则文件...'),
      );
      final apiPath = parsed.subPath.isEmpty
          ? '$apiHostBase/repos/${parsed.owner}/${parsed.repo}/contents'
          : '$apiHostBase/repos/${parsed.owner}/${parsed.repo}/contents/${parsed.subPath}';
      final res = await dio.get<dynamic>(
        apiPath,
        queryParameters: parsed.branch != null ? <String, dynamic>{'ref': parsed.branch} : null,
        options: Options(
          headers: const <String, String>{'Accept': 'application/vnd.github+json'},
        ),
      );
      if (res.statusCode != 200 || res.data is! List<dynamic>) {
        throw Exception(
          '无法读取 GitHub 仓库内容 (HTTP ${res.statusCode})；请检查仓库地址是否正确，或填写国内加速镜像前缀。',
        );
      }
      for (final item in res.data as List<dynamic>) {
        if (item is! Map<String, dynamic>) continue;
        if (item['type'] != 'file') continue;
        final fileName = (item['name'] ?? '').toString();
        final lower = fileName.toLowerCase();
        final isRuleJson = lower.endsWith('.json') && !_ignoredJsonNames.contains(lower);
        final isRuleJs = lower.endsWith('.js') &&
            !lower.endsWith('.min.js') &&
            !_ignoredJsNames.contains(lower);
        if (!isRuleJson && !isRuleJs) continue;
        final rawDl = (item['download_url'] ?? '').toString().trim();
        if (rawDl.isEmpty) continue;
        downloadTargets.add(
          _RuleDownloadTask(
            label: fileName,
            url: PluginUpdateManager.applyMirror(mirrorPrefix, rawDl),
            rawSourceUrl: rawDl,
            isJsRule: isRuleJs,
          ),
        );
      }
    }

    if (downloadTargets.isEmpty && immediateManifests.isEmpty) {
      throw Exception('在该地址下未找到可导入的 JSON 或 JS 规则文件');
    }

    // 限流并发批量下载解析规则
    final manifests = <PluginManifest>[...immediateManifests];
    final failedItems = <String>[];
    final total = downloadTargets.length + immediateManifests.length;
    var completed = immediateManifests.length;

    onProgress?.call(
      GitHubImportProgress(
        stage: '发现 $total 条规则，正在并发下载解析...',
        completed: completed,
        total: total,
        successCount: manifests.length,
        failedCount: 0,
      ),
    );

    final batchSize = maxConcurrency < 1 ? 1 : maxConcurrency;
    for (var start = 0; start < downloadTargets.length; start += batchSize) {
      final end = (start + batchSize > downloadTargets.length)
          ? downloadTargets.length
          : start + batchSize;
      final batch = downloadTargets.sublist(start, end);

      await Future.wait(
        batch.map((task) async {
          try {
            final res = await dio
                .get<String>(
                  task.url,
                  options: Options(responseType: ResponseType.plain),
                )
                .timeout(const Duration(seconds: 15));
            if (res.statusCode != 200 || res.data == null) {
              failedItems.add('${task.label} (HTTP ${res.statusCode})');
              return;
            }
            final body = res.data!.trimLeft();
            if (body.startsWith('<')) {
              failedItems.add('${task.label} (返回非规则网页)');
              return;
            }
            if (task.isJsRule) {
              final m = PluginManifest.fromJsScript(
                script: res.data!,
                fallbackName: task.label,
                sourceUrl: task.rawSourceUrl ?? task.url,
                enabled: enableImported,
              );
              manifests.add(m);
            } else {
              final decoded = jsonDecode(body);
              if (decoded is Map<String, dynamic>) {
                final m = PluginManifest.fromJson(decoded);
                if (m.apiLevel > clientApiLevel) {
                  skippedIncompatible++;
                } else {
                  manifests.add(m.copyWith(enabled: enableImported));
                }
              } else {
                failedItems.add('${task.label} (JSON 结构非规则对象)');
              }
            }
          } catch (e) {
            failedItems.add('${task.label}: $e');
          } finally {
            completed++;
            onProgress?.call(
              GitHubImportProgress(
                stage: '正在导入规则 ($completed / $total)...',
                completed: completed,
                total: total,
                successCount: manifests.length,
                failedCount: failedItems.length,
              ),
            );
          }
        }),
      );
    }

    return GitHubImportResult(
      manifests: manifests,
      resolvedIndexUrl: activeIndexUrl,
      suggestedRepoName: repoDisplayName,
      skippedIncompatibleCount: skippedIncompatible,
      failedItems: failedItems,
    );
  }
}

class _RuleDownloadTask {
  const _RuleDownloadTask({
    required this.label,
    required this.url,
    this.rawSourceUrl,
    this.isJsRule = false,
  });

  final String label;
  final String url;
  final String? rawSourceUrl;
  final bool isJsRule;
}
