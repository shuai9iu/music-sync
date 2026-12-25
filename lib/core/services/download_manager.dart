import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../models/audio_quality.dart';
import '../models/audio_length.dart';
import '../models/download_task.dart';
import '../models/sync_target.dart';
import '../models/track.dart';
import '../platform/music_platform.dart';
import '../platform/platform_registry.dart';
import '../utils/audio_integrity.dart';
import 'download_sources.dart';
import 'metadata_tagger.dart';
import 'song_metadata.dart';

class DownloadManager extends ChangeNotifier {
  DownloadManager({
    required PlatformRegistry registry,
    Dio? dio,
    SongMetadataSources? metadataSources,
    Future<int?> Function(File)? probeDuration,
    int maxConcurrent = 4,
    void Function(List<DownloadTask> tasks)? onPersistTasks,
  }) : _registry = registry,
       _onPersistTasks = onPersistTasks,
       _sources = DownloadSources(registry),
       _probeDuration = probeDuration ?? _readDuration,
       metadata = metadataSources ?? SongMetadataSources(),
       _maxConcurrent = maxConcurrent.clamp(1, 32),
       _dio = dio ?? _buildDefaultDio();

  static Dio _buildDefaultDio() {
    final client = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 12),
        receiveTimeout: const Duration(seconds: 45),
      ),
    );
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

  void Function(String, Map<String, Object?>)? onLog;
  final PlatformRegistry _registry;
  final SongMetadataSources metadata;
  final DownloadSources _sources;
  final Future<int?> Function(File) _probeDuration;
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
      (t) =>
          t.track.uniqueKey == track.uniqueKey &&
          t.targetDirectory == targetDirectory &&
          t.isActive,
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
      created.add(
        enqueue(
          track: track,
          targetDirectory: targetDirectory,
          quality: quality,
          filenameTemplate: filenameTemplate,
        ),
      );
    }
    return created;
  }

  void pauseOrCancel(String taskId) {
    final idx = _tasks.indexWhere((t) => t.id == taskId);
    if (idx < 0) return;
    final task = _tasks[idx];
    _pending.removeWhere((t) => t.id == taskId);
    _cancelTokens[taskId]?.cancel('用户暂停');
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
      final next = _pending
          .where((task) => !_cancelTokens.containsKey(task.id))
          .firstOrNull;
      if (next == null) return;
      _pending.remove(next);
      if (next.status != DownloadStatus.queued) continue;
      _activeWorkers++;
      unawaited(_runTask(next));
    }
  }

  Future<void> _runTask(DownloadTask task) async {
    final cancelToken = CancelToken();
    _cancelTokens[task.id] = cancelToken;

    try {
      task.status = DownloadStatus.resolving;
      task.searchingOtherSources = false;
      notifyListeners();

      final dir = Directory(task.targetDirectory);
      await dir.create(recursive: true);
      final previous = _tasks
          .where(
            (item) =>
                item.track.uniqueKey == task.track.uniqueKey &&
                item.targetDirectory == task.targetDirectory &&
                item.filenameTemplate == task.filenameTemplate &&
                item.outputPath != null &&
                (item.actualQuality?.priority ?? -1) >=
                    task.requestedQuality.priority,
          )
          .firstOrNull;
      final previousPath = previous?.outputPath;
      task.outputPath = null;
      if (previousPath != null) {
        final file = File(previousPath);
        if (await AudioIntegrity.isValidAudioFile(file) &&
            await _matchesDuration(file, task.track, cancelToken)) {
          if (previous?.metadataRetryAt?.isAfter(DateTime.now()) == true) {
            task.metadataIssue = previous?.metadataIssue;
            task.metadataRetryAt = previous?.metadataRetryAt;
          } else {
            await _tagDownloaded(task, file.path, cancelToken);
          }
          if (cancelToken.isCancelled) return;
          _skipExisting(task, file, previous);
          return;
        }
      }
      String? rejectedAudio;
      try {
        await for (final source in _sources.candidates(
          task.track,
          task.requestedQuality,
          cancelToken,
          tryLocal: () async {
            for (final extension in AudioIntegrity.audioExtensions) {
              if (cancelToken.isCancelled) throw cancelToken.cancelError!;
              final name = task.track.formatFilename(
                task.filenameTemplate,
                extension,
              );
              final existing = File(p.join(dir.path, name));
              if (!await AudioIntegrity.isValidAudioFile(existing)) continue;
              final length = await inspectAudioLength(
                existing,
                task.track,
                cancel: cancelToken,
              );
              if (length == AudioLength.preview) rejectedAudio = '已有文件是试听片段';
              if (length != AudioLength.full) continue;
              if (cancelToken.isCancelled) throw cancelToken.cancelError!;
              _skipExisting(task, existing, null);
              return true;
            }
            return false;
          },
          onSearching: () {
            task.status = DownloadStatus.resolving;
            task.searchingOtherSources = true;
            task.speedBytesPerSec = 0;
            notifyListeners();
          },
        )) {
          if (cancelToken.isCancelled) return;
          try {
            await _downloadCandidate(task, source, cancelToken);
            return;
          } on DownloadSourceUnavailable catch (error) {
            rejectedAudio = error.message;
          } on DioException catch (error) {
            if (!const {
              401,
              403,
              404,
              410,
            }.contains(error.response?.statusCode))
              rethrow;
            rejectedAudio = '音源地址已失效或无下载权限';
          }
        }
      } on DownloadSourceUnavailable catch (error) {
        throw DownloadSourceUnavailable(
          rejectedAudio == null
              ? error.message
              : '$rejectedAudio。${error.message}',
        );
      }
    } on DioException catch (e) {
      if (cancelToken.isCancelled) return;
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
      if (cancelToken.isCancelled) return;
      task.status = DownloadStatus.failed;
      task.errorMessage = e.toString();
      task.speedBytesPerSec = 0;
      notifyListeners();
      _persistNow();
    } finally {
      task.searchingOtherSources = false;
      _cancelTokens.remove(task.id);
      _activeWorkers--;
      _pumpQueue();
    }
  }

  Future<void> _downloadCandidate(
    DownloadTask task,
    DownloadSource source,
    CancelToken cancel,
  ) async {
    final stream = source.stream;
    final ext = DownloadSources.fileExtension(stream.extension);
    final name = task.track.formatFilename(task.filenameTemplate, ext);
    final destPath = p.join(task.targetDirectory, name);
    final existing = File(destPath);
    if (await AudioIntegrity.isValidAudioFile(existing) &&
        await _matchesDuration(existing, task.track, cancel)) {
      final previous = _tasks
          .where(
            (item) =>
                item != task &&
                item.outputPath == destPath &&
                item.track.uniqueKey == task.track.uniqueKey,
          )
          .firstOrNull;
      await _tagDownloaded(task, destPath, cancel);
      if (cancel.isCancelled) return;
      _skipExisting(task, existing, previous);
      return;
    }
    task
      ..actualQuality = stream.actualQuality
      ..audioSourcePlatformId = source.track.platformId
      ..audioSourceSongId = source.track.songId;
    // Never resume the previous account/platform/version's bytes.
    final identity = sha256
        .convert(
          utf8.encode(
            [
              task.track.uniqueKey,
              source.track.uniqueKey,
              _registry.byId(source.track.platformId)?.currentAccount?.userId,
              stream.actualQuality.id,
              stream.expectedSize,
            ].join('\n'),
          ),
        )
        .toString()
        .substring(0, 20);
    final candidate = File(
      p.join(task.targetDirectory, '.music-sync-$identity$ext.part'),
    );
    final offset = await candidate.exists() ? await candidate.length() : 0;

    task.status = DownloadStatus.downloading;
    task.receivedBytes = offset;
    task.totalBytes = stream.expectedSize ?? 0;
    task.speedBytesPerSec = 0;
    notifyListeners();
    await _downloadWithResume(
      url: stream.url,
      headers: stream.headers,
      partFile: candidate,
      existingBytes: offset,
      expectedSize: stream.expectedSize,
      cancelToken: cancel,
      task: task,
    );
    if (cancel.isCancelled) return;

    task.status = DownloadStatus.processing;
    task.speedBytesPerSec = 0;
    notifyListeners();
    final goodHeader = await AudioIntegrity.isValidAudioFile(
      candidate,
      audioExtension: ext,
    );
    final length = goodHeader
        ? await inspectAudioLength(candidate, task.track, cancel: cancel)
        : AudioLength.unknown;
    if (cancel.isCancelled) return;
    if (!goodHeader || !acceptsAudioLength(task.track, length)) {
      if (await candidate.exists()) await candidate.delete();
      throw DownloadSourceUnavailable(
        !goodHeader
            ? '音源返回了无法识别的音频文件'
            : switch (length) {
                AudioLength.preview => '仅找到试听片段，未下载整首',
                AudioLength.shortened => '音频时长与歌单版本不符',
                _ => '无法确认音频是完整版本',
              },
      );
    }

    final finalFile = await candidate.rename(destPath);
    await _tagDownloaded(task, finalFile.path, cancel);
    if (cancel.isCancelled) return;
    task.outputPath = finalFile.path;
    task.status = DownloadStatus.completed;
    task.errorMessage = null;
    notifyListeners();
    _persistNow();
  }

  void _skipExisting(DownloadTask task, File existing, DownloadTask? previous) {
    task
      ..actualQuality = previous?.actualQuality
      ..audioSourcePlatformId = previous?.audioSourcePlatformId
      ..audioSourceSongId = previous?.audioSourceSongId
      ..outputPath = existing.path
      ..errorMessage = '文件已存在，已跳过'
      ..status = DownloadStatus.skipped;
    notifyListeners();
    _persistNow();
  }

  /// Unverified catalogue entries remain compatible with older downloads.
  /// A Soda entry without its catalogue duration cannot verify a local clip.
  static bool acceptsAudioLength(Track track, AudioLength length) =>
      length == AudioLength.full ||
      (length == AudioLength.unknown &&
          track.durationMs <= 0 &&
          !track.isTrialOnly &&
          track.platformId != 'soda');

  Future<AudioLength> inspectAudioLength(
    File file,
    Track track, {
    CancelToken? cancel,
    SyncCancelToken? syncCancel,
  }) async {
    if (track.durationMs <= 0) return classifyAudio(track, 0);
    try {
      final probe = _probeDuration(file).timeout(const Duration(seconds: 5));
      final actual = await Future.any<int?>([
        probe,
        if (cancel != null)
          cancel.whenCancel.then<int?>((error) => throw error),
        if (syncCancel != null)
          syncCancel.whenCancelled.then<int?>(
            (_) => throw const SyncCancelledException(),
          ),
      ]);
      return classifyAudio(track, actual ?? 0);
    } on TimeoutException {
      return AudioLength.unknown;
    }
  }

  Future<bool> _matchesDuration(
    File file,
    Track track,
    CancelToken cancel,
  ) async => acceptsAudioLength(
    track,
    await inspectAudioLength(file, track, cancel: cancel),
  );

  static Future<int?> _readDuration(File file) async {
    if (Platform.isLinux || Platform.isWindows) {
      try {
        final result = await Process.run('ffprobe', [
          '-v',
          'error',
          '-show_entries',
          'format=duration',
          '-of',
          'default=noprint_wrappers=1:nokey=1',
          file.path,
        ]);
        final seconds = double.tryParse(result.stdout.toString().trim());
        if (result.exitCode == 0 && seconds != null && seconds.isFinite) {
          return (seconds * 1000).round();
        }
      } on ProcessException {
        // Desktop builds can also use the platform media backend.
      }
    }
    final player = AudioPlayer();
    final audioName = file.path.endsWith('.part')
        ? file.path.substring(0, file.path.length - '.part'.length)
        : file.path;
    try {
      await player
          .setSourceDeviceFile(
            file.path,
            mimeType: AudioIntegrity.mimeTypeForExtension(
              p.extension(audioName),
            ),
          )
          .timeout(const Duration(seconds: 4));
      return (await player.getDuration().timeout(const Duration(seconds: 1)))
          ?.inMilliseconds;
    } catch (_) {
      return null;
    } finally {
      try {
        await player.dispose().timeout(const Duration(seconds: 1));
      } catch (_) {}
    }
  }

  Future<void> retryMetadata(DownloadTask task) async {
    final path = task.outputPath;
    if (path == null ||
        task.isActive ||
        task.repairingMetadata ||
        !_tasks.contains(task))
      return;
    task.repairingMetadata = true;
    notifyListeners();
    try {
      metadata.invalidate(task.track);
      await _tagDownloaded(task, path, CancelToken());
    } finally {
      task.repairingMetadata = false;
      _persistNow();
      notifyListeners();
    }
  }

  Future<void> _tagDownloaded(
    DownloadTask task,
    String finalPath,
    CancelToken cancelToken,
  ) async {
    final adapter = _registry.byId(task.track.platformId);
    final tagCancel = SyncCancelToken();
    unawaited(cancelToken.whenCancel.then((_) => tagCancel.cancel()));
    try {
      final file = File(finalPath);
      if (!MetadataTagger.supportedExtensions.contains(
        p.extension(finalPath).toLowerCase(),
      ))
        return;
      final fields = await MetadataTagger.missingFileFields(file);
      task.metadataIssue = null;
      task.metadataRetryAt = null;
      if (fields.isEmpty &&
          task.track.extra['year'] == null &&
          task.track.extra['trackNumber'] == null)
        return;
      final request = metadata.resolve(
        task.track,
        needLyrics: fields.contains('lyrics'),
        originalLyrics:
            adapter != null && SongMetadataSources.hasOriginalLyrics(task.track)
            ? () => adapter.fetchLyrics(task.track)
            : null,
        needAlbum: fields.contains('album') && task.track.album.isEmpty,
        needCover:
            fields.contains('cover') && task.track.coverUrl?.isNotEmpty != true,
      );
      final song = await tagCancel.waitFor(request);
      tagCancel.throwIfCancelled();
      await MetadataTagger.embedMetadata(
        filePath: finalPath,
        track: song.track,
        lyrics: song.lyrics,
        fillMissingOnly: true,
        cancelToken: tagCancel,
      );
      final missing = await MetadataTagger.missingFileFields(file);
      if (missing.isNotEmpty) {
        const labels = {
          'title': '歌名',
          'artist': '歌手',
          'album': '专辑',
          'cover': '封面',
          'lyrics': '歌词',
        };
        task.metadataIssue =
            '缺少${missing.map((key) => labels[key] ?? key).join('、')}';
        onLog?.call('metadata.incomplete', {
          'track': task.track.uniqueKey,
          for (final key in missing) key: true,
        });
      }
    } on SyncCancelledException {
      return;
    } catch (error) {
      task.metadataIssue = error is FileSystemException
          ? '无法读写本地文件'
          : '歌曲信息写入失败';
      onLog?.call('metadata.failed', {
        'track': task.track.uniqueKey,
        'errorType': error.runtimeType.toString(),
      });
    }
    if (task.metadataIssue != null) {
      task.metadataRetryAt = DateTime.now().add(const Duration(minutes: 10));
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
      final range = RegExp(r'^bytes (\d+)-(\d+)/(\d+|\*)$')
          .firstMatch(response.headers.value('content-range') ?? '');
      if (status == 416 ||
          status == 206 &&
              (range == null || int.tryParse(range.group(1)!) != offset)) {
        // Range invalid or file already complete: restart cleanly from 0.
        final ignored = response.data?.stream.listen(null);
        await ignored?.cancel();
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
      final totalSize = range == null ? null : int.tryParse(range.group(3)!);
      task.totalBytes =
          totalSize ??
          (contentLen > 0 ? baseOffset + contentLen : (expectedSize ?? 0));

      final sink = await partFile.open(
        mode: isAppend ? FileMode.append : FileMode.write,
      );
      var received = baseOffset;
      var lastTick = DateTime.now();
      var lastBytes = received;

      try {
        await for (final chunk in response.data!.stream) {
          if (cancelToken.isCancelled) break;
          await sink.writeFrom(chunk);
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
        await sink.flush();
      } finally {
        await sink.close();
      }

      if (cancelToken.isCancelled) return;

      final finalLen = await partFile.length();
      if (task.totalBytes > 0 && finalLen < task.totalBytes) {
        throw StateError(
          '下载未完成（$finalLen / ${task.totalBytes} 字节），可点击重试继续断点续传',
        );
      }
      return;
    }
    throw DownloadSourceUnavailable('音源未返回可用的下载数据');
  }
}
