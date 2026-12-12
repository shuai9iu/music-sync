import 'package:flutter/material.dart';

import '../app/app_state.dart';
import 'screens/accounts_screen.dart';
import 'screens/discover_screen.dart';
import 'screens/downloads_screen.dart';
import 'screens/settings_screen.dart';
import 'screens/sync_manager_screen.dart';

class HomeShell extends StatefulWidget {
  const HomeShell({super.key, required this.appState});

  final AppState appState;

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _index = 0;

  @override
  Widget build(BuildContext context) {
    final activeTasks =
        widget.appState.downloadManager.tasks.where((t) => t.isActive).length;
    final wide = MediaQuery.sizeOf(context).width >= 720;

    final destinations = [
      (
        icon: Icons.explore_outlined,
        selectedIcon: Icons.explore_rounded,
        label: '发现下载',
      ),
      (
        icon: Icons.downloading_outlined,
        selectedIcon: Icons.downloading_rounded,
        label: '下载队列',
      ),
      (
        icon: Icons.headphones_outlined,
        selectedIcon: Icons.headphones_rounded,
        label: '随身听同步',
      ),
      (
        icon: Icons.account_circle_outlined,
        selectedIcon: Icons.account_circle_rounded,
        label: '平台账号',
      ),
      (
        icon: Icons.settings_outlined,
        selectedIcon: Icons.settings_rounded,
        label: '设置',
      ),
    ];

    final pages = [
      DiscoverScreen(appState: widget.appState),
      DownloadsScreen(appState: widget.appState),
      SyncManagerScreen(appState: widget.appState),
      AccountsScreen(appState: widget.appState),
      SettingsScreen(appState: widget.appState),
    ];

    Widget buildIcon(IconData icon, int i) {
      if (i == 1 && activeTasks > 0) {
        return Badge.count(count: activeTasks, child: Icon(icon));
      }
      return Icon(icon);
    }

    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            Icon(
              Icons.music_note_rounded,
              color: Theme.of(context).colorScheme.primary,
            ),
            const SizedBox(width: 8),
            const Text('Music Sync'),
          ],
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: Chip(
              visualDensity: VisualDensity.compact,
              label: Text(widget.appState.settings.preferredQuality.shortLabel),
            ),
          ),
        ],
      ),
      body: Row(
        children: [
          if (wide)
            NavigationRail(
              selectedIndex: _index,
              onDestinationSelected: (v) => setState(() => _index = v),
              labelType: NavigationRailLabelType.all,
              destinations: [
                for (var i = 0; i < destinations.length; i++)
                  NavigationRailDestination(
                    icon: buildIcon(destinations[i].icon, i),
                    selectedIcon: buildIcon(destinations[i].selectedIcon, i),
                    label: Text(destinations[i].label),
                  ),
              ],
            ),
          if (wide) const VerticalDivider(width: 1),
          Expanded(child: pages[_index]),
        ],
      ),
      bottomNavigationBar: wide
          ? null
          : NavigationBar(
              selectedIndex: _index,
              onDestinationSelected: (v) => setState(() => _index = v),
              destinations: [
                for (var i = 0; i < destinations.length; i++)
                  NavigationDestination(
                    icon: buildIcon(destinations[i].icon, i),
                    selectedIcon: buildIcon(destinations[i].selectedIcon, i),
                    label: destinations[i].label,
                  ),
              ],
            ),
    );
  }
}
