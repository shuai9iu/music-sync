import 'package:flutter/material.dart';

import '../../core/models/sync_target.dart';

class AudioReplacementBadge extends StatelessWidget {
  const AudioReplacementBadge({
    super.key,
    required this.platform,
    this.version,
  });

  final String platform;
  final String? version;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final badge = DecoratedBox(
      decoration: BoxDecoration(
        color: theme.colorScheme.secondaryContainer,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.swap_horiz_rounded,
              size: 16,
              color: theme.colorScheme.onSecondaryContainer,
            ),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                '已换音源 · $platform',
                style: theme.textTheme.labelMedium?.copyWith(
                  color: theme.colorScheme.onSecondaryContainer,
                ),
              ),
            ),
          ],
        ),
      ),
    );
    final actual = version;
    if (actual == null) return badge;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        badge,
        Padding(
          padding: const EdgeInsetsDirectional.only(top: 4, start: 2),
          child: Text(
            '实际版本 · $actual',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ],
    );
  }
}

class SyncAudioReplacements extends StatelessWidget {
  const SyncAudioReplacements({
    super.key,
    required this.replacements,
    required this.platformName,
  });

  final List<SyncAudioReplacement> replacements;
  final String Function(String) platformName;

  @override
  Widget build(BuildContext context) => ExpansionTile(
    tilePadding: EdgeInsets.zero,
    leading: const Icon(Icons.swap_horiz_rounded),
    title: Text('已换音源 ${replacements.length} 首'),
    subtitle: Text(
      replacements
          .map((entry) => platformName(entry.platformId))
          .toSet()
          .join('、'),
    ),
    children: [
      for (final entry in replacements)
        ListTile(
          dense: true,
          title: Text(entry.track.title),
          subtitle: Align(
            alignment: AlignmentDirectional.centerStart,
            child: AudioReplacementBadge(
              platform: platformName(entry.platformId),
              version: entry.version,
            ),
          ),
        ),
    ],
  );
}
