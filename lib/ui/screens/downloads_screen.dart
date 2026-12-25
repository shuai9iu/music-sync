import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:m3e_collection/m3e_collection.dart';

import '../../app/app_state.dart';
import '../../core/models/download_task.dart';
import '../../core/services/download_manager.dart';
import '../../core/services/platform_storage_service.dart';
import '../../core/utils/file_utils.dart';

class DownloadsScreen extends StatefulWidget {
  const DownloadsScreen({super.key, required this.appState});

  final AppState appState;

  @override
  State<DownloadsScreen> createState() => _DownloadsScreenState();
}

class _DownloadsScreenState extends State<DownloadsScreen> {
  bool _selectionMode = false;
  final Set<String> _selectedIds = <String>{};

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

  void _toggleSelection(String id) {
    setState(() {
      if (_selectedIds.contains(id)) {
        _selectedIds.remove(id);
      } else {
        _selectedIds.add(id);
      }
    });
  }

  void _exitSelection() {
    setState(() {
      _selectionMode = false;
      _selectedIds.clear();
    });
  }

  Future<void> _batchStart(DownloadManager dm, List<DownloadTask> tasks) async {
    for (final t in tasks) {
      if (!_selectedIds.contains(t.id)) continue;
      if (t.status == DownloadStatus.paused ||
          t.status == DownloadStatus.failed) {
        dm.retry(t.id);
      }
    }
    _exitSelection();
  }

  void _batchPause(DownloadManager dm, List<DownloadTask> tasks) {
    for (final t in tasks) {
      if (!_selectedIds.contains(t.id)) continue;
      if (t.isActive) {
        dm.pauseOrCancel(t.id);
      }
    }
    _exitSelection();
  }

  Future<void> _batchCancel(
    DownloadManager dm,
    List<DownloadTask> tasks,
  ) async {
    final ids = tasks
        .where((t) => _selectedIds.contains(t.id) && t.isActive)
        .map((t) => t.id)
        .toList();
    for (final id in ids) {
      await dm.removeTask(id, deleteFile: false);
    }
    _exitSelection();
  }

  Future<void> _batchDelete(
    BuildContext context,
    DownloadManager dm,
    List<DownloadTask> tasks,
  ) async {
    final selected = tasks.where((t) => _selectedIds.contains(t.id)).toList();
    if (selected.isEmpty) return;

    final hasFiles = selected.any(
      (t) => t.outputPath != null && t.outputPath!.isNotEmpty,
    );

    bool? deleteFiles = false;
    if (hasFiles) {
      final action = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('删除选中的 ${selected.length} 项'),
          content: const Text('是否同时删除已下载到本地的音频文件？'),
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
      if (action == null) return;
      deleteFiles = action == 'file';
    }

    for (final t in selected) {
      await dm.removeTask(t.id, deleteFile: deleteFiles);
    }
    _exitSelection();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.appState.downloadManager,
    builder: (context, _) => _buildDownloads(context),
  );

  Widget _buildDownloads(BuildContext context) {
    final dm = widget.appState.downloadManager;
    final tasks = List<DownloadTask>.from(
      dm.tasks,
    )..sort((a, b) => _statusOrder(a.status).compareTo(_statusOrder(b.status)));
    final validIds = tasks.map((t) => t.id).toSet();
    _selectedIds.removeWhere((id) => !validIds.contains(id));

    final totalSpeed = tasks
        .where((t) => t.status == DownloadStatus.downloading)
        .fold<double>(0, (sum, t) => sum + t.speedBytesPerSec);
    final scheme = Theme.of(context).colorScheme;
    final allSelected = tasks.isNotEmpty && _selectedIds.length == tasks.length;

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
                      _selectionMode
                          ? '已选 ${_selectedIds.length}/${tasks.length}'
                          : '共 ${tasks.length} 项',
                      style: TextStyle(color: scheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
              if (tasks.isNotEmpty) ...[
                if (_selectionMode)
                  ButtonM3E(
                    style: ButtonM3EStyle.tonal,
                    size: ButtonM3ESize.xs,
                    toggleable: true,
                    selected: allSelected,
                    onPressed: null,
                    onSelectedChange: (selectAll) {
                      setState(() {
                        if (selectAll) {
                          _selectedIds
                            ..clear()
                            ..addAll(validIds);
                        } else {
                          _selectedIds.clear();
                        }
                      });
                    },
                    icon: Icon(
                      allSelected
                          ? Icons.deselect_rounded
                          : Icons.select_all_rounded,
                      size: 18,
                    ),
                    label: Text(allSelected ? '取消全选' : '全选'),
                  ),
                TextButton.icon(
                  onPressed: () {
                    setState(() {
                      if (_selectionMode) {
                        _selectionMode = false;
                        _selectedIds.clear();
                      } else {
                        _selectionMode = true;
                      }
                    });
                  },
                  icon: Icon(
                    _selectionMode
                        ? Icons.close_rounded
                        : Icons.checklist_rounded,
                    size: 18,
                  ),
                  label: Text(_selectionMode ? '退出多选' : '多选'),
                ),
              ],
              if (!_selectionMode)
                TextButton.icon(
                  onPressed: tasks.isEmpty ? null : dm.clearFinished,
                  icon: const Icon(Icons.cleaning_services_rounded, size: 18),
                  label: const Text('清理已完成'),
                ),
            ],
          ),
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
          child: (_selectionMode && _selectedIds.isNotEmpty)
              ? Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: Card(
                    color: scheme.secondaryContainer.withValues(alpha: 0.65),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        children: [
                          FilledButton.tonalIcon(
                            onPressed: () => _batchStart(dm, tasks),
                            icon: const Icon(
                              Icons.play_arrow_rounded,
                              size: 18,
                            ),
                            label: const Text('开始'),
                          ),
                          FilledButton.tonalIcon(
                            onPressed: () => _batchPause(dm, tasks),
                            icon: const Icon(Icons.pause_rounded, size: 18),
                            label: const Text('暂停'),
                          ),
                          FilledButton.tonalIcon(
                            onPressed: () => _batchCancel(dm, tasks),
                            icon: const Icon(Icons.cancel_outlined, size: 18),
                            label: const Text('取消'),
                          ),
                          FilledButton.icon(
                            style: FilledButton.styleFrom(
                              backgroundColor: scheme.errorContainer,
                              foregroundColor: scheme.onErrorContainer,
                            ),
                            onPressed: () => _batchDelete(context, dm, tasks),
                            icon: const Icon(
                              Icons.delete_outline_rounded,
                              size: 18,
                            ),
                            label: const Text('删除'),
                          ),
                        ],
                      ),
                    ),
                  ),
                )
              : const SizedBox.shrink(),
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
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 4,
                  ),
                  itemCount: tasks.length,
                  itemBuilder: (context, index) {
                    final task = tasks[index];
                    final selected = _selectedIds.contains(task.id);
                    return Card(
                      margin: const EdgeInsets.only(bottom: 10),
                      color: selected
                          ? scheme.primaryContainer.withValues(alpha: 0.45)
                          : null,
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        onLongPress: () {
                          setState(() {
                            _selectionMode = true;
                            _selectedIds.add(task.id);
                          });
                        },
                        onTap: _selectionMode
                            ? () => _toggleSelection(task.id)
                            : null,
                        child: Padding(
                          padding: const EdgeInsets.all(14),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  if (_selectionMode) ...[
                                    Checkbox(
                                      value: selected,
                                      onChanged: (_) =>
                                          _toggleSelection(task.id),
                                    ),
                                    const SizedBox(width: 4),
                                  ],
                                  Expanded(
                                    child: Text(
                                      '${task.track.title} - ${task.track.artistDisplay}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  _statusChip(scheme, task),
                                ],
                              ),
                              const SizedBox(height: 8),
                              if (!task.isActive &&
                                  task.metadataIssue != null &&
                                  task.outputPath != null)
                                Align(
                                  alignment: AlignmentDirectional.centerStart,
                                  child: TextButton.icon(
                                    onPressed: task.repairingMetadata
                                        ? null
                                        : () => dm.retryMetadata(task),
                                    icon: const Icon(
                                      Icons.auto_fix_high_rounded,
                                      size: 18,
                                    ),
                                    label: Text(
                                      task.repairingMetadata
                                          ? '正在补全信息…'
                                          : '${task.metadataIssue} · 重试补全',
                                    ),
                                  ),
                                ),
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
                                        color:
                                            task.status == DownloadStatus.failed
                                            ? scheme.error
                                            : scheme.onSurfaceVariant,
                                        fontSize: 12,
                                      ),
                                    ),
                                  ),
                                  if (!_selectionMode) ...[
                                    if (task.isActive)
                                      IconButton(
                                        onPressed: () =>
                                            dm.pauseOrCancel(task.id),
                                        icon: const Icon(Icons.pause_rounded),
                                        tooltip: '暂停',
                                      )
                                    else ...[
                                      if (task.status ==
                                              DownloadStatus.failed ||
                                          task.status == DownloadStatus.paused)
                                        IconButton(
                                          onPressed: () => dm.retry(task.id),
                                          icon: const Icon(
                                            Icons.refresh_rounded,
                                          ),
                                          tooltip: '重试',
                                        ),
                                      if (task.outputPath != null &&
                                          task.outputPath!.isNotEmpty) ...[
                                        IconButton(
                                          onPressed: () async {
                                            final ok =
                                                await PlatformStorageService.openLocalFile(
                                                  task.outputPath!,
                                                );
                                            if (!ok && context.mounted) {
                                              ScaffoldMessenger.of(context)
                                                  .showSnackBar(
                                                    const SnackBar(
                                                      content: Text(
                                                        '无法打开该文件，可能已被移动或删除',
                                                      ),
                                                    ),
                                                  );
                                            }
                                          },
                                          icon: const Icon(
                                            Icons.open_in_new_rounded,
                                          ),
                                          tooltip: '打开方式',
                                        ),
                                        if (!kIsWeb && !Platform.isAndroid)
                                          IconButton(
                                            onPressed: () =>
                                                PlatformStorageService.openContainingFolder(
                                                  task.outputPath!,
                                                ),
                                            icon: const Icon(
                                              Icons.folder_open_rounded,
                                            ),
                                            tooltip: '打开所在目录',
                                          ),
                                      ],
                                      IconButton(
                                        onPressed: () => _confirmDeleteTask(
                                          context,
                                          dm,
                                          task,
                                        ),
                                        icon: const Icon(
                                          Icons.delete_outline_rounded,
                                        ),
                                        tooltip: '删除',
                                      ),
                                    ],
                                  ],
                                ],
                              ),
                            ],
                          ),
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
        content: Text('要如何处理「${task.track.title}」？'),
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
      DownloadStatus.processing => '校验中',
      DownloadStatus.completed =>
        '${task.actualQuality?.shortLabel ?? ''} 完成'.trim(),
      DownloadStatus.skipped => '已存在',
      DownloadStatus.failed => '失败',
      DownloadStatus.paused => '已暂停',
    };
    final bg = switch (task.status) {
      DownloadStatus.failed => scheme.errorContainer,
      DownloadStatus.completed ||
      DownloadStatus.skipped => scheme.primaryContainer,
      _ => scheme.secondaryContainer,
    };
    return Chip(
      label: Text(label, style: const TextStyle(fontSize: 11)),
      backgroundColor: bg,
      side: BorderSide.none,
      visualDensity: VisualDensity.compact,
    );
  }

  String _subtitleText(DownloadTask task) {
    final details = switch (task.status) {
      DownloadStatus.queued => '等待空闲线程...',
      DownloadStatus.resolving =>
        task.searchingOtherSources ? '正在查找其他平台的同一版本' : '正在获取下载音源…',
      DownloadStatus.downloading =>
        '${formatBytes(task.receivedBytes)} / ${task.totalBytes > 0 ? formatBytes(task.totalBytes) : "?"} · ${formatBytes(task.speedBytesPerSec.round())}/s',
      DownloadStatus.processing => '正在核对音频并补全歌曲信息…',
      DownloadStatus.completed => task.outputPath ?? '下载完成',
      DownloadStatus.skipped => task.errorMessage ?? '已跳过',
      DownloadStatus.failed => task.errorMessage ?? '下载失败',
      DownloadStatus.paused => '已暂停',
    };
    final source = task.audioSourcePlatformId;
    if (source == null ||
        source == task.track.platformId ||
        task.status == DownloadStatus.resolving)
      return details;
    final label = widget.appState.registry.byId(source)?.displayName ?? source;
    return '音源：$label · $details';
  }
}
