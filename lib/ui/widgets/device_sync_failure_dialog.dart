import 'package:flutter/material.dart';
import 'package:m3e_collection/m3e_collection.dart';

import '../../core/models/sync_target.dart';
import '../../core/models/track.dart';
import '../../core/services/device_sync_batch.dart' show syncErrorMessage;
import '../../core/services/device_sync_service.dart';
import 'adaptive_controls.dart';
import 'audio_replacement_badge.dart';
import 'ui_dialog.dart';

class DeviceSyncFailureDialog extends StatelessWidget {
  const DeviceSyncFailureDialog({
    super.key,
    this.result,
    this.problem,
    this.folderName,
    this.failedPlaylists = const [],
    this.allowRetry = false,
    this.platformName,
    this.onReconnect,
  });

  final SyncProgress? result;
  final String? problem;
  final String? folderName;
  final List<String> failedPlaylists;
  final bool allowRetry;
  final String Function(String)? platformName;
  final VoidCallback? onReconnect;

  static String _message(String reason) {
    final lower = reason.toLowerCase();
    if (lower.contains('timeoutexception') ||
        lower.contains('socketexception')) {
      return '网络连接超时，请检查网络后重试';
    }
    if (lower.contains('platformexception') ||
        lower.contains('filesystemexception') ||
        lower.contains('exception') ||
        lower.contains('error:')) {
      return '同步时遇到问题，请展开查看详情';
    }
    return reason;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final songs =
        result?.failedTracks ?? const <({Track track, String reason})>[];
    final copied = result?.copiedCount ?? 0;
    final updated = result?.metadataUpdatedCount ?? 0;
    final replacements =
        result?.audioReplacements ?? const <SyncAudioReplacement>[];
    final advice = DeviceSyncService.summarizeFailureAdvice(songs);
    final cleanProblem = problem == null
        ? null
        : syncErrorMessage(
            DeviceSyncService.diagnoseFailure(
              problem!.replaceFirst('Bad state: ', ''),
            ),
          );

    return UiDialog(
      icon: Icon(Icons.error_outline_rounded, color: theme.colorScheme.error),
      title: Text(folderName == null ? '同步未完成' : '「$folderName」同步未完成'),
      scrollable: true,
      content: SizedBox(
        width: 400,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (cleanProblem != null) ...[
              Text(_message(cleanProblem)),
              if (_message(cleanProblem) != cleanProblem)
                ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  title: const Text('技术详情'),
                  children: [SelectableText(cleanProblem)],
                ),
            ],
            if (songs.isNotEmpty || copied > 0 || updated > 0)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(
                  [
                    if (songs.isNotEmpty) '${result!.failedCount} 首处理失败',
                    if (copied > 0) '已传输 $copied 首',
                    if (updated > 0) '已补全 $updated 首',
                  ].join(' · '),
                  style: theme.textTheme.bodyMedium,
                ),
              ),
            if (failedPlaylists.isNotEmpty) ...[
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                leading: const Icon(Icons.playlist_remove_rounded),
                title: Text('${failedPlaylists.length} 个在线歌单未读全'),
                subtitle: const Text('随身听上的旧歌已保留'),
                children: [
                  for (final playlist in failedPlaylists)
                    ListTile(
                      dense: true,
                      title: Text(syncErrorMessage(playlist)),
                    ).forUi(context),
                ],
              ),
            ],
            if (advice != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(advice, style: theme.textTheme.bodyMedium),
              ),
            SyncFailedSongs(
              songs: songs,
              onRetryTrack: allowRetry
                  ? (track) => Navigator.pop(context, {track.uniqueKey})
                  : null,
            ),
            if (replacements.isNotEmpty && platformName != null)
              SyncAudioReplacements(
                replacements: replacements,
                platformName: platformName!,
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
        if (onReconnect != null)
          ButtonM3E(
            onPressed: onReconnect,
            icon: const Icon(Icons.usb_rounded),
            label: const Text('重新连接'),
          ).forUi(context)
        else if (allowRetry)
          ButtonM3E(
            onPressed: () => Navigator.pop(
              context,
              failedPlaylists.isEmpty
                  ? songs.map((item) => item.track.uniqueKey).toSet()
                  : <String>{},
            ),
            icon: const Icon(Icons.refresh_rounded),
            label: Text(
              songs.isEmpty || failedPlaylists.isNotEmpty ? '重新检查' : '重试未完成歌曲',
            ),
          ).forUi(context),
      ],
    );
  }
}

class SyncFailedSongs extends StatelessWidget {
  const SyncFailedSongs({super.key, required this.songs, this.onRetryTrack});

  final List<({Track track, String reason})> songs;
  final void Function(Track)? onRetryTrack;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final groups = <String, List<({Track track, String reason})>>{};
    for (final item in songs) {
      final reason = syncErrorMessage(item.reason);
      final label = DeviceSyncFailureDialog._message(reason);
      (groups[label] ??= []).add((track: item.track, reason: reason));
    }
    return Column(
      children: [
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
                  for (final reason
                      in group.value.map((item) => item.reason).toSet())
                    if (reason != group.key)
                      Padding(
                        padding: const EdgeInsets.all(14),
                        child: SelectableText(
                          reason,
                          style: theme.textTheme.bodySmall,
                        ),
                      ),
                  for (final (:track, reason: _) in group.value)
                    ListTile(
                      dense: true,
                      leading: const Icon(Icons.music_note_outlined),
                      title: Text(track.title),
                      subtitle: track.artists.isEmpty
                          ? null
                          : Text(track.artistDisplay),
                      trailing: onRetryTrack != null
                          ? IconButton(
                              tooltip: '重试这首歌',
                              icon: const Icon(Icons.refresh_rounded),
                              onPressed: () => onRetryTrack!(track),
                            ).forUi(context)
                          : null,
                    ).forUi(context),
                ],
              ),
            ).forUi(context),
          ),
      ],
    );
  }
}
