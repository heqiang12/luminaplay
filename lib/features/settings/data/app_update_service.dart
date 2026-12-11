import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../../core/constants/app_constants.dart';
import '../../../core/utils/formatters.dart';
import '../../plugins/data/plugin_update_manager.dart';

/// GitHub Release 单个附件包描述
class AppReleaseAsset {
  const AppReleaseAsset({
    required this.name,
    required this.downloadUrl,
    required this.sizeBytes,
  });

  final String name;
  final String downloadUrl;
  final int sizeBytes;

  factory AppReleaseAsset.fromJson(Map<String, dynamic> json) {
    return AppReleaseAsset(
      name: (json['name'] ?? '').toString().trim(),
      downloadUrl: (json['browser_download_url'] ?? '').toString().trim(),
      sizeBytes: (json['size'] is num) ? (json['size'] as num).toInt() : 0,
    );
  }

  String get formattedSize {
    if (sizeBytes <= 0) return '未知大小';
    final mb = sizeBytes / (1024 * 1024);
    return '${mb.toStringAsFixed(1)} MB';
  }
}

/// 客户端版本更新检测结果
class AppReleaseInfo {
  const AppReleaseInfo({
    required this.tagName,
    required this.version,
    required this.currentVersion,
    required this.hasUpdate,
    required this.releaseNotes,
    required this.htmlUrl,
    required this.publishedAt,
    required this.assets,
    this.matchedAsset,
  });

  final String tagName;
  final String version;
  final String currentVersion;
  final bool hasUpdate;
  final String releaseNotes;
  final String htmlUrl;
  final String publishedAt;
  final List<AppReleaseAsset> assets;
  final AppReleaseAsset? matchedAsset;
}

typedef DownloadProgressCallback = void Function(int receivedBytes, int totalBytes);

/// 星幕跨端客户端自动升级服务：
/// - 检测 GitHub Releases 最新版本（按 SemVer 比对）
/// - 按平台（Windows x64 便携包 / Android arm64-v8a|armeabi-v7a|x86_64 APK）精准匹配安装包
/// - 支持国内加速镜像前缀流式下载与取消
/// - Android 原生 FileProvider 调起系统安装器；Windows 独立 PowerShell 覆盖解压并自动重启
class AppUpdateService {
  const AppUpdateService();

  static const MethodChannel _androidChannel = MethodChannel('com.luminaplay.app/updater');

  /// 清理版本号前缀（`v1.2.3` -> `1.2.3`）
  static String normalizeVersion(String raw) {
    return raw.trim().replaceFirst(RegExp(r'^[vV]'), '').split('+').first.trim();
  }

  /// 查询当前 Android 设备的 ABI 优先级列表（Windows/测试环境返回空列表）
  Future<List<String>> getDeviceAndroidAbis() async {
    if (!Platform.isAndroid) return const <String>[];
    try {
      final abis = await _androidChannel.invokeListMethod<String>('getSupportedAbis');
      return abis ?? const <String>['arm64-v8a', 'armeabi-v7a'];
    } catch (_) {
      return const <String>['arm64-v8a', 'armeabi-v7a'];
    }
  }

  /// 从 Release 附件中按当前平台与 CPU 架构精准匹配最合适的安装包
  static AppReleaseAsset? matchBestAsset(
    List<AppReleaseAsset> assets, {
    required bool isAndroid,
    required bool isWindows,
    List<String> androidAbis = const <String>[],
  }) {
    if (assets.isEmpty) return null;

    if (isAndroid) {
      final apks = assets.where((a) => a.name.toLowerCase().endsWith('.apk')).toList();
      if (apks.isEmpty) return null;
      for (final abi in androidAbis) {
        final lowerAbi = abi.toLowerCase();
        for (final apk in apks) {
          if (apk.name.toLowerCase().contains(lowerAbi)) {
            return apk;
          }
        }
      }
      // 若设备 ABI 未精确命中，优先 arm64-v8a 或通用 APK
      for (final apk in apks) {
        final lower = apk.name.toLowerCase();
        if (lower.contains('universal') || lower.contains('arm64')) return apk;
      }
      return apks.first;
    }

    if (isWindows) {
      for (final asset in assets) {
        final lower = asset.name.toLowerCase();
        if (lower.contains('windows') && lower.endsWith('.zip')) {
          return asset;
        }
      }
      for (final asset in assets) {
        final lower = asset.name.toLowerCase();
        if (lower.contains('windows') && lower.endsWith('.exe')) {
          return asset;
        }
      }
      for (final asset in assets) {
        if (asset.name.toLowerCase().endsWith('.zip')) return asset;
      }
    }

    return null;
  }

  /// 检查 GitHub Releases 最新版本
  Future<AppReleaseInfo> checkForUpdate({
    required Dio dio,
    String currentVersion = AppConstants.appVersion,
    String? apiUrlOverride,
    List<String>? androidAbisOverride,
    bool? isAndroidOverride,
    bool? isWindowsOverride,
  }) async {
    final targetUrl = (apiUrlOverride != null && apiUrlOverride.trim().isNotEmpty)
        ? apiUrlOverride.trim()
        : AppConstants.githubReleaseApiUrl;

    final response = await dio.get<dynamic>(
      targetUrl,
      options: Options(
        headers: const <String, String>{
          'Accept': 'application/vnd.github+json',
        },
      ),
    );
    if (response.statusCode == 404) {
      // 尚未发布任何 Release
      return AppReleaseInfo(
        tagName: 'v$currentVersion',
        version: normalizeVersion(currentVersion),
        currentVersion: normalizeVersion(currentVersion),
        hasUpdate: false,
        releaseNotes: '当前仓库尚未发布正式版本。',
        htmlUrl: AppConstants.githubReleasesPageUrl,
        publishedAt: '',
        assets: const <AppReleaseAsset>[],
      );
    }
    if (response.statusCode != 200 || response.data is! Map<String, dynamic>) {
      throw Exception('查询最新版本失败 (HTTP ${response.statusCode})');
    }

    final map = response.data as Map<String, dynamic>;
    final tagName = (map['tag_name'] ?? '').toString().trim();
    final remoteVer = normalizeVersion(tagName);
    final localVer = normalizeVersion(currentVersion);
    final hasUpdate = remoteVer.isNotEmpty && compareSemVer(remoteVer, localVer) > 0;

    final rawAssets = map['assets'] as List<dynamic>? ?? const <dynamic>[];
    final assets = rawAssets
        .whereType<Map<String, dynamic>>()
        .map(AppReleaseAsset.fromJson)
        .where((a) => a.name.isNotEmpty && a.downloadUrl.isNotEmpty)
        .toList();

    final isAndroid = isAndroidOverride ?? Platform.isAndroid;
    final isWindows = isWindowsOverride ?? Platform.isWindows;
    final abis = isAndroid
        ? (androidAbisOverride ?? await getDeviceAndroidAbis())
        : const <String>[];

    final matched = matchBestAsset(
      assets,
      isAndroid: isAndroid,
      isWindows: isWindows,
      androidAbis: abis,
    );

    return AppReleaseInfo(
      tagName: tagName.isNotEmpty ? tagName : 'v$localVer',
      version: remoteVer.isNotEmpty ? remoteVer : localVer,
      currentVersion: localVer,
      hasUpdate: hasUpdate,
      releaseNotes: (map['body'] ?? '').toString().trim(),
      htmlUrl: (map['html_url'] ?? AppConstants.githubReleasesPageUrl).toString().trim(),
      publishedAt: (map['published_at'] ?? '').toString().trim(),
      assets: assets,
      matchedAsset: matched,
    );
  }

  /// 下载更新安装包至应用临时目录（支持加速镜像前缀、断点安全重命名与实时进度）
  Future<File> downloadAsset({
    required Dio dio,
    required AppReleaseAsset asset,
    String mirrorPrefix = '',
    DownloadProgressCallback? onProgress,
    CancelToken? cancelToken,
    Directory? targetDirOverride,
  }) async {
    final baseDir = targetDirOverride ?? await getTemporaryDirectory();
    final updateDir = Directory(p.join(baseDir.path, 'luminaplay_update'));
    if (!await updateDir.exists()) {
      await updateDir.create(recursive: true);
    }

    final finalFile = File(p.join(updateDir.path, asset.name));
    final partFile = File('${finalFile.path}.part');
    if (await partFile.exists()) {
      await partFile.delete();
    }

    final dlUrl = PluginUpdateManager.applyMirror(mirrorPrefix, asset.downloadUrl);
    await dio.download(
      dlUrl,
      partFile.path,
      cancelToken: cancelToken,
      onReceiveProgress: (received, total) {
        final effectiveTotal = total > 0 ? total : asset.sizeBytes;
        onProgress?.call(received, effectiveTotal);
      },
      options: Options(
        receiveTimeout: const Duration(minutes: 10),
        followRedirects: true,
      ),
    );

    if (await finalFile.exists()) {
      await finalFile.delete();
    }
    await partFile.rename(finalFile.path);
    return finalFile;
  }

  /// 执行安装：
  /// - Android：通过 FileProvider 调起系统原生 APK 安装器
  /// - Windows：释放独立 PowerShell 自更新脚本，等待进程退出后覆盖当前目录并自动重启
  Future<String> installDownloadedPackage(File packageFile) async {
    if (!await packageFile.exists()) {
      throw Exception('更新包文件不存在：${packageFile.path}');
    }

    if (Platform.isAndroid) {
      await _androidChannel.invokeMethod<dynamic>(
        'installApk',
        <String, String>{'path': packageFile.path},
      );
      return '已调起安卓系统安装器，请按系统提示确认覆盖升级。';
    }

    if (Platform.isWindows) {
      final exePath = Platform.resolvedExecutable;
      final appDir = File(exePath).parent.path;
      final lower = packageFile.path.toLowerCase();

      if (lower.endsWith('.zip')) {
        // 校验当前运行目录是否可写（若无权限或属于 flutter_tester 测试环境则打开目录由用户手动解压）
        final probeFile = File(p.join(appDir, '.luminaplay_write_probe'));
        var canWrite = false;
        try {
          await probeFile.writeAsString('ok');
          await probeFile.delete();
          canWrite = true;
        } catch (_) {
          canWrite = false;
        }

        if (!canWrite) {
          await Process.start('explorer.exe', <String>['/select,', packageFile.path]);
          return '当前安装目录需要管理员权限，已在资源管理器中打开新版本压缩包位置，请手动覆盖解压。';
        }

        final scriptFile = File(p.join(packageFile.parent.path, 'apply_update.ps1'));
        final escapedZip = packageFile.path.replaceAll("'", "''");
        final escapedDir = appDir.replaceAll("'", "''");
        final escapedExe = exePath.replaceAll("'", "''");

        final psContent = '''
\$ErrorActionPreference = 'Stop'
try {
  Wait-Process -Id $pid -Timeout 15 -ErrorAction SilentlyContinue
} catch {}
Start-Sleep -Milliseconds 800
Expand-Archive -LiteralPath '$escapedZip' -DestinationPath '$escapedDir' -Force
Start-Sleep -Milliseconds 400
Start-Process -FilePath '$escapedExe'
''';
        await scriptFile.writeAsString(psContent, flush: true);

        await Process.start(
          'powershell.exe',
          <String>[
            '-NoProfile',
            '-ExecutionPolicy',
            'Bypass',
            '-WindowStyle',
            'Hidden',
            '-File',
            scriptFile.path,
          ],
          mode: ProcessStartMode.detached,
        );

        // 延迟 300ms 退出当前进程，交由后台 PowerShell 完成覆盖并自动重开
        Future<void>.delayed(const Duration(milliseconds: 300), () => exit(0));
        return '正在退出并自动替换为最新版本，请稍候片刻软件将自动重启...';
      }

      if (lower.endsWith('.exe')) {
        await Process.start(packageFile.path, const <String>[], mode: ProcessStartMode.detached);
        return '已启动新版安装程序。';
      }
    }

    return '更新包已下载至：${packageFile.path}';
  }
}
