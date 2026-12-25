import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../core/models/sync_target.dart';
import '../core/services/device_manifest.dart';
import '../core/services/device_storage.dart';
import '../core/services/device_sync_batch.dart';
import 'app_state.dart';

/// Connects the Linux CLI to the running app and its existing account sessions.
class MusicSyncCliServer {
  MusicSyncCliServer._(this._app, this._server, this._lock, this._path) {
    _server.listen((socket) => unawaited(_serve(socket)));
  }

  final AppState _app;
  final ServerSocket _server;
  final RandomAccessFile _lock;
  final String _path;

  static Future<MusicSyncCliServer?> start(
    AppState app, {
    Directory? runtimeDirectory,
  }) async {
    if (!Platform.isLinux) return null;
    final runtime =
        runtimeDirectory?.path ?? Platform.environment['XDG_RUNTIME_DIR'];
    if (runtime == null || !p.isAbsolute(runtime)) return null;
    final status = await Directory(runtime).stat();
    if (status.type != FileSystemEntityType.directory ||
        status.mode & 0x3f != 0) {
      return null;
    }
    final path = p.join(runtime, 'music-sync.sock');
    final lock = await File('$path.lock').open(mode: FileMode.append);
    try {
      await lock.lock();
    } on FileSystemException {
      await lock.close();
      return null;
    }
    try {
      try {
        await File(path).delete();
      } on FileSystemException catch (error) {
        if (error.osError?.errorCode != 2) rethrow;
      }
      final server = await ServerSocket.bind(
        InternetAddress(path, type: InternetAddressType.unix),
        0,
      );
      return MusicSyncCliServer._(app, server, lock, path);
    } catch (_) {
      await lock.close();
      rethrow;
    }
  }

  Future<void> close() async {
    await _server.close();
    try {
      await File(_path).delete();
    } on FileSystemException {
      // The runtime directory may already have been removed at logout.
    } finally {
      await _lock.close();
    }
  }

  Map<String, Object?>? _progress(SyncProgress? progress) => progress == null
      ? null
      : {
          'stage': progress.stage,
          'item': progress.currentItem,
          'completed': progress.completed,
          'total': progress.total,
          'copied': progress.copiedCount,
          'skipped': progress.skippedCount,
          'failed': progress.failedCount,
          'metadataPending': progress.metadataPendingCount,
          'metadataUpdated': progress.metadataUpdatedCount,
          'availableBytes': progress.availableBytes,
          'etaSeconds': progress.etaSeconds,
          'downloadBytesPerSecond': progress.downloadBytesPerSecond,
          'writeBytesPerSecond': progress.transferBytesPerSecond,
        };

  Future<void> _serve(Socket socket) async {
    var connected = true;
    unawaited(
      socket.done.then<void>(
        (_) => connected = false,
        onError: (Object _) => connected = false,
      ),
    );
    void send(Map<String, Object?> message) {
      if (connected) socket.writeln(jsonEncode(message));
    }

    try {
      final line = await socket
          .cast<List<int>>()
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .first
          .timeout(const Duration(seconds: 10));
      final request = jsonDecode(line) as Map<String, dynamic>;
      final command = request['command'];
      if (command == 'diagnostics') {
        send({'type': 'result', ..._app.diagnostics(includeEvents: true)});
        return;
      }
      if (command == 'status') {
        send({
          'type': 'result',
          'active': _app.isSyncing,
          ..._app.diagnostics(),
          'progress': _progress(_app.syncProgressListenable.value),
          'summary': _app.lastSyncSummary,
          'log': _app.syncLogPath,
        });
        return;
      }
      if (command == 'cancel') {
        _app.cancelActiveSync();
        send({'type': 'result', 'active': _app.isSyncing});
        return;
      }
      if (command != 'list' && command != 'plan' && command != 'sync') {
        throw const FormatException('未知命令');
      }
      final rootPath = request['root'] as String;
      if (!p.isAbsolute(rootPath)) throw const FormatException('请输入设备绝对路径');
      if (command != 'list' && _app.isSyncing) {
        send({'type': 'busy', 'message': '已有同步任务正在运行'});
        return;
      }
      final root = await DeviceFolder.openLocal(rootPath);
      final folders = <DeviceSyncSelection>[];
      final errors = <String>[];
      await _scan(root, folders, errors);
      if (command == 'list') {
        send({
          'type': 'result',
          'folders': [
            for (final entry in folders)
              {
                'path': _relative(entry.folder),
                'name': entry.document.data['name'],
                'readOnly': entry.document.readOnly,
                'playlists': [
                  for (final playlist
                      in _app.syncService
                          .targetFromManifest(
                            entry.folder.location,
                            entry.document,
                          )
                          .boundPlaylists)
                    {'title': playlist.title, 'platform': playlist.platformId},
                ],
              },
          ],
          'scanErrors': errors,
        });
        return;
      }
      if (_app.isSyncing) {
        send({'type': 'busy', 'message': '已有同步任务正在运行'});
        return;
      }
      final requested = (request['folders'] as List? ?? [])
          .cast<String>()
          .toSet();
      final selections = folders
          .where(
            (entry) =>
                !entry.document.readOnly &&
                (request['all'] == true ||
                    requested.contains(_relative(entry.folder))),
          )
          .toList();
      final unknown = requested.difference(
        selections.map((entry) => _relative(entry.folder)).toSet(),
      );
      if (unknown.isNotEmpty)
        throw FormatException('找不到可同步的文件夹：${unknown.join('、')}');
      if (selections.isEmpty) throw const FormatException('没有可同步的文件夹');
      final clock = Stopwatch()..start();
      void progress() {
        if (clock.elapsedMilliseconds < 500) return;
        clock.reset();
        final details = _progress(_app.syncProgressListenable.value);
        if (details != null) send({'type': 'progress', ...details});
      }

      _app.syncProgressListenable.addListener(progress);
      try {
        final items = await _app.runDeviceBatch(
          selections,
          planOnly: command == 'plan',
        );
        final incomplete = items.any(
          (item) =>
              item.error != null ||
              item.plan == null ||
              (command == 'sync' && item.result == null) ||
              (item.plan?.failedPlaylists.isNotEmpty ?? false) ||
              (item.result?.cancelled ?? false) ||
              (item.result?.failedCount ?? 0) > 0,
        );
        send({
          'type': 'result',
          'ok': !incomplete,
          'summary': command == 'sync' ? _app.lastSyncSummary : null,
          'log': _app.syncLogPath,
          'scanErrors': errors,
          'folders': [
            for (final item in items)
              {
                'path': _relative(item.selection.folder),
                'error': item.error,
                'tracks': item.plan?.uniqueTracks.length,
                'existing': item.plan?.alreadySyncedCount,
                'toTransfer': item.plan?.needTransferCount,
                'toTag': item.plan?.missingMetadataTracks.length,
                'toFindLyrics': item.plan?.lyricTracks.length,
                'lyricsWritten': item.result?.lyricsWrittenCount,
                'incompletePlaylists': item.plan?.failedPlaylists.length,
                'result': _progress(item.result),
                'failedTracks': [
                  for (final failure in item.result?.failedTracks ?? [])
                    {
                      'title': failure.track.title,
                      'reason': syncErrorMessage(failure.reason),
                    },
                ],
              },
          ],
        });
      } finally {
        _app.syncProgressListenable.removeListener(progress);
      }
    } catch (error) {
      send({'type': 'error', 'message': syncErrorMessage(error)});
    } finally {
      try {
        if (connected) await socket.flush();
      } on SocketException {
        // A closed CLI does not cancel an accepted sync job.
      } finally {
        socket.destroy();
      }
    }
  }

  String _relative(DeviceFolder folder) =>
      folder.relativePath.isEmpty ? '.' : folder.relativePath;

  Future<void> _scan(
    DeviceFolder root,
    List<DeviceSyncSelection> result,
    List<String> errors,
  ) async {
    final remaining = [root];
    while (remaining.isNotEmpty) {
      final folder = remaining.removeLast();
      try {
        await for (final entry in folder.entries()) {
          if (entry.directory && !isSystemStorageDirectory(entry.name)) {
            remaining.add(entry.folder);
          } else if (!entry.directory &&
              entry.name == DeviceManifest.filename) {
            result.add((
              folder: folder,
              document: await DeviceManifest.load(folder),
            ));
          }
        }
      } catch (error) {
        errors.add('${_relative(folder)} · ${syncErrorMessage(error)}');
      }
    }
    result.sort(
      (left, right) =>
          left.folder.relativePath.compareTo(right.folder.relativePath),
    );
  }
}
