import 'package:flutter/material.dart';
import 'package:m3e_collection/m3e_collection.dart';

import '../app/app_state.dart';
import '../core/services/update_service.dart';
import 'screens/discover_screen.dart';
import 'screens/downloads_screen.dart';
import 'screens/player_page.dart';
import 'screens/settings_screen.dart';
import 'screens/sync_manager_screen.dart';
import 'widgets/cached_cover_image.dart';
import 'widgets/expressive_shapes.dart';

class HomeShell extends StatefulWidget {
  const HomeShell({super.key, required this.appState});

  final AppState appState;

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _index = 0;
  final _syncScreenKey = GlobalKey<SyncManagerScreenState>();
  final GlobalKey<NavigatorState> _discoverNavKey = GlobalKey<NavigatorState>();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      if (mounted) await _checkUpdateOnStartup();
    });
  }

  Future<void> _checkUpdateOnStartup() async {
    final release = await widget.appState.checkForUpdates();
    if (!mounted || release == null || !release.hasUpdate) return;
    await showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      barrierColor: Colors.black54,
      transitionDuration: const Duration(milliseconds: 240),
      pageBuilder: (ctx, _, __) => AlertDialog(
        title: Row(
          children: [
            Icon(
              Icons.system_update_rounded,
              color: Theme.of(ctx).colorScheme.primary,
            ),
            const SizedBox(width: 10),
            Expanded(child: Text('发现新版本 ${release.tagName}')),
          ],
        ),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460, maxHeight: 320),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '当前版本：v${UpdateService.currentVersion} → 最新版本：${release.tagName}',
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    color: Theme.of(ctx).colorScheme.primary,
                  ),
                ),
                if (release.body.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Text(
                    release.body,
                    style: const TextStyle(fontSize: 13, height: 1.45),
                  ),
                ],
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('稍后再说'),
          ),
          FilledButton.icon(
            onPressed: () async {
              Navigator.of(ctx).pop();
              await UpdateService.openExternalUrl(release.htmlUrl);
            },
            icon: const Icon(Icons.open_in_new_rounded, size: 18),
            label: const Text('前往 GitHub 下载'),
          ),
        ],
      ),
      transitionBuilder: (ctx, anim, _, child) {
        final curved = CurvedAnimation(
          parent: anim,
          curve: Curves.easeOutCubic,
          reverseCurve: Curves.easeInCubic,
        );
        return FadeTransition(
          opacity: curved,
          child: ScaleTransition(
            scale: Tween<double>(begin: 0.94, end: 1.0).animate(curved),
            child: child,
          ),
        );
      },
    );
  }

  void _onDestinationSelected(int next) {
    if (next == 0 && _index == 0) {
      _discoverNavKey.currentState?.popUntil((r) => r.isFirst);
      return;
    }
    setState(() => _index = next);
  }

  @override
  Widget build(BuildContext context) {
    final activeTasks = widget.appState.downloadManager.tasks
        .where((t) => t.isActive)
        .length;
    final wide = MediaQuery.sizeOf(context).width >= 720;

    final destinations = [
      (
        icon: Icons.explore_outlined,
        selectedIcon: Icons.explore_rounded,
        label: '发现下载',
        shortLabel: '发现',
      ),
      (
        icon: Icons.downloading_outlined,
        selectedIcon: Icons.downloading_rounded,
        label: '下载队列',
        shortLabel: '下载',
      ),
      (
        icon: Icons.headphones_outlined,
        selectedIcon: Icons.headphones_rounded,
        label: '随身听同步',
        shortLabel: '同步',
      ),
      (
        icon: Icons.settings_outlined,
        selectedIcon: Icons.settings_rounded,
        label: '设置',
        shortLabel: '设置',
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
      SyncManagerScreen(key: _syncScreenKey, appState: widget.appState),
      SettingsScreen(key: const ValueKey(3), appState: widget.appState),
    ];

    Widget buildIcon(IconData icon, int i) {
      if (i == 1 && activeTasks > 0) {
        return Badge.count(count: activeTasks, child: Icon(icon));
      }
      if (i == 2 && widget.appState.isSyncing) {
        return Badge(
          smallSize: 8,
          backgroundColor: Theme.of(context).colorScheme.primary,
          child: Icon(icon),
        );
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
                backgroundColor: Colors.transparent,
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
            Expanded(
              child: Column(
                children: [
                  Expanded(
                    child: _FadeIndexedStack(
                      index: _index,
                      axis: wide ? Axis.vertical : Axis.horizontal,
                      children: pages,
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
                      label: destinations[i].shortLabel,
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

        final totalMs = player.duration.inMilliseconds > 0
            ? player.duration.inMilliseconds
            : (track != null && track.durationMs > 0 ? track.durationMs : 1);
        final progressValue = track == null
            ? 0.0
            : (player.position.inMilliseconds / totalMs).clamp(0.0, 1.0);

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
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  height: 6,
                  child: track == null
                      ? const SizedBox.shrink()
                      : LinearProgressIndicatorM3E(
                          value: player.isLoading ? 0.0 : progressValue,
                          size: LinearProgressM3ESize.s,
                          shape: (player.isPlaying && !player.isLoading)
                              ? ProgressM3EShape.wavy
                              : ProgressM3EShape.flat,
                        ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 8,
                  ),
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
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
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
                        LoadingIndicatorM3E(
                          constraints: BoxConstraints.tight(const Size(28, 28)),
                        )
                      else ...[
                        if (player.error != null)
                          Padding(
                            padding: const EdgeInsets.only(right: 4),
                            child: Icon(
                              Icons.error_outline_rounded,
                              color: scheme.error,
                            ),
                          ),
                        if (player.hasPrevious)
                          IconButtonM3E(
                            size: IconButtonM3ESize.xs,
                            onPressed: player.playPrevious,
                            tooltip: '上一首',
                            icon: const Icon(Icons.skip_previous_rounded),
                          ),
                        ExpressivePolygonPlayButton(
                          size: 38,
                          isPlaying: player.isPlaying,
                          onPressed: track == null
                              ? null
                              : player.togglePlayPause,
                          backgroundColor: track == null
                              ? scheme.surfaceContainerHighest
                              : scheme.primaryContainer,
                          foregroundColor: track == null
                              ? scheme.onSurfaceVariant
                              : scheme.onPrimaryContainer,
                        ),
                        if (player.hasNext)
                          IconButtonM3E(
                            size: IconButtonM3ESize.xs,
                            onPressed: player.playNext,
                            tooltip: '下一首',
                            icon: const Icon(Icons.skip_next_rounded),
                          ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _FadeIndexedStack extends StatefulWidget {
  const _FadeIndexedStack({
    required this.index,
    required this.axis,
    required this.children,
  });

  final int index;
  final Axis axis;
  final List<Widget> children;

  @override
  State<_FadeIndexedStack> createState() => _FadeIndexedStackState();
}

class _FadeIndexedStackState extends State<_FadeIndexedStack>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 260),
    value: 1.0,
  );
  int _direction = 1;

  @override
  void didUpdateWidget(covariant _FadeIndexedStack oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.index != widget.index) {
      _direction = widget.index >= oldWidget.index ? 1 : -1;
      _controller.forward(from: 0.0);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final curved = CurvedAnimation(
      parent: _controller,
      curve: Curves.easeOutCubic,
    );
    return FadeTransition(
      opacity: Tween<double>(begin: 0.0, end: 1.0).animate(curved),
      child: SlideTransition(
        position: Tween<Offset>(
          begin: widget.axis == Axis.horizontal
              ? Offset(0.04 * _direction, 0)
              : Offset(0, 0.025 * _direction),
          end: Offset.zero,
        ).animate(curved),
        child: IndexedStack(index: widget.index, children: widget.children),
      ),
    );
  }
}
