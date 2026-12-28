import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../../app/app_state.dart';
import '../../core/services/update_service.dart';
import '../../core/utils/file_utils.dart';
import 'adaptive_controls.dart';
import 'ui_dialog.dart';

Future<void> showUpdateDownloadDialog(
  BuildContext context, {
  required AppState appState,
  required ReleaseInfo release,
}) {
  final current = appState.updateDownload;
  final sameVersion = current?.release.version == release.version;
  final readyFileMissing =
      current?.status == UpdateDownloadStatus.ready &&
      (current?.filePath == null || !File(current!.filePath!).existsSync());
  final shouldStart =
      !sameVersion ||
      readyFileMissing ||
      (!current!.isActive && current.status != UpdateDownloadStatus.ready);
  if (shouldStart) {
    unawaited(appState.downloadUpdate(release));
  }
  return showUiDialog<void>(
    context: context,
    builder: (_) => _UpdateDownloadDialog(appState: appState, release: release),
  );
}

class _UpdateDownloadDialog extends StatelessWidget {
  const _UpdateDownloadDialog({required this.appState, required this.release});

  final AppState appState;
  final ReleaseInfo release;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: appState,
      builder: (context, _) {
        final state =
            appState.updateDownload?.release.version == release.version
            ? appState.updateDownload
            : null;
        final status = state?.status;
        final active =
            status == UpdateDownloadStatus.downloading ||
            status == UpdateDownloadStatus.verifying;
        final scheme = Theme.of(context).colorScheme;

        return UiDialog(
          icon: const Icon(Icons.system_update_rounded),
          title: Text('更新到 ${release.tagName}'),
          content: SizedBox(
            width: 440,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '当前版本：v${UpdateService.currentVersion}',
                  style: TextStyle(
                    color: scheme.onSurfaceVariant,
                    fontSize: 13,
                  ),
                ),
                const SizedBox(height: 16),
                if (active) ...[
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          state?.stage ?? '正在准备下载更新',
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                      if (state?.progress != null)
                        Text('${(state!.progress! * 100).round()}%'),
                    ],
                  ),
                  const SizedBox(height: 10),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(999),
                    child: LinearProgressIndicator(value: state?.progress)
                        .forUi(context),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    _progressDetail(state),
                    style: TextStyle(
                      color: scheme.onSurfaceVariant,
                      fontSize: 12.5,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '应用内下载，直连过慢会自动切换 GitHub 镜像。可以关闭窗口在后台继续。',
                    style: TextStyle(
                      color: scheme.onSurfaceVariant,
                      fontSize: 12,
                    ),
                  ),
                ] else if (status == UpdateDownloadStatus.ready) ...[
                  Row(
                    children: [
                      Icon(
                        Icons.verified_rounded,
                        color: scheme.primary,
                        size: 22,
                      ),
                      const SizedBox(width: 8),
                      const Expanded(
                        child: Text(
                          '更新包已下载并校验完成',
                          style: TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Text(
                    _sourceLabel(state),
                    style: TextStyle(
                      color: scheme.onSurfaceVariant,
                      fontSize: 12.5,
                    ),
                  ),
                  if (!Platform.isAndroid && state?.filePath != null) ...[
                    const SizedBox(height: 10),
                    SelectableText(
                      state!.filePath!,
                      maxLines: 2,
                      style: TextStyle(
                        color: scheme.onSurfaceVariant,
                        fontSize: 12,
                      ),
                    ),
                  ],
                  const SizedBox(height: 10),
                  Text(
                    Platform.isAndroid
                        ? '点击“安装更新”后，按系统提示完成安装。'
                        : '点击“打开文件夹”即可查看已下载的更新包。',
                    style: const TextStyle(fontSize: 13, height: 1.4),
                  ),
                ] else if (status == UpdateDownloadStatus.failed ||
                    status == UpdateDownloadStatus.cancelled) ...[
                  Row(
                    children: [
                      Icon(
                        status == UpdateDownloadStatus.failed
                            ? Icons.error_outline_rounded
                            : Icons.cancel_outlined,
                        color: status == UpdateDownloadStatus.failed
                            ? scheme.error
                            : scheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          state?.errorMessage ?? state?.stage ?? '更新下载未完成',
                          style: TextStyle(
                            color: status == UpdateDownloadStatus.failed
                                ? scheme.error
                                : scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Text(
                    '已下载的部分会保留，重试时会继续断点下载。',
                    style: TextStyle(
                      color: scheme.onSurfaceVariant,
                      fontSize: 12,
                    ),
                  ),
                ] else ...[
                  const Text('正在准备下载更新…'),
                ],
              ],
            ),
          ),
          actions: [
            if (active) ...[
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('后台下载'),
              ),
              TextButton(
                onPressed: () {
                  appState.cancelUpdateDownload();
                  Navigator.of(context).pop();
                },
                child: const Text('取消下载'),
              ),
            ] else if (status == UpdateDownloadStatus.ready) ...[
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('稍后'),
              ),
              FilledButton.icon(
                onPressed: () async {
                  final ok = await appState.openUpdatePackage();
                  if (!context.mounted) return;
                  if (ok) {
                    Navigator.of(context).pop();
                  } else {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(
                          Platform.isAndroid ? '无法启动系统安装器' : '无法打开更新包所在文件夹',
                        ),
                      ),
                    );
                  }
                },
                icon: Icon(
                  Platform.isAndroid
                      ? Icons.install_mobile_rounded
                      : Icons.folder_open_rounded,
                  size: 18,
                ),
                label: Text(Platform.isAndroid ? '安装更新' : '打开文件夹'),
              ).forUi(context, primary: true),
            ] else if (status == UpdateDownloadStatus.failed ||
                status == UpdateDownloadStatus.cancelled) ...[
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('关闭'),
              ),
              FilledButton.icon(
                onPressed: () => unawaited(appState.downloadUpdate(release)),
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('重试'),
              ).forUi(context, primary: true),
            ] else
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('关闭'),
              ),
          ],
        );
      },
    );
  }

  static String _progressDetail(UpdateDownloadState? state) {
    if (state == null) return '';
    final received = formatBytes(state.receivedBytes);
    final total = state.totalBytes > 0 ? formatBytes(state.totalBytes) : '';
    final parts = <String>[total.isEmpty ? received : '$received / $total'];
    if (state.speedBytesPerSecond > 0) {
      parts.add('${formatBytes(state.speedBytesPerSecond.round())}/s');
    }
    parts.add(state.usingMirror ? 'GitHub 镜像' : 'GitHub 直连');
    return parts.join(' · ');
  }

  static String _sourceLabel(UpdateDownloadState? state) {
    if (state == null) return '';
    return state.usingMirror ? '下载来源：GitHub 镜像（gh-proxy）' : '下载来源：GitHub 直连';
  }
}
