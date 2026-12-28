import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart' as mx;

import '../../core/services/player_service.dart';
import '../../core/utils/file_utils.dart';
import 'cached_cover_image.dart';
import 'miuix_icons.dart';

class MiuixPlayerBar extends StatelessWidget {
  const MiuixPlayerBar({
    super.key,
    required this.player,
    required this.totalMs,
    required this.openPlayer,
  });

  final PlayerService player;
  final int totalMs;
  final VoidCallback openPlayer;

  @override
  Widget build(BuildContext context) {
    final track = player.currentTrack;
    if (track == null) return const SizedBox.shrink();
    final c = mx.MiuixTheme.of(context).colors;
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 600;
        final size = wide ? 52.0 : 42.0;
        return Padding(
          padding: EdgeInsets.fromLTRB(16, 10, 16, wide ? 16 : 0),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!wide) _progress(context, false),
              mx.MiuixCard(
                cornerRadius: wide ? 22 : 12,
                colors: mx.MiuixCardColors(
                  color: wide ? c.surfaceContainer : c.surface,
                  contentColor: c.onSurface,
                ),
                insideMargin: EdgeInsets.symmetric(
                  horizontal: wide ? 16 : 0,
                  vertical: wide ? 12 : 10,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: mx.MiuixPressable(
                        onPressed: openPlayer,
                        semanticLabel: '打开播放器',
                        shape: const mx.MiuixSquircleBorder(cornerRadius: 12),
                        child: Row(
                          children: [
                            CachedCoverImage(
                              url: track.coverUrl,
                              width: size,
                              height: size,
                              borderRadius: 12,
                              heroTag: 'player-art-${track.uniqueKey}',
                            ),
                            SizedBox(width: wide ? 16 : 10),
                            Expanded(
                              flex: 2,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  mx.MiuixText(
                                    track.title,
                                    fontSize: wide ? 17 : 15,
                                    fontWeight: FontWeight.w600,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  const SizedBox(height: 3),
                                  mx.MiuixText(
                                    player.error ??
                                        player.excerptLabel ??
                                        track.artistDisplay,
                                    color: player.error != null
                                        ? c.error
                                        : c.onSurfaceVariantSummary,
                                    fontSize: 13,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ],
                              ),
                            ),
                            if (wide)
                              Expanded(
                                flex: 3,
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 24,
                                  ),
                                  child: _progress(context, true),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    if (player.hasPrevious &&
                        (wide || constraints.maxWidth >= 360))
                      Tooltip(
                        message: '上一首',
                        child: mx.MiuixIconButton(
                          onPressed: player.playPrevious,
                          child: const MiuixSkipIcon(previous: true),
                        ),
                      ),
                    Tooltip(
                      message: player.isPlaying ? '暂停' : '播放',
                      child: mx.MiuixIconButton(
                        onPressed: player.isLoading
                            ? null
                            : player.togglePlayPause,
                        minHeight: 44,
                        minWidth: 44,
                        cornerRadius: 22,
                        backgroundColor: c.onSurface,
                        child: player.isLoading
                            ? mx.MiuixInfiniteProgressIndicator(
                                size: 20,
                                color: c.surface,
                              )
                            : MiuixPlaybackIcon(
                                playing: player.isPlaying,
                                color: c.surface,
                                size: 23,
                              ),
                      ),
                    ),
                    if (player.hasNext)
                      Tooltip(
                        message: '下一首',
                        child: mx.MiuixIconButton(
                          onPressed: player.playNext,
                          child: const MiuixSkipIcon(previous: false),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _progress(BuildContext context, bool wide) {
    final c = mx.MiuixTheme.of(context).colors;
    return ValueListenableBuilder<Duration>(
      valueListenable: player.clock,
      builder: (_, position, _) {
        final elapsed = position.inMilliseconds.clamp(0, totalMs);
        final progress = mx.MiuixLinearProgressIndicator(
          progress: elapsed / totalMs,
          height: wide ? 5 : 3,
          colors: mx.MiuixProgressIndicatorColors(
            foregroundColor: c.primary,
            disabledForegroundColor: c.disabledPrimary,
            backgroundColor: c.sliderBackground,
          ),
        );
        if (!wide) return progress;
        return Row(
          children: [
            mx.MiuixText(
              elapsed == 0 ? '00:00' : formatDuration(elapsed),
              fontSize: 12,
              color: c.onSurfaceVariantSummary,
            ),
            const SizedBox(width: 10),
            Expanded(child: progress),
            const SizedBox(width: 10),
            mx.MiuixText(
              formatDuration(totalMs),
              fontSize: 12,
              color: c.onSurfaceVariantSummary,
            ),
          ],
        );
      },
    );
  }
}

/// Soften the bottom edge of scrolling lists immediately above the player.
class MiuixPlayerFade extends StatelessWidget {
  const MiuixPlayerFade({super.key, required this.player});

  final PlayerService player;

  @override
  Widget build(BuildContext context) {
    final surface = mx.MiuixTheme.of(context).colors.surface;
    return ListenableBuilder(
      listenable: player,
      builder: (_, child) =>
          player.currentTrack == null ? const SizedBox.shrink() : child!,
      child: IgnorePointer(
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [surface.withValues(alpha: 0), surface],
            ),
          ),
        ),
      ),
    );
  }
}
