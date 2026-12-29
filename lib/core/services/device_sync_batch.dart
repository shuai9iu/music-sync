import 'package:flutter/foundation.dart';

import 'transfer_signal.dart';
import '../models/app_settings.dart';
import '../models/sync_target.dart';
import 'device_manifest.dart';
import 'device_storage.dart';
import 'device_sync_service.dart';

typedef DeviceSyncSelection = ({DeviceFolder folder, DeviceManifest document});

enum FolderJobState {
  queued('等待中'),
  checking('正在检查'),
  running('正在同步'),
  paused('已暂停'),
  stopped('已停止'),
  failed('未完成'),
  done('已完成');

  const FolderJobState(this.label);
  final String label;
}

class FolderQueue extends ChangeNotifier {
  FolderQueue({this.onInterrupt});
  final VoidCallback? onInterrupt;
  final items = <DeviceSyncBatchItem>[];
  final signal = TransferSignal();
  bool running = false;
  bool disconnected = false;
  void changed() {
    signal.notify();
    notifyListeners();
  }

  void move(DeviceSyncBatchItem item, int by) {
    final index = items.indexOf(item);
    final next = index + by;
    if (index < 0 || next < 0 || next >= items.length) return;
    items.removeAt(index);
    items.insert(next, item);
    changed();
  }

  void setStateFor(DeviceSyncBatchItem item, FolderJobState state) {
    if (!running || !items.contains(item)) return;
    if (item.token != null &&
        state == FolderJobState.queued &&
        !item.token!.isCancelled)
      return;
    if (state == FolderJobState.queued) {
      item.error = null;
      item.result = null;
      item.plan = null;
      item.recheck = true;
    }
    if (item.state == FolderJobState.running &&
        item.token?.isCancelled == false) {
      onInterrupt?.call();
    }
    item.state = state;
    item.token?.cancel();
    changed();
  }
}

class DeviceSyncBatchItem {
  DeviceSyncBatchItem(this.selection);

  final DeviceSyncSelection selection;
  FolderJobState state = FolderJobState.queued;
  SyncCancelToken? token;
  bool recheck = false;
  SyncPlan? plan;
  SyncProgress? result;
  String? error;
}

String syncErrorMessage(Object error) =>
    userFacingDeviceError(error)
        .replaceFirst('Bad state: ', '')
        .replaceAll(RegExp(r'https?://[^\s]+'), '[链接]');

Future<List<DeviceSyncBatchItem>> syncDeviceFolders({
  required DeviceSyncService service,
  required List<DeviceSyncSelection> selections,
  required AppSettings settings,
  required SyncCancelToken token,
  required bool planOnly,
  FolderQueue? queue,
  required void Function(SyncProgress) onProgress,
}) async {
  final controller = queue ?? FolderQueue();
  final items = selections.map(DeviceSyncBatchItem.new).toList();
  controller.items
    ..clear()
    ..addAll(items);
  controller.running = true;
  controller.disconnected = false;
  controller.changed();
  final initialItem = items.firstOrNull;
  token.whenCancelled.then((_) {
    if (!controller.running || !controller.items.contains(initialItem)) return;
    for (final item in items) {
      item.token?.cancel();
    }
    controller.signal.notify();
  });
  final timer = Stopwatch()..start();
  service.onLog?.call('batch.started', {
    'folders': items.length,
    'planOnly': planOnly,
  });
  var checked = 0;
  onProgress(
    SyncProgress(
      stage: '正在检查同步文件夹',
      completed: checked,
      total: items.length,
      phase: SyncProgressPhase.checking,
    ),
  );

  Future<void> check(DeviceSyncBatchItem item) async {
    if (item.state != FolderJobState.queued) return;
    final child = item.token = SyncCancelToken();
    item.state = FolderJobState.checking;
    controller.changed();
    final folder = item.selection.folder;
    try {
      token.throwIfCancelled();
      final document = item.recheck
          ? await DeviceManifest.load(folder)
          : item.selection.document;
      child.throwIfCancelled();
      if (item.recheck && !sameFolderRules(item.selection.document, document)) {
        throw StateError('文件夹配置已变化，请刷新后重试');
      }
      final target = service.targetFromManifest(folder.location, document);
      item.plan = await service.buildPlan(
        repoRoot: settings.repositoryDirectory,
        target: target,
        expectedManifest: document,
        storage: folder,
        cancelToken: child,
        allowAutomaticDeletion: false,
      );
    } catch (error) {
      if (!child.isCancelled) {
        item.error = syncErrorMessage(DeviceSyncService.diagnoseFailure(error));
        item.state = FolderJobState.failed;
      }
      if (!child.isCancelled && await deviceUnavailable(folder, error)) {
        controller.disconnected = true;
        token.cancel();
      }
      service.onLog?.call('batch.check_failed', {
        'folder': folder.relativePath,
        'errorType': error.runtimeType.toString(),
      });
    } finally {
      item.token = null;
      if (child.isCancelled) item.plan = null;
      if (item.state == FolderJobState.checking)
        item.state = FolderJobState.queued;
      controller.changed();
      onProgress(
        SyncProgress(
          stage: '正在检查同步文件夹',
          currentItem: folder.relativePath,
          completed: checked < items.length ? ++checked : checked,
          total: items.length,
          phase: SyncProgressPhase.checking,
        ),
      );
    }
  }

  try {
    for (
      var index = 0;
      index < items.length && !token.isCancelled;
      index += 2
    ) {
      await Future.wait(items.skip(index).take(2).map(check));
    }
    if (planOnly) return items;

    while (!token.isCancelled) {
      final item = controller.items
          .where((item) => item.state == FolderJobState.queued)
          .firstOrNull;
      if (item == null) {
        if (!items.any((item) => item.state == FolderJobState.paused)) break;
        onProgress(const SyncProgress(stage: '任务已暂停', completed: 0, total: 0));
        if (!token.isCancelled &&
            items.any((item) => item.state == FolderJobState.paused))
          await controller.signal.next;
        continue;
      }
      if (item.plan == null) {
        await check(item);
        continue;
      }
      final plan = item.plan!;
      final index = controller.items.indexOf(item);
      final child = item.token = SyncCancelToken();
      item.state = FolderJobState.running;
      controller.changed();
      final folder = item.selection.folder;
      try {
        await folder.beginWrites();
        child.throwIfCancelled();
        item.result = await service.executeSync(
          repoRoot: settings.repositoryDirectory,
          plan: plan,
          storage: folder,
          masterQuality: settings.preferredQuality,
          keepLocalCache: true,
          localDownloadDirectory: settings.downloadDirectory,
          localFilenameTemplate: settings.filenameTemplate,
          allowAutomaticDeletion: false,
          cancelToken: child,
          onProgress: (progress) => onProgress(
            SyncProgress(
              stage:
                  '${index + 1}/${items.length} · ${plan.target.name} · ${progress.stage}',
              currentItem: progress.currentItem,
              completed: progress.completed,
              total: progress.total,
              copiedCount: progress.copiedCount,
              skippedCount: progress.skippedCount,
              failedCount: progress.failedCount,
              metadataUpdatedCount: progress.metadataUpdatedCount,
              metadataPendingCount: progress.metadataPendingCount,
              availableBytes: progress.availableBytes,
              etaSeconds: progress.etaSeconds,
              lyricsWrittenCount: progress.lyricsWrittenCount,
              itemProgress: progress.itemProgress,
              downloadBytesPerSecond: progress.downloadBytesPerSecond,
              transferBytesPerSecond: progress.transferBytesPerSecond,
            ),
          ),
        );
      } catch (error) {
        if (!child.isCancelled) {
          item.error = syncErrorMessage(
            DeviceSyncService.diagnoseFailure(error),
          );
          item.state = FolderJobState.failed;
        }
        service.onLog?.call('batch.write_failed', {
          'folder': folder.relativePath,
          'errorType': error.runtimeType.toString(),
        });
        if (!child.isCancelled && await deviceUnavailable(folder, error)) {
          controller.disconnected = true;
        }
        if (error is DeviceVerificationException || controller.disconnected) {
          token.cancel();
        }
      } finally {
        item.token = null;
        if (child.isCancelled) {
          item.plan = null;
        } else if (item.state == FolderJobState.running) {
          final result = item.result;
          item.state =
              result != null &&
                  !result.cancelled &&
                  result.failedCount == 0 &&
                  result.incompletePlaylistCount == 0
              ? FolderJobState.done
              : FolderJobState.failed;
        }
        controller.changed();
      }
    }
    service.onLog?.call('batch.finished', {
      'folders': items.length,
      'elapsedMs': timer.elapsedMilliseconds,
      'cancelled': token.isCancelled,
    });
    return items;
  } finally {
    controller.running = false;
    for (final item in items) {
      if (item.state == FolderJobState.running ||
          item.state == FolderJobState.queued ||
          item.state == FolderJobState.paused) {
        item.state = planOnly && item.plan != null
            ? FolderJobState.done
            : FolderJobState.stopped;
      }
    }
    controller.changed();
  }
}

bool sameFolderRules(DeviceManifest before, DeviceManifest after) {
  if (after.readOnly || after.recovered && !before.recovered) return false;
  if (before.revision == after.revision && before.revision != null) return true;
  final id = before.data['target_id'];
  if (id is! String || id.isEmpty || id != after.data['target_id'])
    return false;
  if (before.data['format'] != after.data['format']) return false;
  if (LrcEncoding.fromId(before.data['lrc_encoding']) !=
      LrcEncoding.fromId(after.data['lrc_encoding'])) {
    return false;
  }
  for (final key in ['download_lyrics', 'delete_orphaned']) {
    if ((before.data[key] == true) != (after.data[key] == true)) return false;
  }
  List<String> bindings(DeviceManifest doc) => [
    for (final row in (doc.data['playlists'] as List? ?? []).whereType<Map>())
      '${row['platformId']}:${row['playlistId']}',
  ];
  final expected = bindings(before);
  return expected.isNotEmpty && listEquals(expected, bindings(after));
}
