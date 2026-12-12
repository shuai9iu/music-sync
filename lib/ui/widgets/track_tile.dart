import 'package:flutter/material.dart';

import '../../core/models/track.dart';
import '../../core/utils/file_utils.dart';

class TrackTile extends StatelessWidget {
  const TrackTile({
    super.key,
    required this.track,
    this.onDownload,
    this.onPlay,
    this.onLongPress,
    this.selected,
    this.onSelectChanged,
    this.trailing,
  });

  final Track track;
  final VoidCallback? onDownload;
  final VoidCallback? onPlay;
  final VoidCallback? onLongPress;
  final bool? selected;
  final ValueChanged<bool?>? onSelectChanged;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListTile(
      onTap: (selected != null && onSelectChanged != null)
          ? () => onSelectChanged!(!selected!)
          : onPlay,
      onLongPress: onLongPress,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
      leading: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (selected != null && onSelectChanged != null)
            Checkbox(
              value: selected,
              onChanged: onSelectChanged,
            ),
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: track.coverUrl != null && track.coverUrl!.isNotEmpty
                ? Image.network(
                    track.coverUrl!,
                    width: 46,
                    height: 46,
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) => _placeholder(scheme),
                  )
                : _placeholder(scheme),
          ),
        ],
      ),
      title: Text(
        track.title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontWeight: FontWeight.w500),
      ),
      subtitle: Row(
        children: [
          Expanded(
            child: Text(
              track.album.isNotEmpty
                  ? '${track.artistDisplay} · ${track.album}'
                  : track.artistDisplay,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12.5),
            ),
          ),
          if (track.isVip) ...[
            const SizedBox(width: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
              decoration: BoxDecoration(
                color: Colors.amber.withValues(alpha: 0.2),
                borderRadius: BorderRadius.circular(5),
                border: Border.all(color: Colors.amber.shade700, width: 0.7),
              ),
              child: Text(
                'VIP',
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.bold,
                  color: Colors.amber.shade800,
                ),
              ),
            ),
          ],
          if (track.maxQualityHint != null) ...[
            const SizedBox(width: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
              decoration: BoxDecoration(
                color: scheme.primaryContainer,
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                track.maxQualityHint!,
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w600,
                  color: scheme.onPrimaryContainer,
                ),
              ),
            ),
          ],
          if (track.durationMs > 0) ...[
            const SizedBox(width: 6),
            Text(
              formatDuration(track.durationMs),
              style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12),
            ),
          ],
        ],
      ),
      trailing: trailing ??
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (onPlay != null)
                IconButton(
                  onPressed: onPlay,
                  icon: const Icon(Icons.play_arrow_rounded, size: 22),
                  tooltip: '试听',
                ),
              if (onDownload != null)
                IconButton.filledTonal(
                  onPressed: onDownload,
                  icon: const Icon(Icons.download_rounded, size: 20),
                  tooltip: '下载',
                ),
            ],
          ),
    );
  }

  Widget _placeholder(ColorScheme scheme) {
    return Container(
      width: 46,
      height: 46,
      color: scheme.surfaceContainerHighest,
      child: Icon(Icons.music_note_rounded, color: scheme.onSurfaceVariant),
    );
  }
}
