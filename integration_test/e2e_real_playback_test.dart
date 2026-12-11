import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:luminaplay/app/app.dart';
import 'package:luminaplay/core/providers/storage_providers.dart';
import 'package:luminaplay/core/storage/app_database.dart';
import 'package:luminaplay/features/history/data/history_repository.dart';
import 'package:luminaplay/features/plugins/data/plugin_storage_service.dart';
import 'package:luminaplay/features/plugins/providers/plugin_providers.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// 解析 `mm:ss` 或 `HH:mm:ss` 为秒数
int _parseClockToSeconds(String text) {
  final parts = text.trim().split(':').map((e) => int.tryParse(e) ?? 0).toList();
  if (parts.length == 2) return parts[0] * 60 + parts[1];
  if (parts.length == 3) return parts[0] * 3600 + parts[1] * 60 + parts[2];
  return 0;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('星幕 Windows 真机端到端全流程：发现 -> 详情聚合 -> libmpv 真实播片 -> 快进落盘 -> 精准续播', (
    tester,
  ) async {
    MediaKit.ensureInitialized();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;

    final tempDir = await Directory.systemTemp.createTemp('luminaplay_e2e_');
    addTearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    final db = await AppDatabase.openInMemory();
    addTearDown(db.close);

    final storage = PluginStorageService(storageDirectory: tempDir);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          pluginStorageServiceProvider.overrideWith((_) async => storage),
        ],
        child: const LuminaPlayApp(),
      ),
    );

    // 1. 等待发现页首屏渲染与内置种子规则释放完成
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 250));
      if (find.text('大雄兔 (Big Buck Bunny)').evaluate().isNotEmpty) break;
    }
    expect(find.text('大雄兔 (Big Buck Bunny)'), findsWidgets);
    expect(await storage.pluginsFile.exists(), isTrue);

    // 2. 点击《大雄兔 (Big Buck Bunny)》进入统一详情页
    await tester.tap(find.text('大雄兔 (Big Buck Bunny)').first);
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 200));
      if (find.text('HLS 自适应超清 (2)').evaluate().isNotEmpty) break;
    }
    expect(find.text('HLS 自适应超清 (2)'), findsOneWidget);
    expect(find.text('第1集 · 正片(HLS)'), findsOneWidget);

    // 3. 点击「立即播放」进入真实 media_kit (libmpv) 播放页
    await tester.tap(find.byKey(const Key('primary_resume_play_button')));

    // 4. 等待 libmpv 真正完成 HTTPS HLS 拉流、解封装、获取视频总时长并推进真实播放进度
    var realDurationSec = 0;
    var realPositionSec = 0;
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byKey(const Key('player_error_text')), findsNothing);
      final labelFinder = find.byKey(const Key('player_time_label'));
      if (labelFinder.evaluate().isEmpty) {
        // 播控条 4 秒自动隐藏后轻点画面唤醒
        await tester.tapAt(const Offset(400, 300));
        await tester.pump(const Duration(milliseconds: 250));
      }
      if (labelFinder.evaluate().isNotEmpty) {
        final text = (tester.widget<Text>(labelFinder).data ?? '').trim();
        final segs = text.split('/');
        if (segs.length == 2) {
          realPositionSec = _parseClockToSeconds(segs[0]);
          realDurationSec = _parseClockToSeconds(segs[1]);
          if (realDurationSec > 60 && realPositionSec >= 2) {
            break;
          }
        }
      }
    }

    // 强校验：libmpv 必须真实解析出《大雄兔》总时长（~596s）且真实推进了播放时间！
    expect(realDurationSec, greaterThan(300), reason: 'libmpv 应解析出真实 HLS 总时长');
    expect(realPositionSec, greaterThanOrEqualTo(2), reason: 'libmpv 应真实推进播放进度');

    // 5. 模拟桌面端右方向键快进两次（+20 秒）并验证进度跃迁
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(milliseconds: 600));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 400));
      final labelFinder = find.byKey(const Key('player_time_label'));
      if (labelFinder.evaluate().isEmpty) {
        await tester.tapAt(const Offset(400, 300));
        await tester.pump(const Duration(milliseconds: 250));
      }
      if (labelFinder.evaluate().isNotEmpty) {
        final text = (tester.widget<Text>(labelFinder).data ?? '').trim();
        final segs = text.split('/');
        if (segs.length == 2) {
          realPositionSec = _parseClockToSeconds(segs[0]);
          if (realPositionSec >= 15) break;
        }
      }
    }
    expect(realPositionSec, greaterThanOrEqualTo(15), reason: '方向键快进后真实进度应 >= 15 秒');

    // 6. 退出播放页（触发 dispose 安全落盘）并校验 SQLite 真实写入记录
    if (find.byIcon(Icons.arrow_back_rounded).evaluate().isEmpty) {
      await tester.tapAt(const Offset(400, 300));
      await tester.pump(const Duration(milliseconds: 300));
    }
    await tester.tap(find.byIcon(Icons.arrow_back_rounded));
    for (var i = 0; i < 15; i++) {
      await tester.pump(const Duration(milliseconds: 250));
      if (find.byKey(const Key('primary_resume_play_button')).evaluate().isNotEmpty) break;
    }

    final saved = await HistoryRepository(db).getByMediaUid('open:bbb');
    expect(saved, isNotNull, reason: '退出播放页后 SQLite 应已落盘观看历史');
    expect(saved!.providerId, 'open_cinema_cc');
    expect(saved.episodeIndex, 1);
    expect(saved.positionMs, greaterThanOrEqualTo(15000));
    expect(saved.durationMs, greaterThan(300000));

    // 详情页主按钮应立即显示「继续观看 · 开源影院 ...」
    expect(find.textContaining('继续观看 · 开源影院'), findsOneWidget);

    // 7. 再次点击「继续观看」，验证真正从上次保存的源、第1集与 >=15s 进度无缝续播！
    debugPrint('[E2E] Saved history before resume: provider=${saved.providerId}, ep=${saved.episodeIndex}, posMs=${saved.positionMs}, durMs=${saved.durationMs}');
    await tester.tap(find.byKey(const Key('primary_resume_play_button')));
    var resumedPositionSec = 0;
    String lastResumeLabel = '';
    String lastResumeError = '';
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 500));
      final errFinder = find.byKey(const Key('player_error_text'));
      if (errFinder.evaluate().isNotEmpty) {
        lastResumeError = tester.widget<Text>(errFinder).data ?? '';
      }
      final labelFinder = find.byKey(const Key('player_time_label'));
      if (labelFinder.evaluate().isEmpty) {
        await tester.tapAt(const Offset(400, 300));
        await tester.pump(const Duration(milliseconds: 250));
      }
      if (labelFinder.evaluate().isNotEmpty) {
        final text = (tester.widget<Text>(labelFinder).data ?? '').trim();
        lastResumeLabel = text;
        final segs = text.split('/');
        if (segs.length == 2) {
          final dur = _parseClockToSeconds(segs[1]);
          final pos = _parseClockToSeconds(segs[0]);
          if (dur > 300 && pos >= 14) {
            resumedPositionSec = pos;
            break;
          }
        }
      }
    }
    debugPrint('[E2E] Resume result: pos=$resumedPositionSec, lastLabel="$lastResumeLabel", lastError="$lastResumeError"');
    expect(
      resumedPositionSec,
      greaterThanOrEqualTo(14),
      reason: '再次打开应精准 seek 至上次保存进度续播 (lastLabel=$lastResumeLabel, lastError=$lastResumeError)',
    );

    // 8. 返回至首页发现页，验证「继续观看」横栏已同步展示《大雄兔》
    if (find.byIcon(Icons.arrow_back_rounded).evaluate().isEmpty) {
      await tester.tapAt(const Offset(400, 300));
      await tester.pump(const Duration(milliseconds: 300));
    }
    await tester.tap(find.byIcon(Icons.arrow_back_rounded));
    await tester.pump(const Duration(milliseconds: 800));
    await tester.tap(find.byTooltip('Back'));
    for (var i = 0; i < 15; i++) {
      await tester.pump(const Duration(milliseconds: 250));
      if (find.text('继续观看').evaluate().isNotEmpty) break;
    }
    expect(find.text('继续观看'), findsOneWidget);
  });
}
