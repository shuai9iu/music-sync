import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../models/audio_quality.dart';
import '../models/download_task.dart';
import '../models/track.dart';
import '../platform/platform_registry.dart';
import 'metadata_tagger.dart';

class DownloadManager extends ChangeNotifier {
  DownloadManager({
    required PlatformRegistry registry,
    Dio? dio,
    int maxConcurrent = 4,
  })  : _registry = registry,
        _maxConcurrent = maxConcurrent.clamp(1, 8),
        _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 15),
              receiveTimeout: const Duration(minutes: 5),
            ));

  final PlatformRegistry _registry;
  final Dio _dio;
  int _maxConcurrent;

  final List<DownloadTask> _tasks = [];
  final Queue<DownloadTask> _pending = Queue();
  final Map<String, CancelToken> _cancelTokens = {};
  int _activeWorkers = 0;

  List<DownloadTask> get tasks => List.unmodifiable(_tasks);
  int get activeCount => _activeWorkers;
  int get maxConcurrent => _maxConcurrent;

  void setMaxConcurrent(int value) {
    _maxConcurrent = value.clamp(1, 8);
    _pumpQueue();
  }

  DownloadTask enqueue({
    required Track track,
    required String targetDirectory,
    required AudioQuality quality,
    required String filenameTemplate,
  }) {
    final existing = _tasks.where(
      (t) => t.track.uniqueKey == track.uniqueKey && t.targetDirectory == targetDirectory && t.isActive,
    );
    if (existing.isNotEmpty) {
      return existing.first;
    }

    final task = DownloadTask(
      id: '${track.uniqueKey}_${DateTime.now().microsecondsSinceEpoch}',
      track: track,
      targetDirectory: targetDirectory,
      requestedQuality: quality,
      filenameTemplate: filenameTemplate,
    );
    _tasks.insert(0, task);
    _pending.add(task);
    notifyListeners();
    _pumpQueue();
    return task;
  }

  List<DownloadTask> enqueueBatch({
    required List<Track> tracks,
    required String targetDirectory,
    required AudioQuality quality,
    required String filenameTemplate,
  }) {
    final created = <DownloadTask>[];
    for (final track in tracks) {
      created.add(enqueue(
        track: track,
        targetDirectory: targetDirectory,
        quality: quality,
        filenameTemplate: filenameTemplate,
      ));
    }
    return created;
  }

  void pauseOrCancel(String taskId) {
    final idx = _tasks.indexWhere((t) => t.id == taskId);
    if (idx < 0) return;
    final task = _tasks[idx];
    _pending.removeWhere((t) => t.id == taskId);
    _cancelTokens[taskId]?.cancel('用户暂停');
    _cancelTokens.remove(taskId);
    if (task.status != DownloadStatus.completed) {
      task.status = DownloadStatus.paused;
      task.speedBytesPerSec = 0;
      notifyListeners();
    }
  }

  void retry(String taskId) {
    final idx = _tasks.indexWhere((t) => t.id == taskId);
    if (idx < 0) return;
    final task = _tasks[idx];
    if (task.isActive) return;
    task.status = DownloadStatus.queued;
    task.errorMessage = null;
    task.receivedBytes = 0;
    task.totalBytes = 0;
    task.speedBytesPerSec = 0;
    _pending.add(task);
    notifyListeners();
    _pumpQueue();
  }

  void clearFinished() {
    _tasks.removeWhere(
      (t) =>
          t.status == DownloadStatus.completed ||
          t.status == DownloadStatus.skipped ||
          t.status == DownloadStatus.failed ||
          t.status == DownloadStatus.paused,
    );
    notifyListeners();
  }

  void _pumpQueue() {
    while (_activeWorkers < _maxConcurrent && _pending.isNotEmpty) {
      final next = _pending.removeFirst();
      if (next.status != DownloadStatus.queued) continue;
      _activeWorkers++;
      unawaited(_runTask(next));
    }
  }

  Future<void> _runTask(DownloadTask task) async {
    final cancelToken = CancelToken();
    _cancelTokens[task.id] = cancelToken;

    try {
      final adapter = _registry.byId(task.track.platformId);
      if (adapter == null) {
        throw StateError('未注册平台适配器: ${task.track.platformId}');
      }

      task.status = DownloadStatus.resolving;
      notifyListeners();

      final stream = await adapter.resolveTrackStream(
        task.track,
        task.requestedQuality,
      );
      if (cancelToken.isCancelled) return;

      task.actualQuality = stream.actualQuality;
      final dir = Directory(task.targetDirectory);
      await dir.create(recursive: true);

      final filename = task.track.formatFilename(
        task.filenameTemplate,
        stream.extension,
      );
      final destPath = p.join(dir.path, filename);
      if (await File(destPath).exists()) {
        task.status = DownloadStatus.skipped;
        task.outputPath = destPath;
        task.errorMessage = '文件已存在，已跳过';
        notifyListeners();
        return;
      }

      final partPath = '$destPath.part';
      final partFile = File(partPath);
      if (await partFile.exists()) {
        await partFile.delete();
      }

      task.status = DownloadStatus.downloading;
      notifyListeners();

      var lastTick = DateTime.now();
      var lastBytes = 0;

      await _dio.download(
        stream.url,
        partPath,
        cancelToken: cancelToken,
        options: Options(
          headers: stream.headers,
          responseType: ResponseType.stream,
        ),
        onReceiveProgress: (received, total) {
          task.receivedBytes = received;
          task.totalBytes = total > 0 ? total : (stream.expectedSize ?? 0);
          final now = DateTime.now();
          final elapsedMs = now.difference(lastTick).inMilliseconds;
          if (elapsedMs >= 350) {
            final delta = received - lastBytes;
            task.speedBytesPerSec = delta * 1000 / elapsedMs;
            lastTick = now;
            lastBytes = received;
            notifyListeners();
          }
        },
      );

      if (cancelToken.isCancelled) return;
      await File(partPath).rename(destPath);

      task.status = DownloadStatus.processing;
      task.speedBytesPerSec = 0;
      notifyListeners();

      final finalPath = await adapter.postProcessDownloadedFile(
        destPath,
        task.track,
        stream,
      );

      final lyrics = await adapter.fetchLyrics(task.track).catchError((_) => null);
      await MetadataTagger.embedMetadata(
        filePath: finalPath,
        track: task.track,
        lyrics: lyrics,
        dio: _dio,
      );

      task.outputPath = finalPath;
      task.status = DownloadStatus.completed;
      notifyListeners();
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        task.status = DownloadStatus.paused;
      } else {
        task.status = DownloadStatus.failed;
        task.errorMessage = e.message ?? '下载网络异常';
      }
      task.speedBytesPerSec = 0;
      notifyListeners();
    } catch (e) {
      task.status = DownloadStatus.failed;
      task.errorMessage = e.toString();
      task.speedBytesPerSec = 0;
      notifyListeners();
    } finally {
      _cancelTokens.remove(task.id);
      _activeWorkers--;
      _pumpQueue();
    }
  }
}
