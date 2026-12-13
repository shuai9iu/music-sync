import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../../app/app_state.dart';
import '../../core/models/track.dart';
import '../../core/services/player_service.dart';
import '../../core/utils/file_utils.dart';
import '../widgets/cached_cover_image.dart';

class PlayerPage extends StatefulWidget {
  const PlayerPage({super.key, required this.appState});

  final AppState appState;

  @override
  State<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends State<PlayerPage>
    with SingleTickerProviderStateMixin {
  static ui.FragmentProgram? _flowingProgram;
  static bool _shaderLoadTried = false;

  late final AnimationController _flowCtrl;
  late final PageController _compactPager;
  int _compactTab = 1; // 0: 播放列表, 1: 封面, 2: 歌词
  int _wideRightTab = 0; // 0: 歌词, 1: 播放列表

  @override
  void initState() {
    super.initState();
    _compactPager = PageController(initialPage: 1);
    _flowCtrl = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 42),
    )..repeat();
    _ensureFlowingShader();
  }

  Future<void> _ensureFlowingShader() async {
    if (_flowingProgram != null || _shaderLoadTried) return;
    _shaderLoadTried = true;
    try {
      final prog = await ui.FragmentProgram.fromAsset(
        'shaders/flowing_background.frag',
      );
      _flowingProgram = prog;
      if (mounted) setState(() {});
    } catch (_) {
      // Headless test fallback.
    }
  }

  @override
  void dispose() {
    _compactPager.dispose();
    _flowCtrl.dispose();
    super.dispose();
  }

  prism.LiquidGlassStyle _glassPillStyle({
    bool active = false,
    Color? tint,
  }) {
    return prism.LiquidGlassStyle(
      tint: tint ??
          (active ? Colors.white : Colors.black)
              .withValues(alpha: active ? 0.24 : 0.28),
      contrast: -0.25,
      blur: 1.0,
      haze: 0.58,
      hazeBlur: 12.0,
      refraction: 52,
      bevel: 18,
      saturation: 2.0,
      brightness: 1.08,
      rim: 0.45,
      rimWidth: 1.3,
      rimTail: 0.2,
      rimFocus: 0.95,
      rimAdded: 0.4,
      dispersion: 5.0,
      hairline: 0.22,
      hairlineSide: 0.75,
    );
  }

  prism.LiquidGlassStyle _glassPanelStyle() {
    return prism.LiquidGlassStyle(
      tint: Colors.black.withValues(alpha: 0.30),
      contrast: -0.30,
      blur: 1.5,
      haze: 0.68,
      hazeBlur: 16.0,
      refraction: 56,
      bevel: 22,
      saturation: 2.0,
      brightness: 1.06,
      rim: 0.38,
      rimWidth: 1.25,
      rimTail: 0.2,
      rimFocus: 0.9,
      rimAdded: 0.34,
      dispersion: 4.0,
      hairline: 0.2,
      hairlineSide: 0.75,
    );
  }

  List<({int ms, String text})> _parseTimedLyrics(String raw) {
    final lines = <({int ms, String text})>[];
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
          lines.add((ms: min * 60000 + sec * 1000 + msFrac, text: text));
        }
      }
    }
    return lines;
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
    setState(() => _compactTab = index);
    if (_compactPager.hasClients) {
      _compactPager.animateToPage(
        index,
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOutCubic,
      );
    }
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
            appBar: AppBar(title: const Text('播放器')),
            body: const Center(child: Text('暂无正在播放的歌曲')),
          );
        }

        return Scaffold(
          backgroundColor: const Color(0xFF0B0F17),
          body: prism.LiquidGlassScope(
            enabled: true,
            quality: prism.LiquidGlassQuality.ultra,
            child: prism.LiquidGlassHost(
              enabled: true,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  // md3Music flowing_background.frag GPU shader
                  AnimatedBuilder(
                    animation: _flowCtrl,
                    builder: (context, _) {
                      return CustomPaint(
                        painter: _FlowingShaderPainter(
                          program: _flowingProgram,
                          phase: _flowCtrl.value,
                          primary: scheme.primary,
                          secondary: scheme.secondary,
                          tertiary: scheme.tertiary,
                        ),
                      );
                    },
                  ),
                  if (track.coverUrl != null && track.coverUrl!.isNotEmpty)
                    Opacity(
                      opacity: 0.26,
                      child: ImageFiltered(
                        imageFilter: ui.ImageFilter.blur(sigmaX: 48, sigmaY: 48),
                        child: CachedCoverImage(
                          url: track.coverUrl,
                          width: double.infinity,
                          height: double.infinity,
                          borderRadius: 0,
                        ),
                      ),
                    ),
                  IgnorePointer(
                    child: Container(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            Colors.black.withValues(alpha: 0.20),
                            Colors.black.withValues(alpha: 0.44),
                          ],
                        ),
                      ),
                    ),
                  ),
                  SafeArea(
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        if (constraints.maxWidth >= 720) {
                          return _buildExpandedLayout(player, track, scheme);
                        }
                        return _buildCompactLayout(player, track, scheme);
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  // ── md3Music Expanded / Desktop Two-Pane Layout ─────────────────────────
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
              // Left Pane (flex 4): Cover + Title + SeekBar + MD3E Transport
              Expanded(
                flex: 4,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(36, 12, 24, 28),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Spacer(),
                      Flexible(
                        flex: 5,
                        child: Center(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(
                              maxWidth: 320,
                              maxHeight: 320,
                            ),
                            child: AspectRatio(
                              aspectRatio: 1,
                              child: _buildCoverArtwork(player, track),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 22),
                      _buildTitleBlock(player, track, centered: false),
                      if (player.error != null) ...[
                        const SizedBox(height: 10),
                        _buildErrorPill(player.error!),
                      ],
                      const SizedBox(height: 14),
                      _buildProgressBar(player, track),
                      const SizedBox(height: 14),
                      _buildMainControls(
                        player,
                        track,
                        isExpanded: true,
                      ),
                      const Spacer(),
                    ],
                  ),
                ),
              ),
              // Right Pane (flex 5): Glass Segmented Switcher + Lyrics / Playlist
              Expanded(
                flex: 5,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 12, 36, 28),
                  child: Column(
                    children: [
                      _buildWideRightTabBar(),
                      const SizedBox(height: 14),
                      Expanded(
                        child: AnimatedSwitcher(
                          duration: const Duration(milliseconds: 240),
                          child: _wideRightTab == 0
                              ? _buildLyricsView(player)
                              : _buildPlaylistView(player),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  // ── md3Music Compact / Mobile 3-Page Layout ─────────────────────────────
  Widget _buildCompactLayout(
    PlayerService player,
    Track track,
    ColorScheme scheme,
  ) {
    return Column(
      children: [
        _buildTopBar(player, track, wide: false),
        Expanded(
          child: PageView(
            controller: _compactPager,
            onPageChanged: (i) => setState(() => _compactTab = i),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                child: _buildPlaylistView(player),
              ),
              GestureDetector(
                onTap: () => _goCompactTab(2),
                behavior: HitTestBehavior.opaque,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 16),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        maxWidth: 300,
                        maxHeight: 300,
                      ),
                      child: AspectRatio(
                        aspectRatio: 1,
                        child: _buildCoverArtwork(player, track),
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
                  child: _buildLyricsView(player),
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 6, 24, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _buildTitleBlock(player, track, centered: false),
              if (player.error != null) ...[
                const SizedBox(height: 8),
                _buildErrorPill(player.error!),
              ],
              const SizedBox(height: 10),
              _buildProgressBar(player, track),
              const SizedBox(height: 10),
              _buildMainControls(player, track, isExpanded: false),
              const SizedBox(height: 14),
              _buildCompactTabStrip(),
            ],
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
          _PrismGlassIconButton(
            style: _glassPillStyle(),
            icon: Icons.keyboard_arrow_down_rounded,
            tooltip: '收起播放器',
            onPressed: () => Navigator.of(context).pop(),
          ),
          const Spacer(),
          if (!wide)
            Row(
              mainAxisSize: MainAxisSize.min,
              children: List.generate(3, (i) {
                final active = _compactTab == i;
                return AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  margin: const EdgeInsets.symmetric(horizontal: 3),
                  width: active ? 18 : 6,
                  height: 6,
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: active ? 0.92 : 0.35),
                    borderRadius: BorderRadius.circular(3),
                  ),
                );
              }),
            ),
          const Spacer(),
          _PrismGlassIconButton(
            style: _glassPillStyle(),
            icon: Icons.download_rounded,
            tooltip: '下载该歌曲',
            onPressed: () {
              widget.appState.downloadTrack(track);
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text('已加入下载队列：${track.title}')),
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildWideRightTabBar() {
    return prism.LiquidGlass(
      style: _glassPillStyle(),
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _SegmentTabButton(
              label: '歌词',
              selected: _wideRightTab == 0,
              onTap: () => setState(() => _wideRightTab = 0),
            ),
            _SegmentTabButton(
              label: '播放列表 (${widget.appState.playerService.queue.length})',
              selected: _wideRightTab == 1,
              onTap: () => setState(() => _wideRightTab = 1),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCompactTabStrip() {
    const labels = ['列表', '封面', '歌词'];
    return prism.LiquidGlass(
      style: _glassPillStyle(),
      child: Padding(
        padding: const EdgeInsets.all(3),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: List.generate(3, (i) {
            return _SegmentTabButton(
              label: labels[i],
              selected: _compactTab == i,
              compact: true,
              onTap: () => _goCompactTab(i),
            );
          }),
        ),
      ),
    );
  }

  Widget _buildCoverArtwork(PlayerService player, Track track) {
    return AnimatedScale(
      scale: player.isPlaying ? 1.0 : 0.93,
      duration: const Duration(milliseconds: 320),
      curve: Curves.easeOutCubic,
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(24),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.45),
              blurRadius: 34,
              offset: const Offset(0, 16),
            ),
          ],
        ),
        child: CachedCoverImage(
          url: track.coverUrl,
          width: double.infinity,
          height: double.infinity,
          borderRadius: 24,
          fallbackIconSize: 72,
        ),
      ),
    );
  }

  Widget _buildTitleBlock(
    PlayerService player,
    Track track, {
    bool centered = false,
  }) {
    final align = centered ? CrossAxisAlignment.center : CrossAxisAlignment.start;
    final textAlign = centered ? TextAlign.center : TextAlign.left;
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
            style: const TextStyle(
              color: Colors.white,
              fontSize: 21,
              fontWeight: FontWeight.bold,
              letterSpacing: -0.2,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            track.album.isNotEmpty
                ? '${track.artistDisplay} · ${track.album}'
                : track.artistDisplay,
            textAlign: textAlign,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: Colors.white.withValues(alpha: 0.72),
              fontSize: 13.5,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildErrorPill(String message) {
    return prism.LiquidGlass(
      style: _glassPillStyle(tint: const Color(0x66FF5252)),
      borderRadius: BorderRadius.circular(14),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
        child: Text(
          message,
          textAlign: TextAlign.center,
          style: const TextStyle(color: Colors.white, fontSize: 12.5),
        ),
      ),
    );
  }

  Widget _buildProgressBar(PlayerService player, Track track) {
    final totalMs = player.duration.inMilliseconds > 0
        ? player.duration.inMilliseconds
        : (track.durationMs > 0 ? track.durationMs : 1);
    final posMs = player.position.inMilliseconds.clamp(0, totalMs);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SliderTheme(
          data: SliderTheme.of(context).copyWith(
            trackHeight: 4,
            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
            activeTrackColor: Colors.white,
            inactiveTrackColor: Colors.white.withValues(alpha: 0.24),
            thumbColor: Colors.white,
            overlayColor: Colors.white.withValues(alpha: 0.16),
          ),
          child: Slider(
            value: posMs.toDouble(),
            max: totalMs.toDouble(),
            onChanged: (v) => player.seek(Duration(milliseconds: v.round())),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                formatDuration(posMs),
                style: TextStyle(
                  color: Colors.white.withValues(alpha: 0.72),
                  fontSize: 11.5,
                ),
              ),
              Text(
                formatDuration(totalMs),
                style: TextStyle(
                  color: Colors.white.withValues(alpha: 0.72),
                  fontSize: 11.5,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  // md3Music-style Transport Row: LoopMode + [Prev | Play/Pause | Next] + Queue/Download
  Widget _buildMainControls(
    PlayerService player,
    Track track, {
    required bool isExpanded,
  }) {
    final sideSize = isExpanded ? 44.0 : 52.0;
    final playSize = isExpanded ? 60.0 : 70.0;
    final spacing = isExpanded ? 8.0 : 12.0;

    return Row(
      children: [
        Expanded(
          child: Align(
            alignment: Alignment.centerLeft,
            child: IconButton(
              onPressed: player.cycleLoopMode,
              tooltip: player.loopMode.label,
              icon: Icon(
                _loopIcon(player.loopMode),
                color: Colors.white.withValues(alpha: 0.85),
                size: 22,
              ),
            ),
          ),
        ),
        // MD3E 3-button rounded-rect transport cluster
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _TransportGlassButton(
              style: _glassPillStyle(),
              size: sideSize,
              radius: 16,
              icon: Icons.skip_previous_rounded,
              iconSize: isExpanded ? 24 : 28,
              tooltip: '上一首',
              onPressed: player.hasPrevious ? player.playPrevious : null,
            ),
            SizedBox(width: spacing),
            _TransportPlayButton(
              size: playSize,
              isLoading: player.isLoading,
              isPlaying: player.isPlaying,
              onPressed: player.togglePlayPause,
            ),
            SizedBox(width: spacing),
            _TransportGlassButton(
              style: _glassPillStyle(),
              size: sideSize,
              radius: 16,
              icon: Icons.skip_next_rounded,
              iconSize: isExpanded ? 24 : 28,
              tooltip: '下一首',
              onPressed: player.hasNext ? player.playNext : null,
            ),
          ],
        ),
        Expanded(
          child: Align(
            alignment: Alignment.centerRight,
            child: IconButton(
              onPressed: () {
                if (isExpanded) {
                  setState(() => _wideRightTab = _wideRightTab == 1 ? 0 : 1);
                } else {
                  _goCompactTab(_compactTab == 0 ? 1 : 0);
                }
              },
              tooltip: '播放列表',
              icon: Icon(
                Icons.queue_music_rounded,
                color: Colors.white.withValues(alpha: 0.85),
                size: 22,
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildLyricsView(PlayerService player) {
    final raw = player.lyrics;
    if (raw == null || raw.trim().isEmpty) {
      return prism.LiquidGlass(
        key: const ValueKey('lyrics_empty'),
        style: _glassPanelStyle(),
        borderRadius: BorderRadius.circular(24),
        child: Center(
          child: Text(
            '暂无歌词',
            style: TextStyle(
              color: Colors.white.withValues(alpha: 0.58),
              fontSize: 15,
            ),
          ),
        ),
      );
    }

    final timedLyrics = _parseTimedLyrics(raw);
    if (timedLyrics.isEmpty) {
      return prism.LiquidGlass(
        key: const ValueKey('lyrics_plain'),
        style: _glassPanelStyle(),
        borderRadius: BorderRadius.circular(24),
        child: Padding(
          padding: const EdgeInsets.all(22),
          child: SingleChildScrollView(
            child: Text(
              raw.trim(),
              textAlign: TextAlign.center,
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.86),
                fontSize: 15,
                height: 1.8,
              ),
            ),
          ),
        ),
      );
    }

    final posMs = player.position.inMilliseconds;
    var activeIdx = 0;
    for (var i = 0; i < timedLyrics.length; i++) {
      if (timedLyrics[i].ms <= posMs) {
        activeIdx = i;
      } else {
        break;
      }
    }

    return prism.LiquidGlass(
      key: const ValueKey('lyrics_timed'),
      style: _glassPanelStyle(),
      borderRadius: BorderRadius.circular(24),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
        child: ListView.builder(
          itemCount: timedLyrics.length,
          itemBuilder: (context, i) {
            final isActive = i == activeIdx;
            return GestureDetector(
              onTap: () =>
                  player.seek(Duration(milliseconds: timedLyrics[i].ms)),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: AnimatedDefaultTextStyle(
                  duration: const Duration(milliseconds: 220),
                  style: TextStyle(
                    color: isActive
                        ? Colors.white
                        : Colors.white.withValues(alpha: 0.44),
                    fontSize: isActive ? 18 : 15,
                    fontWeight: isActive ? FontWeight.w700 : FontWeight.w400,
                    height: 1.45,
                  ),
                  child: Text(
                    timedLyrics[i].text,
                    textAlign: TextAlign.left,
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildPlaylistView(PlayerService player) {
    final queue = player.queue;
    return prism.LiquidGlass(
      key: const ValueKey('playlist_view'),
      style: _glassPanelStyle(),
      borderRadius: BorderRadius.circular(24),
      child: Material(
        color: Colors.transparent,
        child: ListView.builder(
          padding: const EdgeInsets.symmetric(vertical: 8),
          itemCount: queue.length,
          itemBuilder: (context, i) {
            final item = queue[i];
            final active = i == player.queueIndex;
            return ListTile(
              onTap: () => player.playAt(i),
              leading: CachedCoverImage(
                url: item.coverUrl,
                width: 42,
                height: 42,
                borderRadius: 10,
              ),
              title: Text(
                item.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: active ? const Color(0xFF80F2D8) : Colors.white,
                  fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
              subtitle: Text(
                item.artistDisplay,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: Colors.white.withValues(alpha: 0.65),
                  fontSize: 12,
                ),
              ),
              trailing: active
                  ? const Icon(
                      Icons.equalizer_rounded,
                      color: Color(0xFF80F2D8),
                    )
                  : null,
            );
          },
        ),
      ),
    );
  }
}

class _SegmentTabButton extends StatelessWidget {
  const _SegmentTabButton({
    required this.label,
    required this.selected,
    required this.onTap,
    this.compact = false,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 14 : 16,
          vertical: compact ? 5 : 7,
        ),
        decoration: BoxDecoration(
          color: selected
              ? Colors.white.withValues(alpha: 0.24)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: selected
                ? Colors.white
                : Colors.white.withValues(alpha: 0.68),
            fontSize: compact ? 12 : 13,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
          ),
        ),
      ),
    );
  }
}

class _PrismGlassIconButton extends StatelessWidget {
  const _PrismGlassIconButton({
    required this.style,
    required this.icon,
    required this.onPressed,
    this.tooltip,
  });

  final prism.LiquidGlassStyle style;
  final IconData icon;
  final VoidCallback? onPressed;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final btn = prism.LiquidGlass(
      style: style,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onPressed,
          customBorder: const CircleBorder(),
          child: SizedBox(
            width: 40,
            height: 40,
            child: Icon(icon, size: 22, color: Colors.white),
          ),
        ),
      ),
    );
    return tooltip != null ? Tooltip(message: tooltip!, child: btn) : btn;
  }
}

class _TransportGlassButton extends StatelessWidget {
  const _TransportGlassButton({
    required this.style,
    required this.size,
    required this.radius,
    required this.icon,
    required this.iconSize,
    required this.onPressed,
    required this.tooltip,
  });

  final prism.LiquidGlassStyle style;
  final double size;
  final double radius;
  final IconData icon;
  final double iconSize;
  final VoidCallback? onPressed;
  final String tooltip;

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null;
    return Tooltip(
      message: tooltip,
      child: prism.LiquidGlass(
        style: style,
        borderRadius: BorderRadius.circular(radius),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: onPressed,
            borderRadius: BorderRadius.circular(radius),
            child: SizedBox(
              width: size,
              height: size,
              child: Icon(
                icon,
                size: iconSize,
                color: enabled
                    ? Colors.white
                    : Colors.white.withValues(alpha: 0.32),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _TransportPlayButton extends StatelessWidget {
  const _TransportPlayButton({
    required this.size,
    required this.isLoading,
    required this.isPlaying,
    required this.onPressed,
  });

  final double size;
  final bool isLoading;
  final bool isPlaying;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: isLoading ? null : onPressed,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
        width: size,
        height: size,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(isPlaying ? 20 : size / 2),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              Colors.white.withValues(alpha: 0.94),
              Colors.white.withValues(alpha: 0.80),
            ],
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.white.withValues(alpha: 0.24),
              blurRadius: 18,
              spreadRadius: 1,
            ),
          ],
        ),
        child: Center(
          child: isLoading
              ? const SizedBox(
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.5,
                    color: Color(0xFF111111),
                  ),
                )
              : Icon(
                  isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                  size: size * 0.52,
                  color: const Color(0xFF111111),
                ),
        ),
      ),
    );
  }
}

class _FlowingShaderPainter extends CustomPainter {
  const _FlowingShaderPainter({
    required this.program,
    required this.phase,
    required this.primary,
    required this.secondary,
    required this.tertiary,
  });

  final ui.FragmentProgram? program;
  final double phase;
  final Color primary;
  final Color secondary;
  final Color tertiary;

  @override
  void paint(Canvas canvas, Size size) {
    final prog = program;
    if (prog == null) {
      canvas.drawRect(
        Offset.zero & size,
        Paint()..color = const Color(0xFF0E131D),
      );
      return;
    }
    final shader = prog.fragmentShader();
    final t = phase * 2 * math.pi;
    final p0 = primary;
    final p1 = secondary;
    final p2 = tertiary;
    final p3 = Color.lerp(primary, tertiary, 0.5) ?? primary;
    const base = Color(0xFF0B0F17);

    var i = 0;
    void f(double v) => shader.setFloat(i++, v);
    void c(Color col) {
      f(col.r);
      f(col.g);
      f(col.b);
    }

    f(size.width);
    f(size.height);
    f(1.0);
    f(0.0);
    f(t);
    f(t * 0.85);
    f(0.26 + 0.18 * math.cos(t));
    f(0.24 + 0.14 * math.sin(t));
    f(0.74 + 0.16 * math.sin(t + 1.4));
    f(0.32 + 0.16 * math.cos(t + 0.8));
    f(0.30 + 0.18 * math.sin(t + 2.8));
    f(0.76 + 0.14 * math.cos(t + 2.1));
    f(0.72 + 0.16 * math.cos(t + 4.0));
    f(0.74 + 0.14 * math.sin(t + 3.5));
    c(p0);
    c(p1);
    c(p2);
    c(p3);
    c(base);
    for (var k = 0; k < 4; k++) {
      final a = t * 0.3 + k * 0.8;
      final ca = math.cos(a);
      final sa = math.sin(a);
      f(ca * 1.45);
      f(-sa * 1.45);
      f(sa * 1.15);
      f(ca * 1.15);
    }

    canvas.drawRect(Offset.zero & size, Paint()..shader = shader);
    shader.dispose();
  }

  @override
  bool shouldRepaint(covariant _FlowingShaderPainter oldDelegate) =>
      oldDelegate.phase != phase ||
      oldDelegate.program != program ||
      oldDelegate.primary != primary ||
      oldDelegate.tertiary != tertiary;
}
