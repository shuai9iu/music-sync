import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_miuix/miuix.dart' as mx;
import 'package:m3e_collection/m3e_collection.dart';

import '../../app/app_state.dart';
import '../../app/ui_style.dart';
import '../../core/models/track.dart';
import '../../core/services/player_service.dart';
import '../../core/utils/file_utils.dart';
import '../widgets/adaptive_controls.dart';
import '../widgets/cached_cover_image.dart';
import '../widgets/download_confirm_sheet.dart';
import '../widgets/expressive_shapes.dart';
import '../widgets/md3_pill_switcher.dart';

class PlayerPage extends StatefulWidget {
  const PlayerPage({
    super.key,
    required this.appState,
    this.playlistArtworkTag,
  });

  final AppState appState;
  final Object? Function(Track track, int queueIndex)? playlistArtworkTag;

  @override
  State<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends State<PlayerPage> {
  static const Duration _compactTransitionDuration = Duration(
    milliseconds: 300,
  );
  static const Curve _compactTransitionCurve = Curves.easeOutCubic;

  late final PageController _compactPager;
  int _compactTab = 1; // 0: 播放列表, 1: 封面, 2: 歌词
  int _wideRightTab = 0; // 0: 歌词, 1: 播放列表
  int _compactPageGeneration = 0;
  bool _compactProgrammaticAnimation = false;
  ({String trackKey, String message})? _retryIssue;

  String? _playbackIssue(PlayerService player, Track track) =>
      player.error ??
      (_retryIssue?.trackKey == track.uniqueKey ? _retryIssue?.message : null);

  Future<void> _retryPlayback(
    PlayerService player,
    Track track,
    String message,
  ) async {
    if (player.isLoading || _retryIssue?.trackKey == track.uniqueKey) return;
    final issue = (trackKey: track.uniqueKey, message: message);
    setState(() => _retryIssue = issue);
    try {
      if (player.canRefreshPlaybackAccess) {
        await player.refreshPlaybackAccess(track);
      } else {
        await player.playTrack(track);
      }
    } finally {
      if (mounted && _retryIssue == issue) setState(() => _retryIssue = null);
    }
  }

  @override
  void initState() {
    super.initState();
    _compactPager = PageController(initialPage: 1);
  }

  @override
  void dispose() {
    _compactPager.dispose();
    super.dispose();
  }

  List<({int ms, String text, String? translation})> _parseTimedLyrics(
    String raw,
  ) {
    final entries = <({int ms, String text})>[];
    final reg = RegExp(r'\[(\d{2}):(\d{2})[.:](\d{2,3})\](.*)');
    for (final line in raw.split('\n')) {
      final m = reg.firstMatch(line.trim());
      if (m != null) {
        final min = int.tryParse(m.group(1)!) ?? 0;
        final sec = int.tryParse(m.group(2)!) ?? 0;
        final fracStr = m.group(3)!;
        final frac = int.tryParse(fracStr) ?? 0;
        final msFrac = fracStr.length == 2 ? frac * 10 : frac;
        final text = m.group(4)!.trim();
        if (text.isNotEmpty) {
          entries.add((ms: min * 60000 + sec * 1000 + msFrac, text: text));
        }
      }
    }
    if (entries.isEmpty) return const [];

    // Group lines sharing the exact same timestamp (original + translation).
    final grouped = <({int ms, String text, String? translation})>[];
    final indexByMs = <int, int>{};
    for (final e in entries) {
      final existingIdx = indexByMs[e.ms];
      if (existingIdx == null) {
        indexByMs[e.ms] = grouped.length;
        grouped.add((ms: e.ms, text: e.text, translation: null));
      } else {
        final prev = grouped[existingIdx];
        if (prev.text == e.text) continue;
        final nextTrans = prev.translation == null
            ? e.text
            : '${prev.translation}\n${e.text}';
        grouped[existingIdx] = (
          ms: prev.ms,
          text: prev.text,
          translation: nextTrans,
        );
      }
    }
    grouped.sort((a, b) => a.ms.compareTo(b.ms));
    return grouped;
  }

  IconData _loopIcon(PlayLoopMode mode) {
    switch (mode) {
      case PlayLoopMode.sequence:
        return Icons.repeat_rounded;
      case PlayLoopMode.single:
        return Icons.repeat_one_rounded;
      case PlayLoopMode.shuffle:
        return Icons.shuffle_rounded;
    }
  }

  void _goCompactTab(int index) {
    final target = index.clamp(0, 2);
    final currentPage = _compactPager.hasClients ? _compactPager.page : null;
    if (target == _compactTab &&
        (currentPage == null || (currentPage - target).abs() < 0.01)) {
      return;
    }

    final generation = ++_compactPageGeneration;
    setState(() => _compactTab = target);

    if (!_compactPager.hasClients) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || generation != _compactPageGeneration) return;
        _animateCompactPager(target, generation);
      });
      return;
    }
    _animateCompactPager(target, generation);
  }

  void _animateCompactPager(int target, int generation) {
    if (!_compactPager.hasClients) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      _compactProgrammaticAnimation = false;
      _compactPager.jumpToPage(target);
      return;
    }
    _compactProgrammaticAnimation = true;
    _compactPager
        .animateToPage(
          target,
          duration: _compactTransitionDuration,
          curve: _compactTransitionCurve,
        )
        .whenComplete(() {
          if (!mounted || generation != _compactPageGeneration) return;
          _compactProgrammaticAnimation = false;
          if (_compactTab != target) {
            setState(() => _compactTab = target);
          }
        });
  }

  void _onCompactPageChanged(int index) {
    // Programmatic jumps between non-adjacent pages cross the middle page.
    // Ignore those intermediate callbacks so the selected state stays on the
    // destination instead of bouncing back and forth.
    if (_compactProgrammaticAnimation) return;
    if (_compactTab != index) {
      setState(() => _compactTab = index);
    }
  }

  bool _handleCompactScroll(ScrollNotification notification) {
    if (notification.depth == 0 &&
        notification.metrics.axis == Axis.horizontal &&
        notification is ScrollStartNotification &&
        notification.dragDetails != null) {
      // A user drag interrupts a programmatic page animation. Resume live
      // selection updates from onPageChanged.
      _compactPageGeneration++;
      _compactProgrammaticAnimation = false;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.appState.playerService,
      builder: (context, _) {
        final player = widget.appState.playerService;
        final track = player.currentTrack;
        final scheme = Theme.of(context).colorScheme;

        if (track == null) {
          return Scaffold(
            appBar: AppBar(title: const Text('播放器')).forUi(context),
            body: const Center(child: Text('暂无正在播放的歌曲')),
          );
        }

        return Scaffold(
          backgroundColor: scheme.surface,
          body: DecoratedBox(
            decoration: BoxDecoration(
              gradient:
                  AppUi.isMiuix(context) ||
                      (widget.appState.settings.amoledDark &&
                          scheme.brightness == Brightness.dark)
                  ? null
                  : LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        scheme.primaryContainer.withValues(alpha: 0.22),
                        scheme.surface,
                      ],
                    ),
            ),
            child: SafeArea(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final wide = constraints.maxWidth >= 800;
                  final layout = wide
                      ? _buildExpandedLayout(player, track, scheme)
                      : _buildCompactLayout(player, track, scheme);
                  final scaled =
                      MediaQuery.textScalerOf(context).scale(16) / 16;
                  // Shrink the cover before scrolling the transport buttons
                  // off short screens. Keep space for errors and trial notices.
                  final hasIssue = _playbackIssue(player, track) != null;
                  final minimum =
                      (wide
                          ? 560.0
                          : hasIssue
                          ? 590.0
                          : 480.0) +
                      (scaled - 1).clamp(0, 3) * 230 +
                      (!hasIssue && player.excerptLabel != null ? 64 : 0);
                  if (constraints.maxHeight >= minimum) return layout;
                  return SingleChildScrollView(
                    child: SizedBox(height: minimum, child: layout),
                  );
                },
              ),
            ),
          ),
        );
      },
    );
  }

  // ── Expanded / Desktop Two-Pane Layout ────────────────────────────────────
  Widget _buildExpandedLayout(
    PlayerService player,
    Track track,
    ColorScheme scheme,
  ) {
    return Column(
      children: [
        _buildTopBar(player, track, wide: true),
        Expanded(
          child: Row(
            children: [
              // Cover, metadata and playback controls.
              Expanded(
                flex: 4,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(36, 12, 24, 28),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 380),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          const Spacer(),
                          Flexible(
                            flex: 10,
                            child: Center(
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxWidth: 380,
                                  maxHeight: 380,
                                ),
                                child: AspectRatio(
                                  aspectRatio: 1,
                                  child: _buildCoverArtwork(
                                    player,
                                    track,
                                    scheme,
                                  ),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 22),
                          _buildTitleBlock(track, scheme, centered: false),
                          const SizedBox(height: 14),
                          _buildProgressBar(player, track, scheme),
                          const SizedBox(height: 14),
                          _buildMainControls(player, scheme, isExpanded: true),
                          const Spacer(),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              // The header owns the tabs so the pane can use the full height.
              Expanded(
                flex: 5,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 12, 36, 28),
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 260),
                    reverseDuration: const Duration(milliseconds: 180),
                    switchInCurve: Curves.easeOutCubic,
                    switchOutCurve: Curves.easeInCubic,
                    layoutBuilder: (currentChild, previousChildren) {
                      return Stack(
                        fit: StackFit.expand,
                        children: [
                          ...previousChildren,
                          if (currentChild != null) currentChild,
                        ],
                      );
                    },
                    transitionBuilder: (child, animation) {
                      return FadeTransition(
                        opacity: animation,
                        child: ScaleTransition(
                          scale: Tween<double>(
                            begin: 0.985,
                            end: 1,
                          ).animate(animation),
                          child: child,
                        ),
                      );
                    },
                    child: _wideRightTab == 0
                        ? _buildLyricsView(player, scheme)
                        : _buildPlaylistView(player, scheme),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  // ── Compact / Mobile 3-Page Layout ────────────────────────────────────────
  Widget _reserveBackEdges(Widget pager) {
    final edges = MediaQuery.systemGestureInsetsOf(context);
    if (Theme.of(context).platform != TargetPlatform.android ||
        edges.horizontal == 0) {
      return pager;
    }
    // Android can deliver a few moves to PageView before it takes ownership
    // of a back swipe. Keep those moves from flinging us into another tab.
    // Translucent hit testing still lets taps and vertical scrolling through.
    Widget edge(double width, {double? left, double? right}) => Positioned(
      top: 0,
      bottom: 0,
      left: left,
      right: right,
      width: width,
      child: GestureDetector(
        excludeFromSemantics: true,
        behavior: HitTestBehavior.translucent,
        onHorizontalDragStart: (_) {},
      ),
    );
    return Stack(
      fit: StackFit.expand,
      children: [
        pager,
        if (edges.left > 0) edge(edges.left, left: 0),
        if (edges.right > 0) edge(edges.right, right: 0),
      ],
    );
  }

  Widget _buildCompactLayout(
    PlayerService player,
    Track track,
    ColorScheme scheme,
  ) {
    final width = MediaQuery.sizeOf(context).width;
    final inset = (width * .074).clamp(22.0, 42.0);
    const panelWidth = 440.0;
    return Column(
      children: [
        _buildTopBar(player, track, wide: false),
        Expanded(
          child: NotificationListener<ScrollNotification>(
            onNotification: _handleCompactScroll,
            child: _reserveBackEdges(
              PageView(
                controller: _compactPager,
                physics: const PageScrollPhysics(),
                onPageChanged: _onCompactPageChanged,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                    child: _buildPlaylistView(
                      player,
                      scheme,
                      showArtworkHero:
                          _compactTab == 0 && widget.playlistArtworkTag != null,
                    ),
                  ),
                  GestureDetector(
                    onTap: () => _goCompactTab(2),
                    onVerticalDragEnd: (details) {
                      if ((details.primaryVelocity ?? 0) > 450)
                        Navigator.maybePop(context);
                    },
                    behavior: HitTestBehavior.opaque,
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: inset,
                        vertical: 16,
                      ),
                      child: Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(
                            maxWidth: panelWidth,
                            maxHeight: panelWidth,
                          ),
                          child: AspectRatio(
                            aspectRatio: 1,
                            child: _buildCoverArtwork(
                              player,
                              track,
                              scheme,
                              showArtworkHero: _compactTab == 1,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  GestureDetector(
                    onTap: () => _goCompactTab(1),
                    behavior: HitTestBehavior.translucent,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                      child: _buildLyricsView(player, scheme),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(inset, 4, inset, width < 360 ? 16 : 30),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: panelWidth),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _buildTitleBlock(track, scheme, centered: false),
                const SizedBox(height: 10),
                _buildProgressBar(player, track, scheme),
                const SizedBox(height: 10),
                _buildMainControls(player, scheme, isExpanded: false),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildTopBar(PlayerService player, Track track, {required bool wide}) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
      child: Row(
        children: [
          IconButtonM3E(
            variant: IconButtonM3EVariant.tonal,
            size: IconButtonM3ESize.sm,
            onPressed: () => Navigator.of(context).pop(),
            tooltip: '收起播放器',
            icon: const Icon(Icons.keyboard_arrow_down_rounded),
          ).forUi(context),
          Expanded(
            child: Center(
              child: AppUi.isMiuix(context)
                  ? _buildMiuixPlayerTabs(player, wide)
                  : wide
                  ? _buildWideRightTabBar(player)
                  : _buildCompactTabStrip(),
            ),
          ),
          IconButtonM3E(
            variant: IconButtonM3EVariant.tonal,
            size: IconButtonM3ESize.sm,
            onPressed: () async {
              final result = await showDownloadConfirmSheet(
                context,
                appState: widget.appState,
                tracks: [track],
                sourcePlatformName: track.platformId == 'kuwo'
                    ? player.sourceName
                    : null,
              );
              if (result == null || !mounted) return;
              final task = widget.appState.downloadTrack(
                track,
                quality: result.quality,
                targetDirectory: result.targetDirectory,
                allowSourceFallback: result.allowSourceFallback,
              );
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                    task.allowSourceFallback != result.allowSourceFallback
                        ? '这首歌已有下载任务，正在按原任务设置处理'
                        : '已加入下载队列：${track.title}',
                  ),
                ),
              );
            },
            tooltip: '下载该歌曲',
            icon: const Icon(Icons.download_rounded),
          ).forUi(context),
        ],
      ),
    );
  }

  Widget _buildMiuixPlayerTabs(PlayerService player, bool wide) {
    final colors = mx.MiuixTheme.of(context).colors;
    final labels = wide
        ? ['歌词', '播放列表 (${player.queue.length})']
        : ['列表', '播放', '歌词'];
    final selected = wide ? _wideRightTab : _compactTab;
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < labels.length; i++)
            Semantics(
              button: true,
              selected: selected == i,
              child: mx.MiuixPressable(
                onPressed: () =>
                    wide ? setState(() => _wideRightTab = i) : _goCompactTab(i),
                child: Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: wide ? 16 : 11,
                    vertical: 10,
                  ),
                  child: AnimatedDefaultTextStyle(
                    duration: const Duration(milliseconds: 180),
                    style: Theme.of(context).textTheme.titleMedium!.copyWith(
                      fontSize: wide ? 18 : 16,
                      fontWeight: selected == i
                          ? FontWeight.w700
                          : FontWeight.w400,
                      color: selected == i
                          ? colors.onSurface
                          : colors.onSurfaceVariantSummary,
                    ),
                    child: Text(labels[i]),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildWideRightTabBar(PlayerService player) {
    return Md3PillSwitcher<int>(
      selected: _wideRightTab,
      duration: const Duration(milliseconds: 240),
      onChanged: (v) => setState(() => _wideRightTab = v),
      segments: [
        const Md3PillSegment<int>(
          value: 0,
          icon: Icons.lyrics_rounded,
          label: '歌词',
        ),
        Md3PillSegment<int>(
          value: 1,
          icon: Icons.queue_music_rounded,
          label: '播放列表 (${player.queue.length})',
        ),
      ],
    );
  }

  Widget _buildCompactTabStrip() {
    return Md3PillSwitcher<int>(
      compact: true,
      selected: _compactTab,
      duration: _compactTransitionDuration,
      curve: _compactTransitionCurve,
      onChanged: _goCompactTab,
      segments: const [
        Md3PillSegment<int>(
          value: 0,
          icon: Icons.queue_music_rounded,
          tooltip: '播放列表',
        ),
        Md3PillSegment<int>(value: 1, icon: Icons.album_rounded, tooltip: '封面'),
        Md3PillSegment<int>(
          value: 2,
          icon: Icons.lyrics_rounded,
          tooltip: '歌词',
        ),
      ],
    );
  }

  Widget _buildCoverArtwork(
    PlayerService player,
    Track track,
    ColorScheme scheme, {
    bool showArtworkHero = true,
  }) {
    return AnimatedScale(
      scale: player.isPlaying ? 1.0 : 0.98,
      duration: const Duration(milliseconds: 320),
      curve: Curves.easeOutCubic,
      child: CachedCoverImage(
        url: track.coverUrl,
        width: double.infinity,
        height: double.infinity,
        borderRadius: 24,
        fallbackIconSize: 72,
        heroTag: showArtworkHero ? _artworkTag(player, track) : null,
        shadow: BoxShadow(
          color: scheme.shadow.withValues(
            alpha: AppUi.isMiuix(context) ? .09 : .20,
          ),
          blurRadius: 28,
          offset: Offset(0, AppUi.isMiuix(context) ? 6 : 12),
        ),
      ),
    );
  }

  Object _artworkTag(PlayerService player, Track track) =>
      widget.playlistArtworkTag?.call(track, player.queueIndex) ??
      'player-art-${track.uniqueKey}';

  Widget _buildTitleBlock(
    Track track,
    ColorScheme scheme, {
    bool centered = false,
  }) {
    final align = centered
        ? CrossAxisAlignment.center
        : CrossAxisAlignment.start;
    final textAlign = centered ? TextAlign.center : TextAlign.left;
    final textTheme = Theme.of(context).textTheme;
    return SizedBox(
      width: double.infinity,
      child: Column(
        crossAxisAlignment: align,
        children: [
          Text(
            track.title,
            textAlign: textAlign,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: textTheme.headlineSmall?.copyWith(
              color: scheme.onSurface,
              fontWeight: FontWeight.bold,
              letterSpacing: -0.2,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            track.album.isNotEmpty
                ? '${track.artistDisplay} · ${track.album}'
                : track.artistDisplay,
            textAlign: textAlign,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: textTheme.bodyMedium?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }

  Widget _sourceInfo(
    PlayerService player,
    Track track,
    int totalMs,
    Widget Function(VoidCallback open) trigger,
  ) {
    Widget details(BuildContext context) {
      final error = player.error;
      return ListView(
        shrinkWrap: true,
        padding: AppUi.isMiuix(context)
            ? const EdgeInsets.symmetric(horizontal: 6, vertical: 5)
            : null,
        children: [
          ListTile(
            dense: AppUi.isMiuix(context),
            leading: const Icon(Icons.graphic_eq_rounded),
            title: Text(player.mediaLabel),
            subtitle: Text(player.queueSource ?? track.title),
          ).forUi(context),
          if (error != null)
            ListTile(
              dense: AppUi.isMiuix(context),
              leading: const Icon(Icons.info_outline_rounded),
              title: const Text('播放失败原因'),
              subtitle: SelectableText(
                error.replaceAll(RegExp(r'https?://[^\s]+'), '[链接]'),
              ),
            ).forUi(context)
          else ...[
            ListTile(
              dense: AppUi.isMiuix(context),
              leading: const Icon(Icons.timer_outlined),
              title: Text(player.excerptLabel ?? '播放时长'),
              subtitle: Text(
                '实际 ${player.diagnostics['durationMs'] == null ? '待确认' : formatDuration(totalMs)} · 曲库 ${track.durationMs > 0 ? formatDuration(track.durationMs) : '未知'}',
              ),
            ).forUi(context),
            ListTile(
              dense: AppUi.isMiuix(context),
              leading: const Icon(Icons.storage_rounded),
              title: Text(
                player.diagnostics['temporary'] == true
                    ? '本次播放临时缓存'
                    : player.diagnostics['local'] == true
                    ? '设备文件'
                    : player.diagnostics['loaded'] == true
                    ? '在线播放'
                    : '尚未加载',
              ),
            ).forUi(context),
          ],
        ],
      );
    }

    if (AppUi.isMiuix(context)) {
      return _SourceInfoAnchor(trigger: trigger, details: details);
    }
    return trigger(
      () => showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        useSafeArea: true,
        builder: (ctx) => SafeArea(child: details(ctx)),
      ),
    );
  }

  Widget _buildPlaybackIssue(
    PlayerService player,
    Track track,
    ColorScheme scheme,
    String message,
    int totalMs,
  ) {
    final retrying = _retryIssue?.trackKey == track.uniqueKey;
    final (title, hint) = switch (message) {
      _ when message.contains('VIP') && message.contains('权限') => (
        '这首歌需要会员',
        '登录有播放权限的账号后可重试',
      ),
      _ when message.contains('登录') && !message.contains('连接') => (
        '请检查登录状态',
        '重新登录后可重试',
      ),
      _ when message.contains('超时') || message.contains('网络') => (
        '连接失败',
        '检查网络或设备连接后重试',
      ),
      _ => ('暂时无法播放', '点这里查看原因'),
    };
    return Material(
      color: scheme.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(20),
      clipBehavior: Clip.antiAlias,
      child: Row(
        children: [
          Expanded(
            child: _sourceInfo(
              player,
              track,
              totalMs,
              (open) => InkWell(
                onTap: retrying ? null : open,
                child: Padding(
                  padding: const EdgeInsetsDirectional.fromSTEB(12, 9, 4, 9),
                  child: Row(
                    children: [
                      SizedBox.square(
                        dimension: 20,
                        child: retrying
                            ? MediaQuery.disableAnimationsOf(context)
                                  ? Icon(
                                      Icons.refresh_rounded,
                                      color: scheme.primary,
                                      size: 20,
                                    )
                                  : Semantics(
                                      label: '正在重试播放',
                                      child: const UiLoadingIndicator(size: 20),
                                    )
                            : Icon(
                                Icons.info_outline_rounded,
                                color: scheme.error,
                                size: 20,
                              ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Semantics(
                          liveRegion: true,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                title,
                                style: Theme.of(context).textTheme.titleSmall,
                              ),
                              Text(
                                '${player.sourceName} · $hint',
                                style: Theme.of(context).textTheme.bodySmall
                                    ?.copyWith(color: scheme.onSurfaceVariant),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsetsDirectional.only(end: 8),
            child: TextButton(
              onPressed: player.isLoading || retrying
                  ? null
                  : () => _retryPlayback(player, track, message),
              child: const Text('重试'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildProgressBar(
    PlayerService player,
    Track track,
    ColorScheme scheme,
  ) {
    final totalMs = player.duration.inMilliseconds > 0
        ? player.duration.inMilliseconds
        : (track.durationMs > 0 ? track.durationMs : 1);

    final message = _playbackIssue(player, track);
    return AnimatedSize(
      alignment: Alignment.topCenter,
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 240),
      curve: Curves.easeOutCubic,
      child: message != null
          ? _buildPlaybackIssue(player, track, scheme, message, totalMs)
          : _buildPlaybackProgress(player, track, scheme, totalMs),
    );
  }

  Widget _buildPlaybackProgress(
    PlayerService player,
    Track track,
    ColorScheme scheme,
    int totalMs,
  ) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: _sourceInfo(player, track, totalMs, (open) {
            final device = track.platformId == 'device';
            final label = Text(
              player.mediaLabel,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            );
            if (!AppUi.isMiuix(context)) {
              return TextButton.icon(
                onPressed: open,
                icon: Icon(
                  device ? Icons.sd_storage_rounded : Icons.graphic_eq_rounded,
                  size: 16,
                ),
                label: label,
              );
            }
            return mx.MiuixPressable(
              onPressed: open,
              semanticLabel: '播放信息',
              shape: const mx.MiuixSquircleBorder(cornerRadius: 10),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 44),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    mx.MiuixIcon(
                      vector: device
                          ? mx.MiuixIcons.os4.recordingTape
                          : mx.MiuixIcons.os4.music,
                      size: 17,
                      tint: scheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 7),
                    Flexible(
                      child: DefaultTextStyle.merge(
                        style: TextStyle(
                          color: scheme.onSurfaceVariant,
                          fontSize: 14,
                        ),
                        child: label,
                      ),
                    ),
                    const SizedBox(width: 6),
                    mx.MiuixIcon(
                      vector: mx.MiuixIcons.basic.arrowUpDown,
                      size: 13,
                      tint: scheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 4),
                  ],
                ),
              ),
            );
          }),
        ),
        if (player.excerptLabel != null)
          Padding(
            padding: const EdgeInsetsDirectional.only(start: 12, bottom: 6),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                children: [
                  if (player.excerptLabel case final label?)
                    DecoratedBox(
                      decoration: BoxDecoration(
                        color: scheme.secondaryContainer,
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 5,
                        ),
                        child: Text(
                          label,
                          style: TextStyle(color: scheme.onSecondaryContainer),
                        ),
                      ),
                    ),
                  if (player.canRefreshPlaybackAccess)
                    TextButton.icon(
                      icon: const Icon(Icons.refresh_rounded, size: 16),
                      label: const Text('重新获取音源'),
                      onPressed: player.isLoading
                          ? null
                          : () => player.refreshPlaybackAccess(track),
                    ),
                ],
              ),
            ),
          ),
        ValueListenableBuilder<Duration>(
          valueListenable: player.clock,
          builder: (context, position, _) {
            final posMs = position.inMilliseconds.clamp(0, totalMs);
            final next = (posMs + 5000).clamp(0, totalMs);
            final previous = (posMs - 5000).clamp(0, totalMs);
            String label(int ms) =>
                "${ms == 0 ? '00:00' : formatDuration(ms)} / ${formatDuration(totalMs)}";
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (AppUi.isMiuix(context))
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Semantics(
                      label: '播放进度',
                      value: label(posMs),
                      increasedValue: label(next),
                      decreasedValue: label(previous),
                      onIncrease: () =>
                          player.seek(Duration(milliseconds: next)),
                      onDecrease: () =>
                          player.seek(Duration(milliseconds: previous)),
                      child: SizedBox(
                        // MiuixSlider paints into its constraints and otherwise
                        // collapses to zero width inside a Column or Center.
                        width: double.infinity,
                        child: mx.MiuixSlider(
                          height: 22,
                          value: posMs.toDouble(),
                          max: totalMs.toDouble(),
                          onValueChanged: (v) =>
                              player.seek(Duration(milliseconds: v.round())),
                        ),
                      ),
                    ),
                  )
                else
                  WavySeekSlider(
                    value: posMs.toDouble(),
                    max: totalMs.toDouble(),
                    isPlaying: player.isPlaying && !player.isLoading,
                    onChanged: (v) =>
                        player.seek(Duration(milliseconds: v.round())),
                  ),
                Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: AppUi.isMiuix(context) ? 0 : 12,
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        posMs == 0 ? '00:00' : formatDuration(posMs),
                        style: TextStyle(
                          color: scheme.onSurfaceVariant,
                          fontSize: 12,
                        ),
                      ),
                      Text(
                        formatDuration(totalMs),
                        style: TextStyle(
                          color: scheme.onSurfaceVariant,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ],
    );
  }

  Widget _buildMainControls(
    PlayerService player,
    ColorScheme scheme, {
    required bool isExpanded,
  }) {
    final playSize = isExpanded ? 66.0 : 72.0;
    final spacing = AppUi.isMiuix(context)
        ? (MediaQuery.sizeOf(context).width < 360 ? 12.0 : 22.0)
        : isExpanded
        ? 10.0
        : 12.0;
    final transportSize = isExpanded
        ? IconButtonM3ESize.md
        : IconButtonM3ESize.sm;

    return Row(
      children: [
        Expanded(
          child: Align(
            alignment: Alignment.centerLeft,
            child: IconButtonM3E(
              size: IconButtonM3ESize.sm,
              isSelected: player.loopMode != PlayLoopMode.sequence,
              onPressed: player.cycleLoopMode,
              tooltip: player.loopMode.label,
              icon: Icon(_loopIcon(player.loopMode)),
            ).forUi(context),
          ),
        ),
        // Transport controls
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButtonM3E(
              variant: IconButtonM3EVariant.tonal,
              size: transportSize,
              onPressed: player.hasPrevious ? player.playPrevious : null,
              tooltip: '上一首',
              icon: const Icon(Icons.skip_previous_rounded),
            ).forUi(context),
            SizedBox(width: spacing),
            ExpressivePolygonPlayButton(
              size: playSize,
              backgroundColor: AppUi.isMiuix(context) ? scheme.onSurface : null,
              foregroundColor: AppUi.isMiuix(context) ? scheme.surface : null,
              isLoading: player.isLoading,
              isPlaying: player.isPlaying,
              onPressed: () {
                if (player.currentTrack case final track?) {
                  if (player.error case final message?) {
                    _retryPlayback(player, track, message);
                    return;
                  }
                }
                player.togglePlayPause();
              },
            ),
            SizedBox(width: spacing),
            IconButtonM3E(
              variant: IconButtonM3EVariant.tonal,
              size: transportSize,
              onPressed: player.hasNext ? player.playNext : null,
              tooltip: '下一首',
              icon: const Icon(Icons.skip_next_rounded),
            ).forUi(context),
          ],
        ),
        Expanded(
          child: Align(
            alignment: Alignment.centerRight,
            child: IconButtonM3E(
              size: IconButtonM3ESize.sm,
              isSelected: isExpanded ? _wideRightTab == 1 : _compactTab == 0,
              onPressed: () {
                if (isExpanded) {
                  setState(() => _wideRightTab = _wideRightTab == 1 ? 0 : 1);
                } else {
                  _goCompactTab(_compactTab == 0 ? 1 : 0);
                }
              },
              tooltip: '播放列表',
              icon: const Icon(Icons.queue_music_rounded),
            ).forUi(context),
          ),
        ),
      ],
    );
  }

  String? _lastLyrics;
  List<({int ms, String text, String? translation})> _parsedLyrics = [];

  Widget _buildLyricsView(PlayerService player, ColorScheme scheme) {
    final raw = player.lyrics;
    if (raw == null || raw.trim().isEmpty) {
      return Card.filled(
        key: const ValueKey('lyrics_empty'),
        color: AppUi.isMiuix(context)
            ? Colors.transparent
            : scheme.surfaceContainerHigh,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        child: Center(
          child: Text(
            '暂无歌词',
            style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 15),
          ),
        ),
      ).forUi(context);
    }

    if (_lastLyrics != raw) {
      _lastLyrics = raw;
      _parsedLyrics = _parseTimedLyrics(raw);
    }
    final timedLyrics = _parsedLyrics;
    if (timedLyrics.isEmpty) {
      return Card.filled(
        key: const ValueKey('lyrics_plain'),
        color: AppUi.isMiuix(context)
            ? Colors.transparent
            : scheme.surfaceContainerHigh,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        child: Padding(
          padding: const EdgeInsets.all(22),
          child: SingleChildScrollView(
            child: Text(
              raw.trim(),
              textAlign: TextAlign.center,
              style: TextStyle(
                color: scheme.onSurface,
                fontSize: 15,
                height: 1.8,
              ),
            ),
          ),
        ),
      ).forUi(context);
    }

    return Card.filled(
      key: const ValueKey('lyrics_timed'),
      color: AppUi.isMiuix(context)
          ? Colors.transparent
          : scheme.surfaceContainerHigh,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      clipBehavior: Clip.antiAlias,
      child: _TimedLyricsList(
        lines: timedLyrics,
        clock: player.clock,
        scheme: scheme,
        onSeek: (ms) => player.seek(Duration(milliseconds: ms)),
      ),
    ).forUi(context);
  }

  Widget _buildPlaylistView(
    PlayerService player,
    ColorScheme scheme, {
    bool showArtworkHero = false,
  }) {
    final queue = player.queue;
    return Card.filled(
      key: const ValueKey('playlist_view'),
      color: AppUi.isMiuix(context)
          ? Colors.transparent
          : scheme.surfaceContainerHigh,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      clipBehavior: Clip.antiAlias,
      child: ListView.builder(
        padding: const EdgeInsets.symmetric(vertical: 8),
        itemCount: queue.length + 1,
        itemBuilder: (context, index) {
          if (index == 0) {
            if (AppUi.isMiuix(context)) {
              return mx.MiuixBasicComponent(
                title: '播放来源',
                summary: player.queueSource ?? '当前播放',
                startAction: mx.MiuixIcon(vector: mx.MiuixIcons.os4.playlist),
              );
            }
            return ListTile(
              leading: Icon(Icons.queue_music_rounded, color: scheme.primary),
              title: const Text('播放来源'),
              subtitle: Text(
                player.queueSource ?? '当前播放',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            );
          }
          final i = index - 1;
          final item = queue[i];
          final active = i == player.queueIndex;
          final cover = CachedCoverImage(
            url: item.coverUrl,
            width: 42,
            height: 42,
            borderRadius: 10,
            heroTag: active && showArtworkHero
                ? _artworkTag(player, item)
                : null,
          );
          if (AppUi.isMiuix(context)) {
            return mx.MiuixBasicComponent(
              insideMargin: const EdgeInsets.symmetric(
                horizontal: 16,
                vertical: 10,
              ),
              onClick: () => player.playAt(i),
              startAction: cover,
              content: [
                mx.MiuixText(
                  item.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  fontSize: 16,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                  color: active ? scheme.onPrimaryContainer : scheme.onSurface,
                ),
                mx.MiuixText(
                  item.artistDisplay,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  fontSize: 13,
                  color: scheme.onSurfaceVariant,
                ),
              ],
              endActions: [
                if (active)
                  mx.MiuixIcon(
                    vector: mx.MiuixIcons.os4.music,
                    tint: scheme.primary,
                  )
                else
                  mx.MiuixText(
                    formatDuration(item.durationMs),
                    fontSize: 13,
                    color: scheme.onSurfaceVariant,
                  ),
              ],
            );
          }
          return ListTile(
            selected: active,
            selectedTileColor: scheme.secondaryContainer.withValues(
              alpha: 0.65,
            ),
            onTap: () => player.playAt(i),
            leading: cover,
            title: Text(
              item.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: active ? scheme.onSecondaryContainer : scheme.onSurface,
                fontWeight: active ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
            subtitle: Text(
              item.artistDisplay,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: active
                    ? scheme.onSecondaryContainer.withValues(alpha: 0.8)
                    : scheme.onSurfaceVariant,
                fontSize: 12,
              ),
            ),
            trailing: active
                ? Icon(Icons.equalizer_rounded, color: scheme.primary)
                : null,
          );
        },
      ),
    ).forUi(context);
  }
}

class _TimedLyricsList extends StatefulWidget {
  const _TimedLyricsList({
    required this.lines,
    required this.clock,
    required this.scheme,
    required this.onSeek,
  });

  final List<({int ms, String text, String? translation})> lines;
  final ValueListenable<Duration> clock;
  final ColorScheme scheme;
  final ValueChanged<int> onSeek;

  @override
  State<_TimedLyricsList> createState() => _TimedLyricsListState();
}

class _TimedLyricsListState extends State<_TimedLyricsList> {
  final ScrollController _scrollCtrl = ScrollController();
  late List<GlobalKey> _keys;
  DateTime? _pauseUntil;

  int _activeIdx = 0;

  int _lineAtPosition() {
    final ms = widget.clock.value.inMilliseconds;
    var low = 0;
    var high = widget.lines.length;
    while (low < high) {
      final mid = (low + high) ~/ 2;
      if (widget.lines[mid].ms <= ms) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return low == 0 ? 0 : low - 1;
  }

  void _tick() {
    final index = _lineAtPosition();
    if (index == _activeIdx) return;
    setState(() => _activeIdx = index);
    if (_pauseUntil?.isAfter(DateTime.now()) == true) return;
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _scrollToActive(animated: true),
    );
  }

  void _resetLines() {
    _activeIdx = _lineAtPosition();
    _keys = List.generate(widget.lines.length, (_) => GlobalKey());
    _pauseUntil = null;
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _scrollToActive(animated: false),
    );
  }

  @override
  void initState() {
    super.initState();
    _resetLines();
    widget.clock.addListener(_tick);
  }

  @override
  void didUpdateWidget(covariant _TimedLyricsList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.clock != widget.clock) {
      oldWidget.clock.removeListener(_tick);
      widget.clock.addListener(_tick);
    }
    if (oldWidget.lines != widget.lines) _resetLines();
  }

  @override
  void dispose() {
    widget.clock.removeListener(_tick);
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _scrollToActive({required bool animated}) {
    if (!mounted || !_scrollCtrl.hasClients) return;
    if (_activeIdx < 0 || _activeIdx >= _keys.length) return;
    final line = _keys[_activeIdx].currentContext?.findRenderObject();
    if (line == null || !line.attached) return;
    // Only scroll the lyrics. An ancestor may be the player's horizontal pager.
    _scrollCtrl.position.ensureVisible(
      line,
      alignment: 0.38,
      duration: animated && !MediaQuery.disableAnimationsOf(context)
          ? const Duration(milliseconds: 360)
          : Duration.zero,
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    return NotificationListener<UserScrollNotification>(
      onNotification: (n) {
        if (n.direction != ScrollDirection.idle) {
          _pauseUntil = DateTime.now().add(const Duration(seconds: 3));
        }
        return false;
      },
      child: SingleChildScrollView(
        controller: _scrollCtrl,
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < widget.lines.length; i++)
              InkWell(
                key: _keys[i],
                borderRadius: BorderRadius.circular(12),
                onTap: () {
                  _pauseUntil = null;
                  widget.onSeek(widget.lines[i].ms);
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 9,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      AnimatedDefaultTextStyle(
                        duration: const Duration(milliseconds: 220),
                        style: TextStyle(
                          color: i == _activeIdx
                              ? widget.scheme.primary
                              : widget.scheme.onSurfaceVariant.withValues(
                                  alpha: 0.78,
                                ),
                          fontSize: i == _activeIdx ? 18 : 15,
                          fontWeight: i == _activeIdx
                              ? FontWeight.w700
                              : FontWeight.w400,
                          height: 1.4,
                        ),
                        child: Text(
                          widget.lines[i].text,
                          textAlign: TextAlign.left,
                        ),
                      ),
                      if (widget.lines[i].translation != null) ...[
                        const SizedBox(height: 3),
                        AnimatedDefaultTextStyle(
                          duration: const Duration(milliseconds: 220),
                          style: TextStyle(
                            color: i == _activeIdx
                                ? widget.scheme.primary.withValues(alpha: 0.84)
                                : widget.scheme.onSurfaceVariant.withValues(
                                    alpha: 0.56,
                                  ),
                            fontSize: i == _activeIdx ? 14 : 12.5,
                            fontWeight: i == _activeIdx
                                ? FontWeight.w500
                                : FontWeight.w400,
                            height: 1.35,
                          ),
                          child: Text(
                            widget.lines[i].translation!,
                            textAlign: TextAlign.left,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// The window popup sits above the Navigator. Handle Back on its owning page
/// so it dismisses only this popup.
class _SourceInfoAnchor extends StatefulWidget {
  const _SourceInfoAnchor({required this.trigger, required this.details});

  final Widget Function(VoidCallback open) trigger;
  final WidgetBuilder details;

  @override
  State<_SourceInfoAnchor> createState() => _SourceInfoAnchorState();
}

class _SourceInfoAnchorState extends State<_SourceInfoAnchor> {
  Rect _anchor = Rect.zero;
  bool _show = false;
  final _focus = FocusNode(debugLabel: 'Playback information');

  Rect _bounds() {
    final box = context.findRenderObject()! as RenderBox;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  void _open() {
    if (_show) return;
    setState(() {
      _anchor = _bounds();
      _show = true;
    });
    _focus.requestFocus();
  }

  void _close() {
    if (_show) setState(() => _show = false);
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    if (_show) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_show) return;
        final bounds = _bounds();
        if (bounds != _anchor) setState(() => _anchor = bounds);
      });
    }
    return PopScope(
      canPop: !_show,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _close();
      },
      child: Stack(
        children: [
          widget.trigger(_open),
          Positioned.fill(
            child: mx.MiuixWindowListPopup(
              show: _show,
              anchorBounds: _anchor,
              onDismissRequest: _close,
              maxHeight: media.size.height * .6,
              content: Focus(
                focusNode: _focus,
                onKeyEvent: (_, event) {
                  if (event is KeyDownEvent &&
                      event.logicalKey == LogicalKeyboardKey.escape) {
                    _close();
                    return KeyEventResult.handled;
                  }
                  return KeyEventResult.ignored;
                },
                child: Semantics(
                  label: '播放信息',
                  container: true,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth:
                          (media.size.width - media.padding.horizontal - 32)
                              .clamp(0.0, 304.0),
                    ),
                    child: Builder(builder: widget.details),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
