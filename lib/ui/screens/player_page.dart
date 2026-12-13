import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../../app/app_state.dart';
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
  bool _showLyrics = false;

  @override
  void initState() {
    super.initState();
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
      // Headless test environment fallback.
    }
  }

  @override
  void dispose() {
    _flowCtrl.dispose();
    super.dispose();
  }

  prism.LiquidGlassStyle _dockGlassStyle(ColorScheme scheme) {
    return prism.LiquidGlassStyle(
      tint: Colors.black.withValues(alpha: 0.36),
      contrast: -0.35,
      blur: 1.5,
      haze: 0.72,
      hazeBlur: 16.0,
      refraction: 58,
      bevel: 22,
      saturation: 2.1,
      brightness: 1.06,
      rim: 0.42,
      rimWidth: 1.35,
      rimTail: 0.22,
      rimFocus: 0.9,
      rimAdded: 0.36,
      dispersion: 4.5,
      hairline: 0.2,
      hairlineSide: 0.75,
    );
  }

  prism.LiquidGlassStyle _pillGlassStyle({bool active = false, Color? tint}) {
    return prism.LiquidGlassStyle(
      tint: tint ??
          (active ? Colors.white : Colors.black)
              .withValues(alpha: active ? 0.24 : 0.30),
      contrast: -0.25,
      blur: 1.0,
      haze: 0.58,
      hazeBlur: 12.0,
      refraction: 52,
      bevel: 18,
      saturation: 2.0,
      brightness: 1.08,
      rim: 0.48,
      rimWidth: 1.3,
      rimTail: 0.2,
      rimFocus: 0.95,
      rimAdded: 0.4,
      dispersion: 5.0,
      hairline: 0.22,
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

  void _openQueueSheet(BuildContext context, PlayerService player, ColorScheme scheme) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (ctx) {
        return ListenableBuilder(
          listenable: player,
          builder: (ctx, _) {
            final queue = player.queue;
            return DraggableScrollableSheet(
              initialChildSize: 0.55,
              minChildSize: 0.35,
              maxChildSize: 0.85,
              expand: false,
              builder: (ctx, scrollCtrl) {
                return prism.LiquidGlassScope(
                  enabled: true,
                  quality: prism.LiquidGlassQuality.ultra,
                  child: prism.LiquidGlassHost(
                    enabled: true,
                    child: prism.LiquidGlass(
                      style: _dockGlassStyle(scheme),
                      borderRadius: const BorderRadius.vertical(
                        top: Radius.circular(28),
                      ),
                      child: Material(
                        color: Colors.transparent,
                        child: Column(
                          children: [
                            const SizedBox(height: 10),
                            Container(
                              width: 38,
                              height: 4,
                              decoration: BoxDecoration(
                                color: Colors.white.withValues(alpha: 0.38),
                                borderRadius: BorderRadius.circular(2),
                              ),
                            ),
                            Padding(
                              padding: const EdgeInsets.fromLTRB(20, 14, 16, 8),
                              child: Row(
                                children: [
                                  const Icon(
                                    Icons.queue_music_rounded,
                                    color: Colors.white,
                                    size: 20,
                                  ),
                                  const SizedBox(width: 8),
                                  Text(
                                    '播放列表 (${queue.length})',
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 16,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  const Spacer(),
                                  Text(
                                    player.loopMode.label,
                                    style: TextStyle(
                                      color: Colors.white.withValues(alpha: 0.72),
                                      fontSize: 12,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Divider(
                              height: 1,
                              color: Colors.white.withValues(alpha: 0.14),
                            ),
                            Expanded(
                              child: ListView.builder(
                                controller: scrollCtrl,
                                itemCount: queue.length,
                                itemBuilder: (ctx, i) {
                                  final item = queue[i];
                                  final active = i == player.queueIndex;
                                  return ListTile(
                                    onTap: () {
                                      player.playAt(i);
                                      Navigator.of(ctx).pop();
                                    },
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
                                        color: active
                                            ? const Color(0xFF80F2D8)
                                            : Colors.white,
                                        fontWeight: active
                                            ? FontWeight.w700
                                            : FontWeight.w500,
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
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              },
            );
          },
        );
      },
    );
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

        final totalMs = player.duration.inMilliseconds > 0
            ? player.duration.inMilliseconds
            : (track.durationMs > 0 ? track.durationMs : 1);
        final posMs = player.position.inMilliseconds.clamp(0, totalMs);
        final hasLyrics = player.lyrics != null && player.lyrics!.trim().isNotEmpty;
        final timedLyrics = hasLyrics
            ? _parseTimedLyrics(player.lyrics!)
            : const <({int ms, String text})>[];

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
                  // Real md3Music flowing_background.frag GPU shader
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
                      opacity: 0.24,
                      child: ImageFiltered(
                        imageFilter: ui.ImageFilter.blur(sigmaX: 44, sigmaY: 44),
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
                            Colors.black.withValues(alpha: 0.42),
                          ],
                        ),
                      ),
                    ),
                  ),

                  SafeArea(
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 520),
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(20, 12, 20, 18),
                          child: Column(
                            children: [
                              // Top prism_ui LiquidGlass Bar
                              Row(
                                children: [
                                  _PrismGlassIconButton(
                                    style: _pillGlassStyle(),
                                    icon: Icons.keyboard_arrow_down_rounded,
                                    tooltip: '收起播放器',
                                    onPressed: () => Navigator.of(context).pop(),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Center(
                                      child: prism.LiquidGlass(
                                        style: _pillGlassStyle(),
                                        child: Padding(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 14,
                                            vertical: 7,
                                          ),
                                          child: Text(
                                            player.queue.length > 1
                                                ? '正在播放 · ${player.queueIndex + 1}/${player.queue.length}'
                                                : '正在播放',
                                            style: const TextStyle(
                                              color: Colors.white,
                                              fontSize: 12.5,
                                              fontWeight: FontWeight.w500,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  if (hasLyrics) ...[
                                    _PrismGlassIconButton(
                                      style: _pillGlassStyle(active: _showLyrics),
                                      icon: _showLyrics
                                          ? Icons.album_rounded
                                          : Icons.lyrics_rounded,
                                      tooltip: _showLyrics ? '显示封面' : '显示歌词',
                                      onPressed: () => setState(
                                        () => _showLyrics = !_showLyrics,
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                  ],
                                  _PrismGlassIconButton(
                                    style: _pillGlassStyle(),
                                    icon: Icons.download_rounded,
                                    tooltip: '下载该歌曲',
                                    onPressed: () {
                                      widget.appState.downloadTrack(track);
                                      ScaffoldMessenger.of(context).showSnackBar(
                                        SnackBar(
                                          content: Text('已加入下载队列：${track.title}'),
                                        ),
                                      );
                                    },
                                  ),
                                ],
                              ),
                              const SizedBox(height: 18),

                              // Center Artwork or prism_ui LiquidGlass Lyrics Card
                              Expanded(
                                child: AnimatedSwitcher(
                                  duration: const Duration(milliseconds: 280),
                                  child: _showLyrics && hasLyrics
                                      ? _buildLyricsGlassCard(
                                          player,
                                          timedLyrics,
                                          posMs,
                                          scheme,
                                        )
                                      : _buildArtworkStage(player, track),
                                ),
                              ),
                              const SizedBox(height: 14),

                              Text(
                                track.title,
                                textAlign: TextAlign.center,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 22,
                                  fontWeight: FontWeight.bold,
                                  letterSpacing: -0.2,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                track.album.isNotEmpty
                                    ? '${track.artistDisplay} · ${track.album}'
                                    : track.artistDisplay,
                                textAlign: TextAlign.center,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: Colors.white.withValues(alpha: 0.74),
                                  fontSize: 13.5,
                                ),
                              ),

                              if (player.error != null) ...[
                                const SizedBox(height: 10),
                                prism.LiquidGlass(
                                  style: _pillGlassStyle(
                                    tint: const Color(0x66FF5252),
                                  ),
                                  borderRadius: BorderRadius.circular(14),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 14,
                                      vertical: 8,
                                    ),
                                    child: Text(
                                      player.error!,
                                      textAlign: TextAlign.center,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 12.5,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                              const SizedBox(height: 16),

                              // Bottom prism_ui LiquidGlass Control Dock
                              prism.LiquidGlass(
                                style: _dockGlassStyle(scheme),
                                borderRadius: BorderRadius.circular(28),
                                child: Padding(
                                  padding: const EdgeInsets.fromLTRB(18, 14, 18, 16),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      SliderTheme(
                                        data: SliderTheme.of(context).copyWith(
                                          trackHeight: 4,
                                          thumbShape: const RoundSliderThumbShape(
                                            enabledThumbRadius: 6,
                                          ),
                                          activeTrackColor: Colors.white,
                                          inactiveTrackColor:
                                              Colors.white.withValues(alpha: 0.24),
                                          thumbColor: Colors.white,
                                          overlayColor:
                                              Colors.white.withValues(alpha: 0.16),
                                        ),
                                        child: Slider(
                                          value: posMs.toDouble(),
                                          max: totalMs.toDouble(),
                                          onChanged: (v) => player.seek(
                                            Duration(milliseconds: v.round()),
                                          ),
                                        ),
                                      ),
                                      Padding(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 6,
                                        ),
                                        child: Row(
                                          mainAxisAlignment:
                                              MainAxisAlignment.spaceBetween,
                                          children: [
                                            Text(
                                              formatDuration(posMs),
                                              style: TextStyle(
                                                color: Colors.white
                                                    .withValues(alpha: 0.74),
                                                fontSize: 11.5,
                                              ),
                                            ),
                                            Text(
                                              formatDuration(totalMs),
                                              style: TextStyle(
                                                color: Colors.white
                                                    .withValues(alpha: 0.74),
                                                fontSize: 11.5,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      const SizedBox(height: 10),
                                      Row(
                                        mainAxisAlignment:
                                            MainAxisAlignment.spaceEvenly,
                                        children: [
                                          IconButton(
                                            onPressed: player.cycleLoopMode,
                                            tooltip: player.loopMode.label,
                                            icon: Icon(
                                              _loopIcon(player.loopMode),
                                              color: Colors.white
                                                  .withValues(alpha: 0.85),
                                              size: 22,
                                            ),
                                          ),
                                          _PrismGlassIconButton(
                                            style: _pillGlassStyle(),
                                            icon: Icons.skip_previous_rounded,
                                            size: 48,
                                            iconSize: 28,
                                            tooltip: '上一首',
                                            onPressed: player.hasPrevious
                                                ? player.playPrevious
                                                : null,
                                          ),
                                          _LiquidGlassPlayButton(
                                            isLoading: player.isLoading,
                                            isPlaying: player.isPlaying,
                                            onPressed: player.togglePlayPause,
                                          ),
                                          _PrismGlassIconButton(
                                            style: _pillGlassStyle(),
                                            icon: Icons.skip_next_rounded,
                                            size: 48,
                                            iconSize: 28,
                                            tooltip: '下一首',
                                            onPressed: player.hasNext
                                                ? player.playNext
                                                : null,
                                          ),
                                          IconButton(
                                            onPressed: () => _openQueueSheet(
                                              context,
                                              player,
                                              scheme,
                                            ),
                                            tooltip: '播放列表',
                                            icon: Icon(
                                              Icons.queue_music_rounded,
                                              color: Colors.white
                                                  .withValues(alpha: 0.85),
                                              size: 22,
                                            ),
                                          ),
                                        ],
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
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildArtworkStage(PlayerService player, dynamic track) {
    return Center(
      key: const ValueKey('artwork'),
      child: AnimatedScale(
        scale: player.isPlaying ? 1.0 : 0.93,
        duration: const Duration(milliseconds: 350),
        curve: Curves.easeOutCubic,
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(28),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.48),
                blurRadius: 36,
                offset: const Offset(0, 18),
              ),
            ],
          ),
          child: CachedCoverImage(
            url: track.coverUrl,
            width: 248,
            height: 248,
            borderRadius: 28,
            fallbackIconSize: 76,
          ),
        ),
      ),
    );
  }

  Widget _buildLyricsGlassCard(
    PlayerService player,
    List<({int ms, String text})> timedLyrics,
    int posMs,
    ColorScheme scheme,
  ) {
    if (timedLyrics.isEmpty) {
      return prism.LiquidGlass(
        key: const ValueKey('lyrics_plain'),
        style: _dockGlassStyle(scheme),
        borderRadius: BorderRadius.circular(24),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: SingleChildScrollView(
            child: Text(
              player.lyrics!.trim(),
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
      style: _dockGlassStyle(scheme),
      borderRadius: BorderRadius.circular(24),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
        child: ListView.builder(
          itemCount: timedLyrics.length,
          itemBuilder: (context, i) {
            final isActive = i == activeIdx;
            return GestureDetector(
              onTap: () =>
                  player.seek(Duration(milliseconds: timedLyrics[i].ms)),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 7),
                child: AnimatedDefaultTextStyle(
                  duration: const Duration(milliseconds: 220),
                  style: TextStyle(
                    color: isActive
                        ? Colors.white
                        : Colors.white.withValues(alpha: 0.46),
                    fontSize: isActive ? 17 : 14.5,
                    fontWeight: isActive ? FontWeight.w700 : FontWeight.w400,
                    height: 1.45,
                  ),
                  child: Text(
                    timedLyrics[i].text,
                    textAlign: TextAlign.center,
                  ),
                ),
              ),
            );
          },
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
    this.size = 40,
    this.iconSize = 22,
  });

  final prism.LiquidGlassStyle style;
  final IconData icon;
  final VoidCallback? onPressed;
  final String? tooltip;
  final double size;
  final double iconSize;

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null;
    final btn = prism.LiquidGlass(
      style: style,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onPressed,
          customBorder: const CircleBorder(),
          child: SizedBox(
            width: size,
            height: size,
            child: Icon(
              icon,
              size: iconSize,
              color: enabled
                  ? Colors.white
                  : Colors.white.withValues(alpha: 0.35),
            ),
          ),
        ),
      ),
    );
    return tooltip != null ? Tooltip(message: tooltip!, child: btn) : btn;
  }
}

class _LiquidGlassPlayButton extends StatelessWidget {
  const _LiquidGlassPlayButton({
    required this.isLoading,
    required this.isPlaying,
    required this.onPressed,
  });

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
        width: 68,
        height: 68,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(isPlaying ? 24 : 34),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              Colors.white.withValues(alpha: 0.94),
              Colors.white.withValues(alpha: 0.78),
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
                  width: 26,
                  height: 26,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.5,
                    color: Color(0xFF111111),
                  ),
                )
              : Icon(
                  isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                  size: 36,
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

    // Pack the exact 45 floats expected by md3Music shaders/flowing_background.frag
    var i = 0;
    void f(double v) => shader.setFloat(i++, v);
    void c(Color col) {
      f(col.r);
      f(col.g);
      f(col.b);
    }

    f(size.width);
    f(size.height); // uSize
    f(1.0); // uMotion
    f(0.0); // uDim
    f(t);
    f(t * 0.85); // uPhases
    // uCentre0..3
    f(0.26 + 0.18 * math.cos(t));
    f(0.24 + 0.14 * math.sin(t));
    f(0.74 + 0.16 * math.sin(t + 1.4));
    f(0.32 + 0.16 * math.cos(t + 0.8));
    f(0.30 + 0.18 * math.sin(t + 2.8));
    f(0.76 + 0.14 * math.cos(t + 2.1));
    f(0.72 + 0.16 * math.cos(t + 4.0));
    f(0.74 + 0.14 * math.sin(t + 3.5));
    // uPigment0..3 + uBase
    c(p0);
    c(p1);
    c(p2);
    c(p3);
    c(base);
    // uShape0..3 (inverse-radius 2x2 matrices)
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
