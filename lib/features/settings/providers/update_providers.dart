import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/app_update_service.dart';

/// 客户端更新服务 Provider（支持测试注入）
final appUpdateServiceProvider = Provider<AppUpdateService>(
  (ref) => const AppUpdateService(),
);

/// 启动静默检测或手动检测发现的最新版本信息缓存
class AvailableAppUpdateNotifier extends Notifier<AppReleaseInfo?> {
  @override
  AppReleaseInfo? build() => null;

  void setRelease(AppReleaseInfo? info) => state = info;
}

final availableAppUpdateProvider =
    NotifierProvider<AvailableAppUpdateNotifier, AppReleaseInfo?>(
  AvailableAppUpdateNotifier.new,
);
