/// 全局应用常量定义
class AppConstants {
  AppConstants._();

  static const String appName = '星幕';
  static const String appEnglishName = 'LuminaPlay';
  static const String appDisplayName = '星幕 · LuminaPlay';

  /// 当前客户端版本号（CI 打包时可通过 `--dart-define=APP_VERSION=x.y.z` 自动注入）
  static const String appVersion = String.fromEnvironment(
    'APP_VERSION',
    defaultValue: '1.0.1',
  );

  /// 官方 GitHub 仓库与最新 Release 检测地址（供 App 内置自动升级使用）
  static const String githubRepoOwner = 'heqiang12';
  static const String githubRepoName = 'luminaplay';
  static const String githubReleaseApiUrl =
      'https://api.github.com/repos/$githubRepoOwner/$githubRepoName/releases/latest';
  static const String githubReleasesPageUrl =
      'https://github.com/$githubRepoOwner/$githubRepoName/releases';

  /// 当前客户端支持的最高插件引擎 API 版本
  static const int currentPluginApiLevel = 1;

  /// 默认元数据服务基础地址（支持用户在设置中替换为反代地址）
  static const String defaultTmdbApiBase = 'https://api.themoviedb.org/3';
  static const String defaultTmdbImageBase = 'https://image.tmdb.org/t/p/w500';
  static const String defaultTmdbBackdropBase = 'https://image.tmdb.org/t/p/w1280';
  static const String defaultBangumiApiBase = 'https://api.bgm.tv';

  /// 随安装包内置的默认规则种子（含 100% 合法开源测试源与规范示例模板，首次启动自动释放至本地持久化目录）
  static const List<String> builtInPluginAssets = <String>[
    'assets/plugins/open_cinema_demo.json',
    'assets/plugins/sample_cms.json',
    'assets/plugins/sample_xpath.json',
  ];

  /// 播放完播阈值（超过 95% 判定为当前集已看完）
  static const double completedThreshold = 0.95;

  /// 桌面端响应式断点（>= 840px 使用左侧导航栏）
  static const double desktopBreakpoint = 840.0;
}
