import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../core/constants/app_constants.dart';
import '../features/settings/providers/update_providers.dart';

/// 一级导航项定义
class _NavItem {
  const _NavItem({
    required this.label,
    required this.icon,
    required this.selectedIcon,
  });

  final String label;
  final IconData icon;
  final IconData selectedIcon;
}

const List<_NavItem> _navItems = <_NavItem>[
  _NavItem(
    label: '发现',
    icon: Icons.explore_outlined,
    selectedIcon: Icons.explore,
  ),
  _NavItem(
    label: '搜索',
    icon: Icons.search_outlined,
    selectedIcon: Icons.search,
  ),
  _NavItem(
    label: '片库',
    icon: Icons.video_library_outlined,
    selectedIcon: Icons.video_library,
  ),
  _NavItem(
    label: '插件',
    icon: Icons.extension_outlined,
    selectedIcon: Icons.extension,
  ),
  _NavItem(
    label: '设置',
    icon: Icons.settings_outlined,
    selectedIcon: Icons.settings,
  ),
];

/// Windows 宽屏（左侧 NavigationRail）与 Android 窄屏（底部 NavigationBar）自适应框架
class ResponsiveShell extends ConsumerWidget {
  const ResponsiveShell({
    super.key,
    required this.navigationShell,
  });

  final StatefulNavigationShell navigationShell;

  void _onSelectIndex(int index) {
    navigationShell.goBranch(
      index,
      initialLocation: index == navigationShell.currentIndex,
    );
  }

  Widget _wrapBadge(Widget icon, bool showBadge) {
    if (!showBadge) return icon;
    return Badge(
      smallSize: 8,
      child: icon,
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final width = MediaQuery.sizeOf(context).width;
    final isDesktop = width >= AppConstants.desktopBreakpoint;
    final isWideDesktop = width >= 1180;
    final hasAppUpdate = ref.watch(availableAppUpdateProvider)?.hasUpdate == true;

    if (isDesktop) {
      return Scaffold(
        body: Row(
          children: <Widget>[
            NavigationRail(
              key: const Key('desktop_navigation_rail'),
              extended: isWideDesktop,
              selectedIndex: navigationShell.currentIndex,
              onDestinationSelected: _onSelectIndex,
              leading: Padding(
                padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 12),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Container(
                      width: 36,
                      height: 36,
                      decoration: BoxDecoration(
                        gradient: const LinearGradient(
                          colors: <Color>[Color(0xFF3B82F6), Color(0xFF06B6D4)],
                        ),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: const Icon(Icons.play_arrow_rounded, color: Colors.white),
                    ),
                    if (isWideDesktop) ...<Widget>[
                      const SizedBox(width: 10),
                      Text(
                        AppConstants.appDisplayName,
                        style: Theme.of(context).textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                              letterSpacing: 0.4,
                            ),
                      ),
                    ],
                  ],
                ),
              ),
              destinations: List<NavigationRailDestination>.generate(_navItems.length, (i) {
                final item = _navItems[i];
                final showDot = i == _navItems.length - 1 && hasAppUpdate;
                return NavigationRailDestination(
                  icon: _wrapBadge(Icon(item.icon), showDot),
                  selectedIcon: _wrapBadge(Icon(item.selectedIcon), showDot),
                  label: Text(item.label),
                );
              }),
            ),
            const VerticalDivider(width: 1, thickness: 1),
            Expanded(child: navigationShell),
          ],
        ),
      );
    }

    return Scaffold(
      body: navigationShell,
      bottomNavigationBar: NavigationBar(
        key: const Key('mobile_navigation_bar'),
        selectedIndex: navigationShell.currentIndex,
        onDestinationSelected: _onSelectIndex,
        destinations: List<NavigationDestination>.generate(_navItems.length, (i) {
          final item = _navItems[i];
          final showDot = i == _navItems.length - 1 && hasAppUpdate;
          return NavigationDestination(
            icon: _wrapBadge(Icon(item.icon), showDot),
            selectedIcon: _wrapBadge(Icon(item.selectedIcon), showDot),
            label: item.label,
          );
        }),
      ),
    );
  }
}
