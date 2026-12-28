import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:m3e_collection/m3e_collection.dart';

import '../../app/app_state.dart';
import '../../app/ui_style.dart';
import '../../core/models/download_task.dart';
import '../../core/services/download_manager.dart';
import '../../core/services/platform_storage_service.dart';
import '../../core/utils/file_utils.dart';
import '../widgets/adaptive_controls.dart';
import '../widgets/ui_dialog.dart';

enum _DownloadAction { details, openFile, openFolder, repairMetadata, delete }

class DownloadsScreen extends StatefulWidget {
  const DownloadsScreen({super.key, required this.appState});

  final AppState appState;

  @override
  State<DownloadsScreen> createState() => _DownloadsScreenState();
}

class _DownloadsScreenState extends State<DownloadsScreen> {
  static const _resizeDuration = Duration(milliseconds: 210);
  static const _fadeDuration = Duration(milliseconds: 150);
  bool _selectionMode = false;
  final Set<String> _selectedIds = <String>{};

  AnimationStyle _dialogMotion(BuildContext context) =>
      MediaQuery.disableAnimationsOf(context)
      ? AnimationStyle.noAnimation
      : const AnimationStyle(
          duration: _resizeDuration,
          reverseDuration: _fadeDuration,
          curve: Curves.easeOutCubic,
          reverseCurve: Curves.easeInCubic,
        );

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
      final action = await showUiDialog<String>(
        context: context,
        animationStyle: _dialogMotion(context),
        builder: (ctx) => UiDialog(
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
            ).forUi(context),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop('file'),
              child: const Text('连同文件删除'),
            ).forUi(context, primary: true),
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
    final tasks = dm.tasks;
    final indices = {for (var i = 0; i < tasks.length; i++) tasks[i].id: i};
    _selectedIds.removeWhere((id) => !indices.containsKey(id));
    final reduceMotion = MediaQuery.disableAnimationsOf(context);

    final totalSpeed = tasks
        .where((t) => t.status == DownloadStatus.downloading)
        .fold<double>(0, (sum, t) => sum + t.speedBytesPerSec);
    final scheme = Theme.of(context).colorScheme;
    final allSelected = tasks.isNotEmpty && _selectedIds.length == tasks.length;

    return Column(
      children: [
        if (AppUi.isMiuix(context))
          const Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: EdgeInsets.fromLTRB(16, 16, 16, 0),
              child: MiuixPageTitle('下载队列'),
            ),
          ),
        _resizeWithMotion(
          reduceMotion: reduceMotion,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final compact = constraints.maxWidth < 480;
                final count = _selectionMode
                    ? '已选 ${_selectedIds.length}/${tasks.length} 项'
                    : '${tasks.length} 项下载';
                return Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            count,
                            style: Theme.of(context).textTheme.titleSmall,
                          ),
                          if (dm.activeCount > 0)
                            Text(
                              [
                                '进行中 ${dm.activeCount}/${dm.maxConcurrent}',
                                if (totalSpeed > 0)
                                  '${formatBytes(totalSpeed.round())}/s',
                              ].join(' · '),
                              style: Theme.of(context).textTheme.bodySmall
                                  ?.copyWith(color: scheme.onSurfaceVariant),
                            ),
                        ],
                      ),
                    ),
                    if (_selectionMode && tasks.isNotEmpty)
                      _toolbarAction(
                        compact: compact,
                        icon: allSelected
                            ? Icons.deselect_rounded
                            : Icons.select_all_rounded,
                        label: allSelected ? '取消全选' : '全选',
                        onPressed: () => setState(() {
                          _selectedIds.clear();
                          if (!allSelected) _selectedIds.addAll(indices.keys);
                        }),
                      ),
                    if (tasks.isNotEmpty || _selectionMode)
                      _toolbarAction(
                        compact: compact,
                        icon: _selectionMode
                            ? Icons.close_rounded
                            : Icons.checklist_rounded,
                        label: _selectionMode ? '退出多选' : '多选',
                        onPressed: _selectionMode
                            ? _exitSelection
                            : () => setState(() => _selectionMode = true),
                      ),
                    if (!_selectionMode && tasks.any((task) => !task.isActive))
                      _toolbarAction(
                        compact: compact,
                        icon: Icons.cleaning_services_rounded,
                        label: '清理记录',
                        onPressed: dm.clearFinished,
                      ),
                  ],
                );
              },
            ),
          ),
        ),
        _resizeWithMotion(
          reduceMotion: reduceMotion,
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
                          ).forUi(context),
                          FilledButton.tonalIcon(
                            onPressed: () => _batchPause(dm, tasks),
                            icon: const Icon(Icons.pause_rounded, size: 18),
                            label: const Text('暂停'),
                          ).forUi(context),
                          FilledButton.tonalIcon(
                            onPressed: () => _batchCancel(dm, tasks),
                            icon: const Icon(Icons.cancel_outlined, size: 18),
                            label: const Text('取消'),
                          ).forUi(context),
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
                  ).forUi(context),
                )
              : const SizedBox.shrink(),
        ),
        Expanded(
          child: AnimatedSwitcher(
            duration: reduceMotion ? Duration.zero : _fadeDuration,
            layoutBuilder: (current, previous) => Stack(
              fit: StackFit.expand,
              children: [
                for (final child in previous)
                  IgnorePointer(child: ExcludeSemantics(child: child)),
                if (current != null) current,
              ],
            ),
            child: tasks.isEmpty
                ? Center(
                    key: const ValueKey('empty'),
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
                    key: const PageStorageKey('downloadQueue'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 4,
                    ),
                    itemCount: tasks.length,
                    findChildIndexCallback: (key) =>
                        key is ValueKey<String> ? indices[key.value] : null,
                    itemBuilder: (context, index) =>
                        _buildTaskCard(context, dm, tasks[index]),
                  ),
          ),
        ),
      ],
    );
  }

  Widget _resizeWithMotion({
    required bool reduceMotion,
    required Widget child,
    AlignmentGeometry alignment = Alignment.topCenter,
  }) => reduceMotion
      ? child
      : AnimatedSize(
          alignment: alignment,
          duration: _resizeDuration,
          curve: Curves.easeOutCubic,
          child: child,
        );

  Widget _revealTaskControls({
    required bool visible,
    required Duration duration,
    required AlignmentDirectional alignment,
    required Widget child,
  }) {
    return IgnorePointer(
      ignoring: !visible,
      child: ExcludeSemantics(
        excluding: !visible,
        child: ExcludeFocus(
          excluding: !visible,
          child: TweenAnimationBuilder<double>(
            tween: Tween(end: visible ? 1 : 0),
            duration: duration,
            curve: Curves.easeOutCubic,
            child: child,
            builder: (context, value, child) => ClipRect(
              child: Align(
                alignment: alignment,
                widthFactor: value,
                child: Opacity(opacity: value, child: child),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _toolbarAction({
    required bool compact,
    required IconData icon,
    required String label,
    required VoidCallback onPressed,
  }) {
    if (compact) {
      return IconButton(onPressed: onPressed, tooltip: label, icon: Icon(icon));
    }
    return TextButton.icon(
      onPressed: onPressed,
      icon: Icon(icon, size: 18),
      label: Text(label),
    );
  }

  Widget _buildTaskCard(
    BuildContext context,
    DownloadManager dm,
    DownloadTask task,
  ) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final selected = _selectedIds.contains(task.id);
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final resize = reduceMotion ? Duration.zero : _resizeDuration;
    final replacement = _replacementPlatform(task);
    final activity = _taskActivity(task);
    final failed = task.status == DownloadStatus.failed;
    final progress = task.progress;
    final summary = [
      task.track.artistDisplay,
      if (replacement != null) '已换音源 · $replacement',
      if (task.actualQuality case final quality? when !task.isActive)
        quality.shortLabel,
      if (task.repairingMetadata)
        '正在补全歌曲信息…'
      else if (task.metadataIssue != null && !task.isActive)
        '歌曲信息待补全',
    ];

    return KeyedSubtree(
      key: ValueKey(task.id),
      child: _resizeWithMotion(
        reduceMotion: reduceMotion,
        child: Card(
          margin: const EdgeInsets.only(bottom: 8),
          color: selected ? scheme.primaryContainer : null,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onLongPress: () => setState(() {
              _selectionMode = true;
              _selectedIds.add(task.id);
            }),
            onTap: _selectionMode
                ? () => _toggleSelection(task.id)
                : task.isActive
                ? null
                : () => _showTaskDetails(task),
            child: Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 8, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      _revealTaskControls(
                        visible: _selectionMode,
                        duration: resize,
                        alignment: AlignmentDirectional.centerStart,
                        child: Padding(
                          padding: const EdgeInsetsDirectional.only(end: 4),
                          child: Checkbox(
                            value: selected,
                            semanticLabel: '选择 ${task.track.title}',
                            onChanged: (_) => _toggleSelection(task.id),
                          ).forUi(context),
                        ),
                      ),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              task.track.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleSmall,
                            ),
                            const SizedBox(height: 4),
                            Text(
                              summary.join(' · '),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: selected
                                    ? scheme.onPrimaryContainer
                                    : scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      AnimatedSwitcher(
                        duration: reduceMotion ? Duration.zero : _fadeDuration,
                        switchInCurve: Curves.easeOut,
                        switchOutCurve: Curves.easeIn,
                        child: _statusBadge(theme, task.status),
                      ),
                      _revealTaskControls(
                        visible: !_selectionMode,
                        duration: resize,
                        alignment: AlignmentDirectional.centerEnd,
                        child: _resizeWithMotion(
                          reduceMotion: reduceMotion,
                          alignment: AlignmentDirectional.centerEnd,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (task.isActive)
                                IconButton(
                                  tooltip: '暂停',
                                  onPressed: () => dm.pauseOrCancel(task.id),
                                  icon: const Icon(Icons.pause_rounded),
                                )
                              else ...[
                                if (failed ||
                                    task.status == DownloadStatus.paused)
                                  IconButton(
                                    tooltip: '重试',
                                    onPressed: () => dm.retry(task.id),
                                    icon: const Icon(Icons.refresh_rounded),
                                  ),
                                _taskMenu(context, dm, task),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (task.status == DownloadStatus.downloading) ...[
                    const SizedBox(height: 8),
                    Padding(
                      padding: const EdgeInsetsDirectional.only(end: 8),
                      child: reduceMotion || progress == null
                          ? LinearProgressIndicatorM3E(
                              value: reduceMotion ? progress ?? 0 : null,
                              size: LinearProgressM3ESize.s,
                              shape: reduceMotion
                                  ? ProgressM3EShape.flat
                                  : ProgressM3EShape.wavy,
                            ).forUi(context)
                          : TweenAnimationBuilder<double>(
                              tween: Tween(begin: 0, end: progress),
                              duration: const Duration(milliseconds: 240),
                              curve: Curves.easeOut,
                              builder: (context, value, _) =>
                                  LinearProgressIndicatorM3E(
                                    value: value,
                                    size: LinearProgressM3ESize.s,
                                  ).forUi(context),
                            ),
                    ),
                  ],
                  if (activity != null) ...[
                    const SizedBox(height: 6),
                    Padding(
                      padding: const EdgeInsetsDirectional.only(end: 8),
                      child: Text(
                        activity,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: failed
                              ? scheme.error
                              : scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ).forUi(context),
      ),
    );
  }

  Widget _taskMenu(
    BuildContext context,
    DownloadManager dm,
    DownloadTask task,
  ) {
    final path = task.outputPath;
    final hasFile = path != null && path.isNotEmpty;
    final items = [
      (
        action: _DownloadAction.details,
        icon: Icons.info_outline_rounded,
        label: '下载详情',
      ),
      if (hasFile) ...[
        (
          action: _DownloadAction.openFile,
          icon: Icons.open_in_new_rounded,
          label: '打开文件',
        ),
        if (!kIsWeb && !Platform.isAndroid)
          (
            action: _DownloadAction.openFolder,
            icon: Icons.folder_open_rounded,
            label: '打开所在目录',
          ),
        if (task.metadataIssue != null)
          (
            action: _DownloadAction.repairMetadata,
            icon: Icons.auto_fix_high_rounded,
            label: task.repairingMetadata ? '正在补全歌曲信息…' : '补全歌曲信息',
          ),
      ],
      (
        action: _DownloadAction.delete,
        icon: Icons.delete_outline_rounded,
        label: '删除',
      ),
    ];

    return UiActionMenu<_DownloadAction>(
      tooltip: '下载操作',
      items: items,
      animationStyle: _dialogMotion(context),
      position: PopupMenuPosition.under,
      itemEnabled: (action) =>
          action != _DownloadAction.repairMetadata || !task.repairingMetadata,
      onSelected: (action) async {
        switch (action) {
          case _DownloadAction.details:
            await _showTaskDetails(task);
          case _DownloadAction.openFile:
            final ok = await PlatformStorageService.openLocalFile(path!);
            if (!ok && context.mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('无法打开该文件，可能已被移动或删除')),
              );
            }
          case _DownloadAction.openFolder:
            await PlatformStorageService.openContainingFolder(path!);
          case _DownloadAction.repairMetadata:
            await dm.retryMetadata(task);
            if (!context.mounted) return;
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text(task.metadataIssue ?? '已补全歌曲信息')),
            );
          case _DownloadAction.delete:
            await _confirmDeleteTask(context, dm, task);
        }
      },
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
    final action = await showUiDialog<String>(
      context: context,
      animationStyle: _dialogMotion(context),
      builder: (ctx) => UiDialog(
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
          ).forUi(context),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop('file'),
            child: const Text('连同文件删除'),
          ).forUi(context, primary: true),
        ],
      ),
    );
    if (action == 'record') {
      await dm.removeTask(task.id, deleteFile: false);
    } else if (action == 'file') {
      await dm.removeTask(task.id, deleteFile: true);
    }
  }

  String _statusLabel(DownloadStatus status) => switch (status) {
    DownloadStatus.queued => '排队中',
    DownloadStatus.resolving => '找音源',
    DownloadStatus.downloading => '下载中',
    DownloadStatus.processing => '处理中',
    DownloadStatus.completed => '已完成',
    DownloadStatus.skipped => '已存在',
    DownloadStatus.failed => '失败',
    DownloadStatus.paused => '已暂停',
  };

  Widget _statusBadge(ThemeData theme, DownloadStatus status) {
    final scheme = theme.colorScheme;
    final (background, foreground) = switch (status) {
      DownloadStatus.failed => (scheme.errorContainer, scheme.onErrorContainer),
      DownloadStatus.completed || DownloadStatus.downloading => (
        scheme.primaryContainer,
        scheme.onPrimaryContainer,
      ),
      _ => (scheme.secondaryContainer, scheme.onSecondaryContainer),
    };
    return DecoratedBox(
      key: ValueKey(status),
      decoration: ShapeDecoration(
        color: background,
        shape: const StadiumBorder(),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Text(
          _statusLabel(status),
          style: theme.textTheme.labelMedium?.copyWith(color: foreground),
        ),
      ),
    );
  }

  String? _taskActivity(DownloadTask task) => switch (task.status) {
    DownloadStatus.resolving =>
      task.searchingOtherSources ? '正在其他平台找音源…' : null,
    DownloadStatus.downloading => [
      formatBytes(task.receivedBytes) +
          (task.totalBytes > 0 ? ' / ${formatBytes(task.totalBytes)}' : ''),
      if (task.speedBytesPerSec > 0)
        '${formatBytes(task.speedBytesPerSec.round())}/s',
    ].join(' · '),
    DownloadStatus.processing => '正在检查文件和歌曲信息…',
    DownloadStatus.failed => task.errorMessage ?? '下载失败',
    _ => null,
  };

  String _platformName(String id) =>
      widget.appState.registry.byId(id)?.displayName ?? id;

  String? _replacementPlatform(DownloadTask task) {
    final source = task.audioSourcePlatformId;
    if (source == null ||
        source == task.track.platformId ||
        (task.status != DownloadStatus.downloading &&
            task.status != DownloadStatus.processing &&
            task.status != DownloadStatus.completed &&
            task.status != DownloadStatus.skipped)) {
      return null;
    }
    return _platformName(source);
  }

  Future<void> _showTaskDetails(DownloadTask task) {
    final replacement = _replacementPlatform(task);
    final details = [
      (label: '状态', value: _statusLabel(task.status)),
      if (task.errorMessage case final message? when message.isNotEmpty)
        (label: '说明', value: message),
      if (replacement != null) (label: '替换音源', value: replacement),
      if (task.audioSourceVersion case final version? when replacement != null)
        (label: '实际版本', value: version),
      if (task.actualQuality case final quality?)
        (label: '音质', value: quality.shortLabel),
      if (task.metadataIssue case final issue?) (label: '歌曲信息', value: issue),
      if (task.outputPath case final path? when path.isNotEmpty)
        (label: '文件位置', value: path),
      for (final entry in task.fallbackNotes.entries)
        (label: _platformName(entry.key), value: entry.value),
    ];
    return showUiDialog<void>(
      context: context,
      animationStyle: _dialogMotion(context),
      builder: (context) {
        final theme = Theme.of(context);
        return UiDialog(
          icon: const Icon(Icons.download_rounded),
          title: Text(task.track.title),
          scrollable: true,
          content: SelectionArea(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  task.track.artistDisplay,
                  style: theme.textTheme.bodyMedium,
                ),
                for (final detail in details)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(detail.label, style: theme.textTheme.labelLarge),
                        Text(detail.value, style: theme.textTheme.bodyMedium),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('关闭'),
            ),
          ],
        );
      },
    );
  }
}
