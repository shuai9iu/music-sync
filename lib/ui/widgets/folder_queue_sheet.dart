import 'package:flutter/material.dart';

import '../../app/ui_style.dart';
import '../../core/services/device_sync_batch.dart';
import 'adaptive_controls.dart';
import 'device_dialog.dart';

Future<void> showFolderQueue(
  BuildContext context,
  FolderQueue queue,
  Future<void> Function(DeviceSyncSelection) retry,
) {
  final miuix = AppUi.isMiuix(context);
  Widget jobs(
    BuildContext context,
    ScrollController? scroll,
  ) => ListenableBuilder(
    listenable: queue,
    builder: (context, _) => ListView(
      controller: scroll,
      shrinkWrap: miuix,
      padding: miuix
          ? EdgeInsets.zero
          : const EdgeInsets.fromLTRB(16, 0, 16, 32),
      children: [
        if (!miuix)
          ListTile(
            leading: const Icon(Icons.queue_music_rounded),
            title: Text('同步任务', style: Theme.of(context).textTheme.titleLarge),
            trailing: IconButton(
              tooltip: '关闭',
              icon: const Icon(Icons.close_rounded),
              onPressed: () => Navigator.pop(context),
            ),
          ),
        for (final (index, item) in queue.items.indexed) ...[
          Card(
            margin: EdgeInsets.zero,
            elevation: 0,
            color: miuix
                ? null
                : Theme.of(context).colorScheme.surfaceContainerHigh,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(18),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ListTile(
                  title: Text(
                    item.selection.document.data['name']?.toString() ??
                        item.selection.folder.relativePath,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    [
                      item.error ??
                          (item.state == FolderJobState.done
                              ? item.result?.stage
                              : null) ??
                          item.state.label,
                      if ((item.result?.audioReplacements.length ?? 0) > 0)
                        '已换音源 ${item.result!.audioReplacements.length} 首',
                    ].join(' · '),
                  ),
                  leading: Icon(switch (item.state) {
                    FolderJobState.done => Icons.check_circle_outline_rounded,
                    FolderJobState.failed => Icons.error_outline_rounded,
                    FolderJobState.paused => Icons.pause_circle_outline_rounded,
                    FolderJobState.stopped => Icons.stop_circle_outlined,
                    FolderJobState.queued => Icons.schedule_rounded,
                    _ => Icons.sync_rounded,
                  }),
                ).forUi(context),
                Wrap(
                  alignment: WrapAlignment.end,
                  children: [
                    if (queue.running &&
                        item.state == FolderJobState.queued) ...[
                      IconButton(
                        tooltip: '上移',
                        onPressed: index == 0
                            ? null
                            : () => queue.move(item, -1),
                        icon: const Icon(Icons.arrow_upward_rounded),
                      ).forUi(context),
                      IconButton(
                        tooltip: '下移',
                        onPressed: index == queue.items.length - 1
                            ? null
                            : () => queue.move(item, 1),
                        icon: const Icon(Icons.arrow_downward_rounded),
                      ).forUi(context),
                    ],
                    if (item.state == FolderJobState.failed ||
                        item.state == FolderJobState.stopped ||
                        item.state == FolderJobState.paused)
                      IconButton(
                        tooltip: item.state == FolderJobState.paused
                            ? '继续'
                            : '重试',
                        icon: Icon(
                          item.state == FolderJobState.paused
                              ? Icons.play_arrow_rounded
                              : Icons.refresh_rounded,
                        ),
                        onPressed: () {
                          if (queue.running) {
                            queue.setStateFor(item, FolderJobState.queued);
                          } else {
                            Navigator.pop(context);
                            retry(item.selection);
                          }
                        },
                      ).forUi(context)
                    else if (queue.running && item.state != FolderJobState.done)
                      IconButton(
                        tooltip: '暂停',
                        onPressed: () =>
                            queue.setStateFor(item, FolderJobState.paused),
                        icon: const Icon(Icons.pause_rounded),
                      ).forUi(context),
                    if (queue.running &&
                        item.state != FolderJobState.done &&
                        item.state != FolderJobState.stopped)
                      IconButton(
                        tooltip: '停止任务',
                        onPressed: () =>
                            queue.setStateFor(item, FolderJobState.stopped),
                        icon: const Icon(Icons.stop_rounded),
                      ).forUi(context),
                  ],
                ),
              ],
            ),
          ).forUi(context),
          const SizedBox(height: 6),
        ],
      ],
    ),
  );

  if (miuix) {
    return showDeviceList(
      context: context,
      title: '同步任务',
      icon: Icons.queue_music_rounded,
      content: jobs,
      actions: (ctx) => [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('关闭'),
        ),
      ],
    );
  }
  return showModalBottomSheet<void>(
    context: context,
    useSafeArea: true,
    isScrollControlled: true,
    showDragHandle: true,
    constraints: const BoxConstraints(maxWidth: 640),
    builder: (context) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: .55,
      minChildSize: .3,
      maxChildSize: .9,
      builder: jobs,
    ),
  );
}
