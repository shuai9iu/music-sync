import 'package:flutter/material.dart';

import '../../app/app_state.dart';
import '../../core/utils/file_utils.dart';

class PlayerPage extends StatelessWidget {
  const PlayerPage({super.key, required this.appState});

  final AppState appState;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: appState.playerService,
      builder: (context, _) {
        final player = appState.playerService;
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

        return Scaffold(
          appBar: AppBar(
            title: const Text('正在试听'),
            actions: [
              IconButton(
                onPressed: () {
                  appState.downloadTrack(track);
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text('已加入下载队列：${track.title}')),
                  );
                },
                icon: const Icon(Icons.download_rounded),
                tooltip: '下载该歌曲',
              ),
            ],
          ),
          body: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
            child: Column(
              children: [
                const Spacer(),
                ClipRRect(
                  borderRadius: BorderRadius.circular(24),
                  child: track.coverUrl != null && track.coverUrl!.isNotEmpty
                      ? Image.network(
                          track.coverUrl!,
                          width: 240,
                          height: 240,
                          fit: BoxFit.cover,
                          errorBuilder: (_, _, _) => _coverFallback(scheme),
                        )
                      : _coverFallback(scheme),
                ),
                const SizedBox(height: 24),
                Text(
                  track.title,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                ),
                const SizedBox(height: 6),
                Text(
                  track.album.isNotEmpty
                      ? '${track.artistDisplay} · ${track.album}'
                      : track.artistDisplay,
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 14),
                ),
                if (player.error != null) ...[
                  const SizedBox(height: 10),
                  Text(
                    player.error!,
                    style: TextStyle(color: scheme.error, fontSize: 12.5),
                    textAlign: TextAlign.center,
                  ),
                ],
                const SizedBox(height: 20),
                if (player.lyrics != null && player.lyrics!.isNotEmpty)
                  Expanded(
                    flex: 2,
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: scheme.surfaceContainerLow,
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: SingleChildScrollView(
                        child: Text(
                          player.lyrics!
                              .replaceAll(RegExp(r'\[\d{2}:\d{2}[.:]\d{2,3}\]'), '')
                              .trim(),
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: scheme.onSurfaceVariant,
                            height: 1.7,
                          ),
                        ),
                      ),
                    ),
                  )
                else
                  const Spacer(),
                const SizedBox(height: 12),
                Slider(
                  value: posMs.toDouble(),
                  max: totalMs.toDouble(),
                  onChanged: (v) =>
                      player.seek(Duration(milliseconds: v.round())),
                ),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      formatDuration(posMs),
                      style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12),
                    ),
                    Text(
                      formatDuration(totalMs),
                      style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    if (player.isLoading)
                      const SizedBox(
                        width: 56,
                        height: 56,
                        child: Center(child: CircularProgressIndicator()),
                      )
                    else
                      FilledButton(
                        style: FilledButton.styleFrom(
                          shape: const CircleBorder(),
                          padding: const EdgeInsets.all(18),
                        ),
                        onPressed: player.togglePlayPause,
                        child: Icon(
                          player.isPlaying
                              ? Icons.pause_rounded
                              : Icons.play_arrow_rounded,
                          size: 32,
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 16),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _coverFallback(ColorScheme scheme) {
    return Container(
      width: 240,
      height: 240,
      color: scheme.surfaceContainerHighest,
      child: Icon(
        Icons.music_note_rounded,
        size: 72,
        color: scheme.onSurfaceVariant,
      ),
    );
  }
}
