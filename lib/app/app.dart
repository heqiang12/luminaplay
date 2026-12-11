import 'dart:async';
import 'dart:ui';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/constants/app_constants.dart';
import '../core/providers/storage_providers.dart';
import '../features/catalog/providers/catalog_providers.dart';
import '../features/plugins/domain/plugin_models.dart';
import '../features/plugins/providers/plugin_providers.dart';
import '../features/settings/providers/update_providers.dart';
import 'router.dart';
import 'theme.dart';

/// 桌面与移动端统一滚动行为（修复 Windows 桌面端横向列表无法鼠标拖动滚动的痛点）
class AppScrollBehavior extends MaterialScrollBehavior {
  const AppScrollBehavior();

  @override
  Set<PointerDeviceKind> get dragDevices => const <PointerDeviceKind>{
        PointerDeviceKind.touch,
        PointerDeviceKind.mouse,
        PointerDeviceKind.trackpad,
        PointerDeviceKind.stylus,
        PointerDeviceKind.unknown,
      };
}

/// 星幕 (LuminaPlay) 应用根节点（含主题绑定、鼠标横滑支持、启动种子释放预热与静默热更新钩子）
class LuminaPlayApp extends ConsumerStatefulWidget {
  const LuminaPlayApp({super.key, this.enableStartupAutoUpdate = true});

  final bool enableStartupAutoUpdate;

  @override
  ConsumerState<LuminaPlayApp> createState() => _LuminaPlayAppState();
}

class _LuminaPlayAppState extends ConsumerState<LuminaPlayApp> {
  bool _startupTasksTriggered = false;

  @override
  void initState() {
    super.initState();
    if (widget.enableStartupAutoUpdate) {
      Future<void>.microtask(_runStartupTasks);
    }
  }

  Future<void> _runStartupTasks() async {
    if (_startupTasksTriggered) return;
    _startupTasksTriggered = true;
    try {
      // 1. 无论是否有订阅仓库，首次启动均先预热插件本地存储（自动将 assets 种子模板释放至 plugins/v2/plugins.json）
      await ref.read(installedPluginsProvider.future);

      // 2. 若开启自动热更新且已配置订阅仓库，则静默比对远程 index.json 增量更新
      final settings = await ref.read(appSettingsProvider.future);
      if (settings.autoUpdatePlugins) {
        final subs = await ref.read(subscriptionRepositoryProvider).getEnabled();
        if (subs.isNotEmpty) {
          unawaited(
            ref
                .read(installedPluginsProvider.notifier)
                .checkAndUpdateAll()
                .catchError((_) => const PluginUpdateReport()),
          );
        }
      }

      // 3. 若开启客户端版本自动检测，则静默检查 GitHub Releases 最新版本（不弹窗打扰，在设置 Tab 显示更新红点）
      if (settings.autoCheckAppUpdate) {
        try {
          final info = await ref
              .read(appUpdateServiceProvider)
              .checkForUpdate(dio: ref.read(dioProvider))
              .timeout(const Duration(seconds: 10));
          if (mounted && info.hasUpdate) {
            ref.read(availableAppUpdateProvider.notifier).setRelease(info);
          }
        } catch (_) {
          // 网络不通时静默忽略
        }
      }
    } catch (_) {
      // 启动后台静默任务绝不阻塞主界面渲染
    }
  }

  @override
  Widget build(BuildContext context) {
    final router = ref.watch(appRouterProvider);
    final settings = ref.watch(appSettingsProvider).asData?.value;
    final themeMode = (settings?.darkMode ?? true) ? ThemeMode.dark : ThemeMode.light;

    return MaterialApp.router(
      title: AppConstants.appDisplayName,
      debugShowCheckedModeBanner: false,
      scrollBehavior: const AppScrollBehavior(),
      theme: AppTheme.lightTheme,
      darkTheme: AppTheme.darkTheme,
      themeMode: themeMode,
      routerConfig: router,
    );
  }
}
