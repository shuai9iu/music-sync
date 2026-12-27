import 'dart:async';
import 'dart:io';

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
import 'widgets/update_download_dialog.dart';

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
  final _discoverHeroController = HeroController(
    createRectTween: (begin, end) => MaterialRectArcTween(begin: begin, end: end),
  );
  bool _updateDialogVisible = false;
  String? _lastReadyUpdatePath;
  String? _lastUpdateError;

  @override
  void initState() {
    super.initState();
    widget.appState.addListener(_handleUpdateStateChange);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      await _checkUpdateOnStartup();
    });
  }

  @override
  void dispose() {
    widget.appState.removeListener(_handleUpdateStateChange);
    _discoverHeroController.dispose();
    super.dispose();
  }

  void _handleUpdateStateChange() {
    final state = widget.appState.updateDownload;
    if (state == null) {
      _lastReadyUpdatePath = null;
      _lastUpdateError = null;
      return;
    }
    if (state.isActive) {
      _lastReadyUpdatePath = null;
      _lastUpdateError = null;
      return;
    }
    if (_updateDialogVisible) return;
    if (state.status == UpdateDownloadStatus.ready &&
        state.filePath != null &&
        _lastReadyUpdatePath != state.filePath) {
      _lastReadyUpdatePath = state.filePath;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _showReadyUpdateSnackBar(state.release);
      });
    } else if (state.status == UpdateDownloadStatus.failed) {
      final key = '${state.release.version}:${state.errorMessage}';
      if (_lastUpdateError != key) {
        _lastUpdateError = key;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _showFailedUpdateSnackBar(state);
        });
      }
    }
  }

  Future<void> _checkUpdateOnStartup() async {
    final release = await widget.appState.checkForUpdates();
    if (!mounted || release == null || !release.hasUpdate) return;
    if (widget.appState.settings.dismissedUpdateVersion == release.version) {
      return;
    }
    final state = widget.appState.updateDownload;
    if (state?.status == UpdateDownloadStatus.ready &&
        state?.release.version == release.version) {
      _lastReadyUpdatePath = state?.filePath;
      _showReadyUpdateSnackBar(release);
      return;
    }
    // Closing or ignoring this toast only dismisses the current reminder.
    // The version stays recommended on later starts until the user explicitly
    // chooses "不再提醒此版本" in Settings or finishes the update.
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('发现新版本 ${release.tagName}'),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 8),
        showCloseIcon: true,
        action: SnackBarAction(
          label: '下载',
          onPressed: () => unawaited(_openUpdateFlow(release)),
        ),
      ),
    );
  }

  Future<void> _openUpdateFlow(ReleaseInfo release) async {
    _updateDialogVisible = true;
    try {
      await showUpdateDownloadDialog(
        context,
        appState: widget.appState,
        release: release,
      );
    } finally {
      _updateDialogVisible = false;
    }
  }

  void _showReadyUpdateSnackBar(ReleaseInfo release) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('新版本 ${release.tagName} 已下载'),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 8),
        showCloseIcon: true,
        action: SnackBarAction(
          label: Platform.isAndroid ? '安装' : '打开文件夹',
          onPressed: () => unawaited(widget.appState.openUpdatePackage()),
        ),
      ),
    );
  }

  void _showFailedUpdateSnackBar(UpdateDownloadState state) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('更新下载失败：${state.errorMessage ?? '未知错误'}'),
        behavior: SnackBarBehavior.floating,
        showCloseIcon: true,
        action: SnackBarAction(
          label: '重试',
          onPressed: () => unawaited(_openUpdateFlow(state.release)),
        ),
      ),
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
    final wide = MediaQuery.sizeOf(context).width >= 720;
    final shellRoute = ModalRoute.of(context);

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
      HeroControllerScope(
        key: const ValueKey(0),
        controller: _discoverHeroController,
        child: Navigator(
          key: _discoverNavKey,
          onGenerateRoute: (_) => MaterialPageRoute<void>(
            builder: (_) => DiscoverScreen(
              appState: widget.appState,
              canPreviewBack: () => _index == 0 && shellRoute?.isCurrent == true,
            ),
          ),
        ),
      ),
      DownloadsScreen(key: const ValueKey(1), appState: widget.appState),
      SyncManagerScreen(key: _syncScreenKey, appState: widget.appState),
      SettingsScreen(key: const ValueKey(3), appState: widget.appState),
    ];

    Widget buildIcon(IconData icon, int i) {
      if (i == 1) {
        final manager = widget.appState.downloadManager;
        return ListenableBuilder(
          listenable: manager,
          child: Icon(icon),
          builder: (_, child) {
            final count = manager.tasks.where((t) => t.isActive).length;
            return count == 0
                ? child!
                : Badge.count(count: count, child: child);
          },
        );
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
          await _discoverNavKey.currentState!.maybePop();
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
        return Material(
          color: scheme.surfaceContainerHigh,
          child: InkWell(
            onTap: track == null
                ? null
                : () {
                    final navigator = Navigator.of(
                      context,
                      rootNavigator: true,
                    );
                    if (Theme.of(context).platform == TargetPlatform.android) {
                      navigator.push(
                        MaterialPageRoute<void>(
                          builder: (_) => PlayerPage(appState: appState),
                        ),
                      );
                      return;
                    }
                    final reduceMotion = MediaQuery.disableAnimationsOf(
                      context,
                    );
                    navigator.push(
                      PageRouteBuilder<void>(
                        transitionDuration: reduceMotion
                            ? Duration.zero
                            : const Duration(milliseconds: 330),
                        reverseTransitionDuration: reduceMotion
                            ? Duration.zero
                            : const Duration(milliseconds: 240),
                        pageBuilder: (_, animation, secondary) =>
                            PlayerPage(appState: appState),
                        transitionsBuilder: (_, animation, secondary, child) {
                          final progress = animation.drive(
                            CurveTween(curve: Curves.easeOutCubic),
                          );
                          return FadeTransition(
                            opacity: progress,
                            child: SlideTransition(
                              position: Tween(
                                begin: const Offset(0, .09),
                                end: Offset.zero,
                              ).animate(progress),
                              child: child,
                            ),
                          );
                        },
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
                      : ValueListenableBuilder<Duration>(
                          valueListenable: player.clock,
                          builder: (context, position, _) =>
                              LinearProgressIndicatorM3E(
                                value: player.isLoading
                                    ? 0.0
                                    : (position.inMilliseconds / totalMs).clamp(
                                        0.0,
                                        1.0,
                                      ),
                                size: LinearProgressM3ESize.s,
                                shape: (player.isPlaying && !player.isLoading)
                                    ? ProgressM3EShape.wavy
                                    : ProgressM3EShape.flat,
                              ),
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
                        Hero(
                          tag: 'player-art-${track.uniqueKey}',
                          child: CachedCoverImage(
                            url: track.coverUrl,
                            width: 40,
                            height: 40,
                            borderRadius: 8,
                          ),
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
                                  : (player.error ??
                                        player.excerptLabel ??
                                        track.artistDisplay),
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
                        isLoading: player.isLoading,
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
