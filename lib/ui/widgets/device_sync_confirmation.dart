import 'package:flutter/material.dart';
import 'package:m3e_collection/m3e_collection.dart';

import '../../core/services/device_manifest.dart';
import '../../core/services/device_sync_service.dart';
import 'adaptive_controls.dart';
import 'ui_dialog.dart';

const syncedCelebrationTitle = '🎉 恭喜！当前 MP3 是 Free 的!!';

class SyncCelebrationIcon extends StatelessWidget {
  const SyncCelebrationIcon({super.key});

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(begin: 0.65, end: 1),
    duration: MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 420),
    curve: Curves.easeOutBack,
    builder: (_, scale, child) => Transform.scale(scale: scale, child: child),
    child: Icon(
      Icons.celebration_rounded,
      color: Theme.of(context).colorScheme.primary,
    ),
  );
}

class DeviceSyncConfirmation extends StatelessWidget {
  const DeviceSyncConfirmation({
    super.key,
    required this.plan,
    required this.document,
    this.playlistRecordsUpdated = false,
  });

  final SyncPlan plan;
  final DeviceManifest document;
  final bool playlistRecordsUpdated;

  bool get _needsUpgrade =>
      document.data.isNotEmpty && document.schema < DeviceManifest.version;

  bool get _hasPlaylistChanges => !plan.hasCurrentPlaylistOrder(document);

  bool get _alreadyUpToDate =>
      plan.canFinishAtCheck(document) &&
      (playlistRecordsUpdated ||
          (!_hasPlaylistChanges &&
              document.data['ownership_verified'] == true));

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final upToDate = _alreadyUpToDate;
    return UiDialog(
      icon: upToDate
          ? const SyncCelebrationIcon()
          : const Icon(Icons.sync_rounded),
      title: Text(
        upToDate
            ? syncedCelebrationTitle
            : plan.isPartialSelection
            ? '重试未完成歌曲'
            : '同步到 ${plan.target.name}',
      ),
      scrollable: true,
      content: SizedBox(
        width: 400,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (upToDate) ...[
              Text(
                '歌单全部 ${plan.uniqueTracks.length} 首歌曲都已整整齐齐躺在「${plan.target.name}」里了，1 首也不用补！',
              ),
              const SizedBox(height: 12),
            ],
            if (!upToDate && plan.hasAllAudio) ...[
              Row(
                children: [
                  const SyncCelebrationIcon(),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      syncedCelebrationTitle,
                      style: theme.textTheme.titleSmall,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              const Text('歌曲都已经在随身听上，可以继续处理下列同步事项。'),
              const SizedBox(height: 12),
            ],
            DecoratedBox(
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(20),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 9,
                ),
                child: Column(
                  children: [
                    _SyncInfoRow(
                      Icons.queue_music_rounded,
                      plan.isPartialSelection ? '本次歌曲' : '歌单歌曲',
                      '${plan.uniqueTracks.length} 首',
                    ),
                    _SyncInfoRow(
                      Icons.check_circle_outline_rounded,
                      '设备上已有',
                      '${plan.alreadySyncedCount} 首',
                    ),
                    _SyncInfoRow(
                      Icons.download_rounded,
                      '要传到设备',
                      '${plan.needTransferCount} 首',
                    ),
                    if (plan.missingMetadataTracks.isNotEmpty)
                      _SyncInfoRow(
                        Icons.auto_fix_high_rounded,
                        '要补充歌曲信息',
                        '${plan.missingMetadataTracks.length} 首',
                      ),
                    if (plan.lyricTracks.isNotEmpty)
                      _SyncInfoRow(
                        Icons.lyrics_outlined,
                        '查找 LRC 歌词',
                        '${plan.lyricTracks.length} 首',
                      ),
                  ],
                ),
              ),
            ),
            if (upToDate && playlistRecordsUpdated)
              const _SyncNotice(Icons.playlist_play_rounded, '歌单顺序已更新。'),
            if (!upToDate) ...[
              const SizedBox(height: 12),
              if (plan.needTransferCount > 0)
                Text(
                  '歌曲格式：${plan.target.format.label}',
                  style: theme.textTheme.bodySmall,
                ),
              if (plan.renamedTracks.isNotEmpty)
                _SyncNotice(
                  Icons.drive_file_rename_outline_rounded,
                  '已识别 ${plan.renamedTracks.length} 首改名歌曲，同步时自动关联。',
                ),
              if (plan.recoveredTracks.isNotEmpty)
                _SyncNotice(
                  Icons.restore_rounded,
                  '已找回 ${plan.recoveredTracks.length} 首上次传完的歌曲，本次直接接上。',
                ),
              if (plan.manifestWasCorrupted)
                _SyncNotice(
                  Icons.healing_outlined,
                  '同步记录部分损坏，已找回 ${plan.manifestRecoveredCount} 条曲目记录。本次同步会修复记录并保留已有歌曲。',
                ),
              if (_needsUpgrade)
                const _SyncNotice(
                  Icons.system_update_alt_rounded,
                  '本次同步会更新旧版同步记录并保留原文件。更新后建议使用新版应用同步。',
                ),
              if (plan.failedPlaylists.isNotEmpty) ...[
                const _SyncNotice(
                  Icons.warning_amber_rounded,
                  '部分歌单无法完整读取。正常歌曲可以继续同步，本次保留设备里的旧歌。',
                ),
                for (final failure in plan.failedPlaylists)
                  Padding(
                    padding: const EdgeInsets.only(top: 4, left: 28),
                    child: Text(failure, style: theme.textTheme.bodySmall),
                  ),
              ],
              if (plan.orphanedLyrics.isNotEmpty)
                _SyncNotice(Icons.lyrics_outlined, '会清理已找不到对应歌曲的 LRC 歌词。'),
              if (plan.orphanedTracks.isNotEmpty)
                _SyncNotice(
                  Icons.delete_outline_rounded,
                  plan.requiresDeletionConfirmation
                      ? '有 ${plan.orphanedTracks.length} 首歌曲已移出歌单，是否清理还需单独确认。'
                      : '新增歌曲成功写入后，将清理 ${plan.orphanedTracks.length} 首已移出歌单的歌曲。',
                ),
              if (plan.needTransferCount == 0 &&
                  plan.lyricTracks.isEmpty &&
                  plan.missingMetadataTracks.isEmpty &&
                  plan.orphanedTracks.isEmpty &&
                  (_hasPlaylistChanges ||
                      _needsUpgrade ||
                      plan.manifestWasCorrupted ||
                      plan.renamedTracks.isNotEmpty ||
                      plan.recoveredTracks.isNotEmpty))
                const _SyncNotice(
                  Icons.description_outlined,
                  '本次无需传歌，只更新设备里的同步记录。',
                ),
            ],
          ],
        ),
      ),
      actions: [
        if (!upToDate)
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
        ButtonM3E(
          onPressed: () => Navigator.pop(context, !upToDate),
          icon: Icon(upToDate ? Icons.check_rounded : Icons.sync_rounded),
          label: Text(upToDate ? '太棒了' : '开始同步'),
        ).forUi(context),
      ],
    );
  }
}

class _SyncInfoRow extends StatelessWidget {
  const _SyncInfoRow(this.icon, this.label, this.value);
  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 5),
    child: Row(
      children: [
        Icon(icon, size: 18, color: Theme.of(context).colorScheme.primary),
        const SizedBox(width: 8),
        Expanded(child: Text(label)),
        const SizedBox(width: 8),
        Text(value, style: Theme.of(context).textTheme.titleSmall),
      ],
    ),
  );
}

class _SyncNotice extends StatelessWidget {
  const _SyncNotice(this.icon, this.message);
  final IconData icon;
  final String message;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 10),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 18, color: Theme.of(context).colorScheme.primary),
        const SizedBox(width: 10),
        Expanded(child: Text(message)),
      ],
    ),
  );
}
