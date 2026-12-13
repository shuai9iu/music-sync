import 'package:flutter/material.dart';

import '../app/app_state.dart';
import 'screens/discover_screen.dart';
import 'screens/downloads_screen.dart';
import 'screens/player_page.dart';
import 'screens/settings_screen.dart';
import 'screens/sync_manager_screen.dart';
import 'widgets/cached_cover_image.dart';

class HomeShell extends StatefulWidget {
  const HomeShell({super.key, required this.appState});

  final AppState appState;

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _index = 0;
  final GlobalKey<NavigatorState> _discoverNavKey = GlobalKey<NavigatorState>();

  void _onDestinationSelected(int next) {
    if (next == 0 && _index == 0) {
      _discoverNavKey.currentState?.popUntil((r) => r.isFirst);
      return;
    }
    setState(() => _index = next);
  }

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
        icon: Icons.settings_outlined,
        selectedIcon: Icons.settings_rounded,
        label: '设置',
      ),
    ];

    final pages = [
      HeroControllerScope.none(
        key: const ValueKey(0),
        child: Navigator(
          key: _discoverNavKey,
          onGenerateRoute: (_) => MaterialPageRoute<void>(
            builder: (_) => DiscoverScreen(appState: widget.appState),
          ),
        ),
      ),
      DownloadsScreen(key: const ValueKey(1), appState: widget.appState),
      SyncManagerScreen(key: const ValueKey(2), appState: widget.appState),
      SettingsScreen(key: const ValueKey(3), appState: widget.appState),
    ];

    Widget buildIcon(IconData icon, int i) {
      if (i == 1 && activeTasks > 0) {
        return Badge.count(count: activeTasks, child: Icon(icon));
      }
      return Icon(icon);
    }

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        if (_index == 0 && (_discoverNavKey.currentState?.canPop() ?? false)) {
          _discoverNavKey.currentState!.pop();
        } else if (_index != 0) {
          setState(() => _index = 0);
        }
      },
      child: Scaffold(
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
        ),
        body: Row(
          children: [
            if (wide)
              NavigationRail(
                selectedIndex: _index,
                onDestinationSelected: _onDestinationSelected,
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
            Expanded(
              child: Column(
                children: [
                  Expanded(
                    child: AnimatedSwitcher(
                      duration: const Duration(milliseconds: 220),
                      switchInCurve: Curves.easeOutCubic,
                      switchOutCurve: Curves.easeInCubic,
                      transitionBuilder: (child, anim) {
                        return FadeTransition(
                          opacity: anim,
                          child: SlideTransition(
                            position: Tween<Offset>(
                              begin: const Offset(0.02, 0),
                              end: Offset.zero,
                            ).animate(anim),
                            child: child,
                          ),
                        );
                      },
                      child: pages[_index],
                    ),
                  ),
                  _MiniPlayerBar(appState: widget.appState),
                ],
              ),
            ),
          ],
        ),
        bottomNavigationBar: wide
            ? null
            : NavigationBar(
                selectedIndex: _index,
                onDestinationSelected: _onDestinationSelected,
                destinations: [
                  for (var i = 0; i < destinations.length; i++)
                    NavigationDestination(
                      icon: buildIcon(destinations[i].icon, i),
                      selectedIcon: buildIcon(destinations[i].selectedIcon, i),
                      label: destinations[i].label,
                    ),
                ],
              ),
      ),
    );
  }
}

class _MiniPlayerBar extends StatelessWidget {
  const _MiniPlayerBar({required this.appState});

  final AppState appState;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: appState.playerService,
      builder: (context, _) {
        final player = appState.playerService;
        final track = player.currentTrack;
        final scheme = Theme.of(context).colorScheme;

        return Material(
          color: scheme.surfaceContainerHigh,
          child: InkWell(
            onTap: track == null
                ? null
                : () {
                    Navigator.of(context, rootNavigator: true).push(
                      MaterialPageRoute<void>(
                        builder: (_) => PlayerPage(appState: appState),
                      ),
                    );
                  },
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              child: Row(
                children: [
                  if (track != null)
                    CachedCoverImage(
                      url: track.coverUrl,
                      width: 40,
                      height: 40,
                      borderRadius: 8,
                    )
                  else
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: scheme.surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Icon(
                        Icons.music_note_rounded,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          track?.title ?? '暂无正在播放的歌曲',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        Text(
                          track == null
                              ? '点击搜索结果或歌单曲目即可试听'
                              : (player.error ?? track.artistDisplay),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: player.error != null
                                ? scheme.error
                                : scheme.onSurfaceVariant,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (player.isLoading)
                    const SizedBox(
                      width: 24,
                      height: 24,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  else ...[
                    if (player.error != null)
                      Padding(
                        padding: const EdgeInsets.only(right: 4),
                        child: Icon(Icons.error_outline_rounded, color: scheme.error),
                      ),
                    if (player.hasPrevious)
                      IconButton(
                        onPressed: player.playPrevious,
                        tooltip: '上一首',
                        icon: const Icon(Icons.skip_previous_rounded),
                      ),
                    IconButton(
                      onPressed: track == null ? null : player.togglePlayPause,
                      tooltip: player.isPlaying ? '暂停' : '播放',
                      icon: Icon(
                        player.isPlaying
                            ? Icons.pause_rounded
                            : Icons.play_arrow_rounded,
                      ),
                    ),
                    if (player.hasNext)
                      IconButton(
                        onPressed: player.playNext,
                        tooltip: '下一首',
                        icon: const Icon(Icons.skip_next_rounded),
                      ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
