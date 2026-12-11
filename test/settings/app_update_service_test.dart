import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:luminaplay/core/network/dio_factory.dart';
import 'package:luminaplay/core/providers/storage_providers.dart';
import 'package:luminaplay/core/storage/app_database.dart';
import 'package:luminaplay/features/settings/data/app_update_service.dart';
import 'package:luminaplay/features/settings/presentation/settings_page.dart';
import 'package:luminaplay/features/settings/providers/update_providers.dart';
import 'package:material_ui/material_ui.dart';

class _FakeAppUpdateService extends AppUpdateService {
  @override
  Future<AppReleaseInfo> checkForUpdate({
    required Dio dio,
    String currentVersion = '1.0.0',
    String? apiUrlOverride,
    List<String>? androidAbisOverride,
    bool? isAndroidOverride,
    bool? isWindowsOverride,
  }) async {
    return const AppReleaseInfo(
      tagName: 'v1.2.0',
      version: '1.2.0',
      currentVersion: '1.0.0',
      hasUpdate: true,
      releaseNotes: '- 新增片源直览与一键批量测活\n- 优化移动端窄屏排版',
      htmlUrl: 'https://github.com/heqiang12/luminaplay/releases/tag/v1.2.0',
      publishedAt: '2026-12-11T12:00:00Z',
      assets: <AppReleaseAsset>[
        AppReleaseAsset(
          name: 'LuminaPlay-v1.2.0-windows-x64-portable.zip',
          downloadUrl: 'https://example.test/win.zip',
          sizeBytes: 38 * 1024 * 1024,
        ),
      ],
      matchedAsset: AppReleaseAsset(
        name: 'LuminaPlay-v1.2.0-windows-x64-portable.zip',
        downloadUrl: 'https://example.test/win.zip',
        sizeBytes: 38 * 1024 * 1024,
      ),
    );
  }
}

void main() {
  group('App 自动升级引擎与 GitHub Releases 匹配测试', () {
    late HttpServer server;
    late String baseUrl;

    setUpAll(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      baseUrl = 'http://127.0.0.1:${server.port}';

      server.listen((HttpRequest req) async {
        if (req.uri.path == '/releases/latest') {
          req.response.headers.contentType = ContentType.json;
          req.response.write(
            jsonEncode(<String, dynamic>{
              'tag_name': 'v1.2.0',
              'body': '正式更新日志：优化播放器与片源直览',
              'html_url': 'https://github.com/heqiang12/luminaplay/releases/tag/v1.2.0',
              'published_at': '2026-12-11T12:00:00Z',
              'assets': <Map<String, dynamic>>[
                <String, dynamic>{
                  'name': 'LuminaPlay-v1.2.0-windows-x64-portable.zip',
                  'browser_download_url': '$baseUrl/dl/win.zip',
                  'size': 1024,
                },
                <String, dynamic>{
                  'name': 'LuminaPlay-v1.2.0-android-arm64-v8a.apk',
                  'browser_download_url': '$baseUrl/dl/arm64.apk',
                  'size': 2048,
                },
                <String, dynamic>{
                  'name': 'LuminaPlay-v1.2.0-android-armeabi-v7a.apk',
                  'browser_download_url': '$baseUrl/dl/v7a.apk',
                  'size': 1800,
                },
                <String, dynamic>{
                  'name': 'SHA256SUMS.txt',
                  'browser_download_url': '$baseUrl/dl/SHA256SUMS.txt',
                  'size': 256,
                },
              ],
            }),
          );
          await req.response.close();
          return;
        }

        if (req.uri.path == '/dl/win.zip') {
          req.response.headers.contentType = ContentType.binary;
          req.response.add(List<int>.filled(1024, 65));
          await req.response.close();
          return;
        }

        req.response.statusCode = 404;
        await req.response.close();
      });
    });

    tearDownAll(() async {
      await server.close(force: true);
    });

    test('AppUpdateService 精准比对 SemVer 并按平台与 Android ABI 匹配安装包且支持流式下载', () async {
      HttpOverrides.global = null;
      const service = AppUpdateService();
      final dio = DioFactory.create();

      // 1. Windows 匹配便携 zip
      final winInfo = await service.checkForUpdate(
        dio: dio,
        currentVersion: '1.0.0',
        apiUrlOverride: '$baseUrl/releases/latest',
        isAndroidOverride: false,
        isWindowsOverride: true,
      );
      expect(winInfo.hasUpdate, isTrue);
      expect(winInfo.version, '1.2.0');
      expect(winInfo.matchedAsset?.name, 'LuminaPlay-v1.2.0-windows-x64-portable.zip');

      // 2. Android arm64-v8a 匹配 64 位 APK
      final arm64Info = await service.checkForUpdate(
        dio: dio,
        currentVersion: '1.0.0',
        apiUrlOverride: '$baseUrl/releases/latest',
        isAndroidOverride: true,
        isWindowsOverride: false,
        androidAbisOverride: const <String>['arm64-v8a', 'armeabi-v7a'],
      );
      expect(arm64Info.matchedAsset?.name, 'LuminaPlay-v1.2.0-android-arm64-v8a.apk');

      // 3. 已是最新版时 hasUpdate 为 false
      final upToDate = await service.checkForUpdate(
        dio: dio,
        currentVersion: '1.2.0',
        apiUrlOverride: '$baseUrl/releases/latest',
        isAndroidOverride: false,
        isWindowsOverride: true,
      );
      expect(upToDate.hasUpdate, isFalse);

      // 4. 真实流式下载至临时目录并校验字节数与进度回调
      final tempDir = await Directory.systemTemp.createTemp('luminaplay_update_test_');
      addTearDown(() => tempDir.delete(recursive: true));
      var lastReceived = 0;
      final file = await service.downloadAsset(
        dio: dio,
        asset: winInfo.matchedAsset!,
        targetDirOverride: tempDir,
        onProgress: (r, _) => lastReceived = r,
      );
      expect(await file.exists(), isTrue);
      expect(await file.length(), 1024);
      expect(lastReceived, 1024);
    });

    testWidgets('SettingsPage 点击「检查客户端更新」弹出新版本升级窗口并展示更新日志与适配包', (
      tester,
    ) async {
      final db = await AppDatabase.openInMemory();
      addTearDown(db.close);

      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            appUpdateServiceProvider.overrideWithValue(_FakeAppUpdateService()),
          ],
          child: const MaterialApp(home: SettingsPage()),
        ),
      );
      await tester.pumpAndSettle();

      final checkBtn = find.byKey(const Key('check_app_update_button'));
      await tester.scrollUntilVisible(
        checkBtn,
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();

      await tester.tap(checkBtn);
      await tester.pumpAndSettle();

      expect(find.text('发现新版本 v1.2.0'), findsOneWidget);
      expect(find.textContaining('LuminaPlay-v1.2.0-windows-x64-portable.zip'), findsOneWidget);
      expect(find.byKey(const Key('confirm_download_update_button')), findsOneWidget);

      await tester.tap(find.text('稍后'));
      await tester.pumpAndSettle();
      expect(find.text('发现新版本 v1.2.0'), findsNothing);
    });
  });
}
