import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../core/models/media_models.dart';
import '../features/catalog/presentation/discover_page.dart';
import '../features/catalog/presentation/search_page.dart';
import '../features/detail/presentation/media_detail_page.dart';
import '../features/history/presentation/library_page.dart';
import '../features/player/domain/playback_session.dart';
import '../features/player/presentation/player_page.dart';
import '../features/plugins/presentation/plugins_page.dart';
import '../features/settings/presentation/settings_page.dart';
import 'responsive_shell.dart';

/// 全局 GoRouter 路由表（5 个一级自适应导航分支 + 详情页 + 跨端全屏播放页）
final appRouterProvider = Provider<GoRouter>((ref) {
  return GoRouter(
    initialLocation: '/discover',
    routes: <RouteBase>[
      StatefulShellRoute.indexedStack(
        builder: (context, state, navigationShell) {
          return ResponsiveShell(navigationShell: navigationShell);
        },
        branches: <StatefulShellBranch>[
          StatefulShellBranch(
            routes: <RouteBase>[
              GoRoute(
                path: '/discover',
                builder: (context, state) => const DiscoverPage(),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: <RouteBase>[
              GoRoute(
                path: '/search',
                builder: (context, state) => const SearchPage(),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: <RouteBase>[
              GoRoute(
                path: '/library',
                builder: (context, state) => const LibraryPage(),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: <RouteBase>[
              GoRoute(
                path: '/plugins',
                builder: (context, state) => const PluginsPage(),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: <RouteBase>[
              GoRoute(
                path: '/settings',
                builder: (context, state) => const SettingsPage(),
              ),
            ],
          ),
        ],
      ),
      GoRoute(
        path: '/detail',
        builder: (context, state) {
          final extra = state.extra;
          if (extra is MediaDetailRouteArgs) {
            return MediaDetailPage(
              media: extra.media,
              initialMatch: extra.initialMatch,
            );
          }
          if (extra is MediaItem) {
            return MediaDetailPage(media: extra);
          }
          return const Scaffold(body: Center(child: Text('缺少影视参数')));
        },
      ),
      GoRoute(
        path: '/player',
        builder: (context, state) {
          final args = state.extra;
          if (args is! PlayerLaunchArgs) {
            return const Scaffold(body: Center(child: Text('缺少播放会话参数')));
          }
          return PlayerPage(args: args);
        },
      ),
    ],
  );
});
