import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:m3e_collection/m3e_collection.dart';

import '../../app/app_state.dart';
import '../../core/models/download_task.dart';
import '../../core/services/download_manager.dart';
import '../../core/services/platform_storage_service.dart';
import '../../core/utils/file_utils.dart';

class DownloadsScreen extends StatelessWidget {
  const DownloadsScreen({super.key, required this.appState});

  final AppState appState;

  int _statusOrder(DownloadStatus status) {
    return switch (status) {
      DownloadStatus.downloading => 0,
      DownloadStatus.processing => 1,
      DownloadStatus.resolving => 2,
      DownloadStatus.queued => 3,
      DownloadStatus.paused => 4,
      DownloadStatus.failed => 5,
      DownloadStatus.completed => 6,
      DownloadStatus.skipped => 7,
    };
  }

  @override
  Widget build(BuildContext context) {
    final dm = appState.downloadManager;
    final tasks = List<DownloadTask>.from(dm.tasks)
      ..sort((a, b) => _statusOrder(a.status).compareTo(_statusOrder(b.status)));
    final totalSpeed = tasks
        .where((t) => t.status == DownloadStatus.downloading)
        .fold<double>(0, (sum, t) => sum + t.speedBytesPerSec);
    final scheme = Theme.of(context).colorScheme;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Row(
            children: [
              Expanded(
                child: Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Chip(
                      avatar: const Icon(Icons.bolt_rounded, size: 18),
                      label: Text('并发线程：${dm.activeCount}/${dm.maxConcurrent}'),
                    ),
                    if (totalSpeed > 0 || dm.activeCount > 0)
                      Chip(
                        avatar: Icon(
                          Icons.speed_rounded,
                          size: 18,
                          color: scheme.primary,
                        ),
                        label: Text(
                          '${formatBytes(totalSpeed.round())}/s',
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                    Text(
                      '共 ${tasks.length} 项',
                      style: TextStyle(color: scheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
              TextButton.icon(
                onPressed: tasks.isEmpty ? null : dm.clearFinished,
                icon: const Icon(Icons.cleaning_services_rounded, size: 18),
                label: const Text('清理已完成'),
              ),
            ],
          ),
        ),
        Expanded(
          child: tasks.isEmpty
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.download_done_rounded,
                        size: 56,
                        color: scheme.outline,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        '下载队列为空',
                        style: TextStyle(color: scheme.onSurfaceVariant),
                      ),
                    ],
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                  itemCount: tasks.length,
                  itemBuilder: (context, index) {
                    final task = tasks[index];
                    return Card(
                      margin: const EdgeInsets.only(bottom: 10),
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    '${task.track.title} - ${task.track.artistDisplay}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontWeight: FontWeight.w600),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                _statusChip(scheme, task),
                              ],
                            ),
                            const SizedBox(height: 8),
                            if (task.isActive)
                              LinearProgressIndicatorM3E(
                                value: task.progress,
                                size: LinearProgressM3ESize.s,
                                shape: ProgressM3EShape.wavy,
                              ),
                            const SizedBox(height: 6),
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    _subtitleText(task),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: task.status == DownloadStatus.failed
                                          ? scheme.error
                                          : scheme.onSurfaceVariant,
                                      fontSize: 12,
                                    ),
                                  ),
                                ),
                                if (task.isActive)
                                  IconButton(
                                    onPressed: () => dm.pauseOrCancel(task.id),
                                    icon: const Icon(Icons.pause_rounded),
                                    tooltip: '暂停',
                                  )
                                else ...[
                                  if (task.status == DownloadStatus.failed ||
                                      task.status == DownloadStatus.paused)
                                    IconButton(
                                      onPressed: () => dm.retry(task.id),
                                      icon: const Icon(Icons.refresh_rounded),
                                      tooltip: '重试',
                                    ),
                                  if (task.outputPath != null &&
                                      task.outputPath!.isNotEmpty) ...[
                                    IconButton(
                                      onPressed: () async {
                                        final ok = await PlatformStorageService
                                            .openLocalFile(task.outputPath!);
                                        if (!ok && context.mounted) {
                                          ScaffoldMessenger.of(context)
                                              .showSnackBar(
                                            const SnackBar(
                                              content: Text('无法打开该文件，可能已被移动或删除'),
                                            ),
                                          );
                                        }
                                      },
                                      icon: const Icon(
                                          Icons.open_in_new_rounded),
                                      tooltip: '打开方式',
                                    ),
                                    if (!kIsWeb && !Platform.isAndroid)
                                      IconButton(
                                        onPressed: () => PlatformStorageService
                                            .openContainingFolder(
                                                task.outputPath!),
                                        icon: const Icon(
                                            Icons.folder_open_rounded),
                                        tooltip: '打开所在目录',
                                      ),
                                  ],
                                  IconButton(
                                    onPressed: () =>
                                        _confirmDeleteTask(context, dm, task),
                                    icon: const Icon(
                                        Icons.delete_outline_rounded),
                                    tooltip: '删除',
                                  ),
                                ],
                              ],
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Future<void> _confirmDeleteTask(
    BuildContext context,
    DownloadManager dm,
    DownloadTask task,
  ) async {
    if (task.outputPath == null || task.outputPath!.isEmpty) {
      await dm.removeTask(task.id);
      return;
    }
    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除下载项'),
        content: Text(
          '要如何处理「${task.track.title}」？',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
          OutlinedButton(
            onPressed: () => Navigator.of(ctx).pop('record'),
            child: const Text('仅移除记录'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop('file'),
            child: const Text('连同文件删除'),
          ),
        ],
      ),
    );
    if (action == 'record') {
      await dm.removeTask(task.id, deleteFile: false);
    } else if (action == 'file') {
      await dm.removeTask(task.id, deleteFile: true);
    }
  }

  Widget _statusChip(ColorScheme scheme, DownloadTask task) {
    final label = switch (task.status) {
      DownloadStatus.queued => '排队中',
      DownloadStatus.resolving => '解析中',
      DownloadStatus.downloading =>
        task.actualQuality?.shortLabel ?? task.requestedQuality.shortLabel,
      DownloadStatus.processing => '解密/处理',
      DownloadStatus.completed =>
        '${task.actualQuality?.shortLabel ?? ''} 完成'.trim(),
      DownloadStatus.failed => '失败',
      DownloadStatus.paused => '已暂停',
      DownloadStatus.skipped => '已跳过',
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: task.status == DownloadStatus.failed
            ? scheme.errorContainer
            : scheme.secondaryContainer,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: task.status == DownloadStatus.failed
              ? scheme.onErrorContainer
              : scheme.onSecondaryContainer,
        ),
      ),
    );
  }

  String _subtitleText(DownloadTask task) {
    if (task.status == DownloadStatus.failed) {
      return task.errorMessage ?? '下载失败';
    }
    if (task.status == DownloadStatus.completed || task.status == DownloadStatus.skipped) {
      return task.outputPath ?? task.targetDirectory;
    }
    if (task.status == DownloadStatus.downloading) {
      final recv = formatBytes(task.receivedBytes);
      final total = task.totalBytes > 0 ? formatBytes(task.totalBytes) : '未知';
      final speed = task.speedBytesPerSec > 0
          ? '${formatBytes(task.speedBytesPerSec.round())}/s'
          : '';
      return '$recv / $total ${speed.isNotEmpty ? '· $speed' : ''}';
    }
    return task.targetDirectory;
  }
}
