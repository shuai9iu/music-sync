import 'package:flutter/material.dart';
import 'package:m3e_collection/m3e_collection.dart';

import '../../core/models/track.dart';
import '../../core/utils/file_utils.dart';
import 'adaptive_controls.dart';
import 'cached_cover_image.dart';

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
    this.coverHeroTag,
  });

  final Track track;
  final VoidCallback? onDownload;
  final VoidCallback? onPlay;
  final VoidCallback? onLongPress;
  final bool? selected;
  final ValueChanged<bool?>? onSelectChanged;
  final Widget? trailing;
  final Object? coverHeroTag;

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
            Checkbox(value: selected, onChanged: onSelectChanged).forUi(context),
          CachedCoverImage(
            url: track.coverUrl,
            width: 46,
            height: 46,
            borderRadius: 8,
            heroTag: coverHeroTag,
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
      trailing:
          trailing ??
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (onPlay != null)
                IconButtonM3E(
                  size: IconButtonM3ESize.xs,
                  onPressed: onPlay,
                  icon: const Icon(Icons.play_arrow_rounded),
                  tooltip: '试听',
                ).forUi(context),
              if (onDownload != null)
                IconButtonM3E(
                  variant: IconButtonM3EVariant.tonal,
                  size: IconButtonM3ESize.xs,
                  onPressed: onDownload,
                  icon: const Icon(Icons.download_rounded),
                  tooltip: '下载',
                ).forUi(context),
            ],
          ),
    );
  }
}
