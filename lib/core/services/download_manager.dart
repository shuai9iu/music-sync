import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../models/audio_quality.dart';
import '../models/download_task.dart';
import '../models/track.dart';
import '../platform/platform_registry.dart';
import '../utils/audio_integrity.dart';
import 'metadata_tagger.dart';

class DownloadManager extends ChangeNotifier {
  DownloadManager({
    required PlatformRegistry registry,
    Dio? dio,
    int maxConcurrent = 4,
    void Function(List<DownloadTask> tasks)? onPersistTasks,
  })  : _registry = registry,
        _onPersistTasks = onPersistTasks,
        _maxConcurrent = maxConcurrent.clamp(1, 32),
        _dio = dio ?? _buildDefaultDio();

  static Dio _buildDefaultDio() {
    final client = Dio(BaseOptions(
      connectTimeout: const Duration(seconds: 12),
      receiveTimeout: const Duration(seconds: 45),
    ));
    if (!kIsWeb && client.httpClientAdapter is IOHttpClientAdapter) {
      (client.httpClientAdapter as IOHttpClientAdapter).createHttpClient = () {
        final http = HttpClient();
        http.maxConnectionsPerHost = 32;
        http.idleTimeout = const Duration(seconds: 15);
        return http;
      };
    }
    return client;
  }

  final PlatformRegistry _registry;
  final Dio _dio;
  final void Function(List<DownloadTask> tasks)? _onPersistTasks;
  int _maxConcurrent;

  final List<DownloadTask> _tasks = [];
  final Queue<DownloadTask> _pending = Queue();
  final Map<String, CancelToken> _cancelTokens = {};
  int _activeWorkers = 0;
  DateTime _lastProgressNotify = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastPersist = DateTime.fromMillisecondsSinceEpoch(0);

  void _persistNow() {
    _lastPersist = DateTime.now();
    _onPersistTasks?.call(List<DownloadTask>.unmodifiable(_tasks));
  }

  void _persistThrottled() {
    final now = DateTime.now();
    if (now.difference(_lastPersist).inSeconds >= 2) {
      _persistNow();
    }
  }

  void restoreTasks(List<DownloadTask> tasks) {
    if (tasks.isEmpty) return;
    _tasks
      ..clear()
      ..addAll(tasks);
    notifyListeners();
  }

  void _notifyProgressThrottled() {
    final now = DateTime.now();
    if (now.difference(_lastProgressNotify).inMilliseconds >= 250) {
      _lastProgressNotify = now;
      notifyListeners();
    }
  }

  List<DownloadTask> get tasks => List.unmodifiable(_tasks);
  int get activeCount => _activeWorkers;
  int get maxConcurrent => _maxConcurrent;

  void setMaxConcurrent(int value) {
    _maxConcurrent = value.clamp(1, 32);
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
    _persistNow();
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
      _persistNow();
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
    _persistNow();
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
    _persistNow();
  }

  Future<void> removeTask(String taskId, {bool deleteFile = false}) async {
    final idx = _tasks.indexWhere((t) => t.id == taskId);
    if (idx < 0) return;
    final task = _tasks[idx];
    if (task.isActive) {
      pauseOrCancel(taskId);
    }
    if (deleteFile && task.outputPath != null && task.outputPath!.isNotEmpty) {
      try {
        final f = File(task.outputPath!);
        if (await f.exists()) {
          await f.delete();
        }
      } catch (_) {}
    }
    _tasks.removeWhere((t) => t.id == taskId);
    notifyListeners();
    _persistNow();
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
      final destFile = File(destPath);
      if (await destFile.exists()) {
        if (await AudioIntegrity.isValidAudioFile(destFile)) {
          task.status = DownloadStatus.skipped;
          task.outputPath = destPath;
          task.errorMessage = '文件已存在且完整，已跳过';
          notifyListeners();
          return;
        } else {
          // Corrupted or truncated file: remove and re-download.
          await destFile.delete();
        }
      }

      final partPath = '$destPath.part';
      final partFile = File(partPath);
      final existingBytes = await partFile.exists() ? await partFile.length() : 0;

      task.status = DownloadStatus.downloading;
      task.receivedBytes = existingBytes;
      notifyListeners();

      await _downloadWithResume(
        url: stream.url,
        headers: stream.headers,
        partFile: partFile,
        existingBytes: existingBytes,
        expectedSize: stream.expectedSize,
        cancelToken: cancelToken,
        task: task,
      );

      if (cancelToken.isCancelled) return;
      await partFile.rename(destPath);

      task.status = DownloadStatus.processing;
      task.speedBytesPerSec = 0;
      notifyListeners();

      final finalPath = await adapter.postProcessDownloadedFile(
        destPath,
        task.track,
        stream,
      );

      if (!await AudioIntegrity.isValidAudioFile(File(finalPath))) {
        try {
          await File(finalPath).delete();
        } catch (_) {}
        throw StateError('下载文件损坏或格式无效，已自动清理');
      }

      final lyrics = await adapter
          .fetchLyrics(task.track)
          .timeout(const Duration(seconds: 5), onTimeout: () => null)
          .catchError((_) => null);
      await MetadataTagger.embedMetadata(
        filePath: finalPath,
        track: task.track,
        lyrics: lyrics,
        dio: _dio,
      ).timeout(const Duration(seconds: 8), onTimeout: () {});

      task.outputPath = finalPath;
      task.status = DownloadStatus.completed;
      notifyListeners();
      _persistNow();
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        task.status = DownloadStatus.paused;
      } else {
        task.status = DownloadStatus.failed;
        task.errorMessage = e.message ?? '下载网络异常';
      }
      task.speedBytesPerSec = 0;
      notifyListeners();
      _persistNow();
    } catch (e) {
      task.status = DownloadStatus.failed;
      task.errorMessage = e.toString();
      task.speedBytesPerSec = 0;
      notifyListeners();
      _persistNow();
    } finally {
      _cancelTokens.remove(task.id);
      _activeWorkers--;
      _pumpQueue();
    }
  }

  Future<void> _downloadWithResume({
    required String url,
    required Map<String, String>? headers,
    required File partFile,
    required int existingBytes,
    required int? expectedSize,
    required CancelToken cancelToken,
    required DownloadTask task,
  }) async {
    var offset = existingBytes;
    for (var attempt = 0; attempt < 2; attempt++) {
      final reqHeaders = <String, dynamic>{...?headers};
      if (offset > 0) {
        reqHeaders['Range'] = 'bytes=$offset-';
      }

      final response = await _dio.get<ResponseBody>(
        url,
        cancelToken: cancelToken,
        options: Options(
          headers: reqHeaders,
          responseType: ResponseType.stream,
          validateStatus: (s) =>
              s != null && (s == 200 || s == 206 || s == 416),
        ),
      );

      final status = response.statusCode ?? 200;
      if (status == 416) {
        // Range invalid or file already complete: restart cleanly from 0.
        if (await partFile.exists()) await partFile.delete();
        offset = 0;
        continue;
      }

      final isAppend = status == 206 && offset > 0;
      final baseOffset = isAppend ? offset : 0;
      if (!isAppend && await partFile.exists()) {
        await partFile.delete();
      }

      final contentLen =
          int.tryParse(response.headers.value('content-length') ?? '') ?? 0;
      task.totalBytes = contentLen > 0
          ? baseOffset + contentLen
          : (expectedSize ?? 0);

      final sink = partFile.openSync(
        mode: isAppend ? FileMode.append : FileMode.write,
      );
      var received = baseOffset;
      var lastTick = DateTime.now();
      var lastBytes = received;

      try {
        await for (final chunk in response.data!.stream) {
          if (cancelToken.isCancelled) break;
          sink.writeFromSync(chunk);
          received += chunk.length;
          task.receivedBytes = received;
          final now = DateTime.now();
          final elapsedMs = now.difference(lastTick).inMilliseconds;
          if (elapsedMs >= 350) {
            final delta = received - lastBytes;
            task.speedBytesPerSec = delta * 1000 / elapsedMs;
            lastTick = now;
            lastBytes = received;
            _notifyProgressThrottled();
            _persistThrottled();
          }
        }
        sink.flushSync();
      } finally {
        sink.closeSync();
      }

      if (cancelToken.isCancelled) return;

      final finalLen = await partFile.length();
      if (contentLen > 0 && finalLen < baseOffset + contentLen) {
        throw StateError('下载未完成（$finalLen / ${baseOffset + contentLen} 字节），可点击重试继续断点续传');
      }
      return;
    }
  }
}
