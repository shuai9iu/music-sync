import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/material.dart';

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
  late final AnimationController _flowCtrl;
  bool _showLyrics = false;

  @override
  void initState() {
    super.initState();
    _flowCtrl = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 18),
    )..repeat();
  }

  @override
  void dispose() {
    _flowCtrl.dispose();
    super.dispose();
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

  void _openQueueSheet(BuildContext context, PlayerService player) {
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
                return _LiquidGlassSurface(
                  borderRadius: const BorderRadius.vertical(
                    top: Radius.circular(28),
                  ),
                  blur: 30,
                  tintOpacity: 0.18,
                  child: Column(
                    children: [
                      const SizedBox(height: 10),
                      Container(
                        width: 38,
                        height: 4,
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.35),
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
                        color: Colors.white.withValues(alpha: 0.12),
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
          backgroundColor: const Color(0xFF0D1117),
          body: Stack(
            fit: StackFit.expand,
            children: [
              // Flowing cover-tinted liquid background
              if (track.coverUrl != null && track.coverUrl!.isNotEmpty)
                Opacity(
                  opacity: 0.55,
                  child: CachedCoverImage(
                    url: track.coverUrl,
                    width: double.infinity,
                    height: double.infinity,
                    borderRadius: 0,
                  ),
                ),
              AnimatedBuilder(
                animation: _flowCtrl,
                builder: (context, _) {
                  return CustomPaint(
                    painter: _FlowingMeshPainter(
                      phase: _flowCtrl.value,
                      primary: scheme.primary,
                      tertiary: scheme.tertiary,
                      secondary: scheme.secondary,
                    ),
                  );
                },
              ),
              BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 52, sigmaY: 52),
                child: Container(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.black.withValues(alpha: 0.30),
                        Colors.black.withValues(alpha: 0.56),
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
                          // Top Liquid Glass Bar
                          Row(
                            children: [
                              _LiquidGlassIconButton(
                                icon: Icons.keyboard_arrow_down_rounded,
                                tooltip: '收起播放器',
                                onPressed: () => Navigator.of(context).pop(),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Center(
                                  child: _LiquidGlassSurface(
                                    borderRadius: BorderRadius.circular(999),
                                    blur: 18,
                                    tintOpacity: 0.14,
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
                              const SizedBox(width: 10),
                              if (hasLyrics) ...[
                                _LiquidGlassIconButton(
                                  icon: _showLyrics
                                      ? Icons.album_rounded
                                      : Icons.lyrics_rounded,
                                  tooltip: _showLyrics ? '显示封面' : '显示歌词',
                                  isActive: _showLyrics,
                                  onPressed: () =>
                                      setState(() => _showLyrics = !_showLyrics),
                                ),
                                const SizedBox(width: 8),
                              ],
                              _LiquidGlassIconButton(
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

                          // Center Artwork or Liquid Glass Lyrics Card
                          Expanded(
                            child: AnimatedSwitcher(
                              duration: const Duration(milliseconds: 280),
                              child: _showLyrics && hasLyrics
                                  ? _buildLyricsGlassCard(
                                      player,
                                      timedLyrics,
                                      posMs,
                                    )
                                  : _buildArtworkStage(player, track),
                            ),
                          ),
                          const SizedBox(height: 14),

                          // Track Title & Artist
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
                              color: Colors.white.withValues(alpha: 0.72),
                              fontSize: 13.5,
                            ),
                          ),

                          if (player.error != null) ...[
                            const SizedBox(height: 10),
                            _LiquidGlassSurface(
                              borderRadius: BorderRadius.circular(14),
                              blur: 16,
                              tintColor: const Color(0xFFFF5252),
                              tintOpacity: 0.22,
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
                          ],
                          const SizedBox(height: 16),

                          // Bottom Liquid Glass Control Dock
                          _LiquidGlassSurface(
                            borderRadius: BorderRadius.circular(28),
                            blur: 28,
                            tintOpacity: 0.16,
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
                                              .withValues(alpha: 0.72),
                                          fontSize: 11.5,
                                        ),
                                      ),
                                      Text(
                                        formatDuration(totalMs),
                                        style: TextStyle(
                                          color: Colors.white
                                              .withValues(alpha: 0.72),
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
                                    _LiquidGlassIconButton(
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
                                    _LiquidGlassIconButton(
                                      icon: Icons.skip_next_rounded,
                                      size: 48,
                                      iconSize: 28,
                                      tooltip: '下一首',
                                      onPressed: player.hasNext
                                          ? player.playNext
                                          : null,
                                    ),
                                    IconButton(
                                      onPressed: () =>
                                          _openQueueSheet(context, player),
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
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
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
  ) {
    if (timedLyrics.isEmpty) {
      return _LiquidGlassSurface(
        key: const ValueKey('lyrics_plain'),
        borderRadius: BorderRadius.circular(24),
        blur: 22,
        tintOpacity: 0.14,
        padding: const EdgeInsets.all(20),
        child: SingleChildScrollView(
          child: Text(
            player.lyrics!.trim(),
            textAlign: TextAlign.center,
            style: TextStyle(
              color: Colors.white.withValues(alpha: 0.85),
              fontSize: 15,
              height: 1.8,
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

    return _LiquidGlassSurface(
      key: const ValueKey('lyrics_timed'),
      borderRadius: BorderRadius.circular(24),
      blur: 22,
      tintOpacity: 0.14,
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
      child: ListView.builder(
        itemCount: timedLyrics.length,
        itemBuilder: (context, i) {
          final isActive = i == activeIdx;
          return GestureDetector(
            onTap: () => player.seek(Duration(milliseconds: timedLyrics[i].ms)),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 7),
              child: AnimatedDefaultTextStyle(
                duration: const Duration(milliseconds: 220),
                style: TextStyle(
                  color: isActive
                      ? Colors.white
                      : Colors.white.withValues(alpha: 0.45),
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
    );
  }
}

class _LiquidGlassSurface extends StatelessWidget {
  const _LiquidGlassSurface({
    super.key,
    required this.child,
    required this.borderRadius,
    this.blur = 22,
    this.tintColor = Colors.white,
    this.tintOpacity = 0.14,
    this.padding,
  });

  final Widget child;
  final BorderRadius borderRadius;
  final double blur;
  final Color tintColor;
  final double tintOpacity;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: borderRadius,
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: blur, sigmaY: blur),
        child: Container(
          padding: padding,
          decoration: BoxDecoration(
            borderRadius: borderRadius,
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                tintColor.withValues(alpha: tintOpacity + 0.08),
                tintColor.withValues(alpha: tintOpacity * 0.65),
              ],
            ),
            border: Border.all(
              color: Colors.white.withValues(alpha: 0.28),
              width: 1.0,
            ),
          ),
          child: child,
        ),
      ),
    );
  }
}

class _LiquidGlassIconButton extends StatelessWidget {
  const _LiquidGlassIconButton({
    required this.icon,
    required this.onPressed,
    this.tooltip,
    this.size = 40,
    this.iconSize = 22,
    this.isActive = false,
  });

  final IconData icon;
  final VoidCallback? onPressed;
  final String? tooltip;
  final double size;
  final double iconSize;
  final bool isActive;

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null;
    final btn = _LiquidGlassSurface(
      borderRadius: BorderRadius.circular(size / 2),
      blur: 18,
      tintOpacity: isActive ? 0.26 : 0.14,
      child: InkWell(
        onTap: onPressed,
        borderRadius: BorderRadius.circular(size / 2),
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
              Colors.white.withValues(alpha: 0.92),
              Colors.white.withValues(alpha: 0.78),
            ],
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.white.withValues(alpha: 0.22),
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

class _FlowingMeshPainter extends CustomPainter {
  const _FlowingMeshPainter({
    required this.phase,
    required this.primary,
    required this.tertiary,
    required this.secondary,
  });

  final double phase;
  final Color primary;
  final Color tertiary;
  final Color secondary;

  @override
  void paint(Canvas canvas, Size size) {
    final t = phase * 2 * math.pi;
    void drawOrb(Offset center, double radius, Color color) {
      final paint = Paint()
        ..shader = RadialGradient(
          colors: [
            color.withValues(alpha: 0.42),
            color.withValues(alpha: 0.0),
          ],
        ).createShader(Rect.fromCircle(center: center, radius: radius));
      canvas.drawCircle(center, radius, paint);
    }

    final r = size.shortestSide * 0.65;
    drawOrb(
      Offset(
        size.width * (0.28 + 0.18 * math.cos(t)),
        size.height * (0.25 + 0.14 * math.sin(t)),
      ),
      r,
      primary,
    );
    drawOrb(
      Offset(
        size.width * (0.72 + 0.16 * math.sin(t + 1.4)),
        size.height * (0.52 + 0.16 * math.cos(t + 0.8)),
      ),
      r * 1.1,
      tertiary,
    );
    drawOrb(
      Offset(
        size.width * (0.45 + 0.20 * math.cos(t + 3.0)),
        size.height * (0.82 + 0.10 * math.sin(t + 2.2)),
      ),
      r * 0.9,
      secondary,
    );
  }

  @override
  bool shouldRepaint(covariant _FlowingMeshPainter oldDelegate) =>
      oldDelegate.phase != phase ||
      oldDelegate.primary != primary ||
      oldDelegate.tertiary != tertiary;
}
