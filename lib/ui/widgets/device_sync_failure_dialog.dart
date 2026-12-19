import 'package:flutter/material.dart';
import 'package:m3e_collection/m3e_collection.dart';

import '../../core/models/sync_target.dart';
import '../../core/models/track.dart';

class DeviceSyncFailureDialog extends StatelessWidget {
  const DeviceSyncFailureDialog({super.key, required this.result});

  final SyncProgress result;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final groups = <String, List<Track>>{};
    for (final item in result.failedTracks) {
      final reason = item.reason.replaceFirst('Bad state: ', '');
      (groups[reason] ??= []).add(item.track);
    }

    return AlertDialog(
      icon: Icon(Icons.error_outline_rounded, color: theme.colorScheme.error),
      title: const Text('同步未完成'),
      scrollable: true,
      content: SizedBox(
        width: 400,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              [
                '${result.failedCount} 首处理失败',
                if (result.copiedCount > 0) '已传输 ${result.copiedCount} 首',
                if (result.metadataUpdatedCount > 0)
                  '已补全 ${result.metadataUpdatedCount} 首',
              ].join(' · '),
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: 12),
            for (final group in groups.entries)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Card.filled(
                  margin: EdgeInsets.zero,
                  color: theme.colorScheme.surfaceContainerHighest,
                  clipBehavior: Clip.antiAlias,
                  child: ExpansionTile(
                    tilePadding: const EdgeInsets.symmetric(horizontal: 14),
                    shape: const Border(),
                    collapsedShape: const Border(),
                    title: Text(group.key, style: theme.textTheme.bodyMedium),
                    subtitle: Text('查看 ${group.value.length} 首歌曲'),
                    children: [
                      for (final track in group.value)
                        ListTile(
                          dense: true,
                          leading: const Icon(Icons.music_note_outlined),
                          title: Text(track.title),
                        ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
      actions: [
        ButtonM3E(
          onPressed: () => Navigator.pop(context),
          label: const Text('关闭'),
        ),
      ],
    );
  }
}
