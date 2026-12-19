import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:audioplayers/audioplayers.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' as services;
import 'package:path/path.dart' as p;

import '../models/audio_quality.dart';
import '../utils/audio_integrity.dart';
import 'device_storage.dart';
import 'platform_storage_service.dart';
import '../models/track.dart';
import '../platform/music_platform.dart';
import '../platform/platform_registry.dart';

enum PlayLoopMode {
  sequence('顺序播放'),
  single('单曲循环'),
  shuffle('随机播放');

  const PlayLoopMode(this.label);
  final String label;
}

class _StreamTarget {
  const _StreamTarget(this.url, this.headers);
  final String url;
  final Map<String, String> headers;
}

class DeviceAudio {
  const DeviceAudio({
    required this.folder,
    required this.name,
    required this.size,
    this.title,
    this.artist,
    this.album = '',
    this.coverUrl,
    this.durationMs = 0,
    this.sourceTrack,
  });
  final DeviceFolder folder;
  final String name;
  final int size;
  final String? title;
  final String? artist;
  final String album;
  final String? coverUrl;
  final int durationMs;
  final Track? sourceTrack;

  Track get track => Track(
    platformId: 'device',
    songId: '${folder.location}/$name',
    title: title ?? p.basenameWithoutExtension(name),
    artists: artist == null || artist!.isEmpty ? const [] : [artist!],
    album: album,
    coverUrl: coverUrl,
    durationMs: durationMs,
  );
}

class PlayerService extends ChangeNotifier {
  PlayerService({
    required PlatformRegistry registry,
    Future<void> Function(Map<String, dynamic> state)? onPersistState,
  }) : _registry = registry,
       _onPersistState = onPersistState;

  final PlatformRegistry _registry;
  final Future<void> Function(Map<String, dynamic> state)? _onPersistState;
  AudioPlayer? _player;
  HttpServer? _proxyServer;
  HttpClient? _directHttp;
  Dio? _directDio;
  CancelToken? _playCancelToken;
  int _playSeq = 0;
  bool _hasLoadedSource = false;
  DateTime _lastPersistAt = DateTime.fromMillisecondsSinceEpoch(0);
  final Map<String, String> _decryptedPreviewCache = {};
  final Map<String, _StreamTarget> _targets = {};
  int _seq = 0;

  Dio _ensureDirectDio() {
    if (_directDio != null) return _directDio!;
    final dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 8),
        receiveTimeout: const Duration(seconds: 25),
      ),
    );
    if (!kIsWeb && dio.httpClientAdapter is IOHttpClientAdapter) {
      (dio.httpClientAdapter as IOHttpClientAdapter).createHttpClient = () {
        final client = HttpClient();
        client.findProxy = (_) => 'DIRECT';
        return client;
      };
    }
    _directDio = dio;
    return dio;
  }

  StreamSubscription<Duration>? _posSub;
  StreamSubscription<Duration>? _durSub;
  StreamSubscription<PlayerState>? _stateSub;
  StreamSubscription<void>? _completeSub;
  final Random _random = Random();

  final List<Track> _queue = [];
  int _queueIndex = -1;
  PlayLoopMode _loopMode = PlayLoopMode.sequence;
  Track? _currentTrack;
  bool _isPlaying = false;
  bool _isLoading = false;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  String? _lyrics;
  String? _error;

  String? _queueSource;
  String? get queueSource => _queueSource;

  List<Track> get queue => List.unmodifiable(_queue);
  int get queueIndex => _queueIndex;
  PlayLoopMode get loopMode => _loopMode;
  bool get hasPrevious => _queue.length > 1;
  bool get hasNext => _queue.length > 1;
  Track? get currentTrack => _currentTrack;
  bool get isPlaying => _isPlaying;
  bool get isLoading => _isLoading;
  Duration get position => _position;
  Duration get duration => _duration;
  String? get lyrics => _lyrics;
  String? get error => _error;

  void cycleLoopMode() {
    final values = PlayLoopMode.values;
    _loopMode = values[(_loopMode.index + 1) % values.length];
    notifyListeners();
    _persistStateNow();
  }

  Map<String, dynamic> exportState() {
    return {
      'queue': _queue.take(500).map((t) => t.toJson()).toList(),
      'queueIndex': _queueIndex,
      'loopMode': _loopMode.name,
      'positionMs': _position.inMilliseconds,
      'durationMs': _duration.inMilliseconds,
    };
  }

  void restoreState(Map<String, dynamic> state) {
    final rawQueue = state['queue'];
    if (rawQueue is! List || rawQueue.isEmpty) return;
    final restoredQueue = rawQueue
        .whereType<Map<String, dynamic>>()
        .map(Track.fromJson)
        .where((t) => t.songId.isNotEmpty)
        .toList();
    if (restoredQueue.isEmpty) return;

    final idx = ((state['queueIndex'] as num?)?.toInt() ?? 0).clamp(
      0,
      restoredQueue.length - 1,
    );
    final loopName = state['loopMode']?.toString();
    final loop = PlayLoopMode.values.firstWhere(
      (m) => m.name == loopName,
      orElse: () => PlayLoopMode.sequence,
    );
    final track = restoredQueue[idx];
    final durMs = (state['durationMs'] as num?)?.toInt() ?? track.durationMs;
    final posMs = ((state['positionMs'] as num?)?.toInt() ?? 0).clamp(
      0,
      durMs > 0 ? durMs : 1 << 30,
    );

    _queue
      ..clear()
      ..addAll(restoredQueue);
    _queueIndex = idx;
    _loopMode = loop;
    _currentTrack = track;
    _position = Duration(milliseconds: posMs);
    _duration = Duration(milliseconds: durMs > 0 ? durMs : track.durationMs);
    _isPlaying = false;
    _isLoading = false;
    _hasLoadedSource = false;
    _error = null;
    notifyListeners();

    final adapter = _registry.byId(track.platformId);
    adapter
        ?.fetchLyrics(track)
        .then((lrc) {
          if (_currentTrack?.uniqueKey == track.uniqueKey) {
            _lyrics = lrc;
            notifyListeners();
          }
        })
        .catchError((_) {});
  }

  void _persistStateNow() {
    if (_onPersistState == null ||
        _currentTrack == null ||
        _currentTrack?.platformId == 'device')
      return;
    _lastPersistAt = DateTime.now();
    unawaited(_onPersistState(exportState()).catchError((_) {}));
  }

  void _persistStateThrottled() {
    if (_onPersistState == null ||
        _currentTrack == null ||
        _currentTrack?.platformId == 'device')
      return;
    final now = DateTime.now();
    if (now.difference(_lastPersistAt).inSeconds >= 3) {
      _persistStateNow();
    }
  }

  AudioPlayer _ensurePlayer() {
    if (_player != null) return _player!;
    final player = AudioPlayer();
    _posSub = player.onPositionChanged.listen((d) {
      if (_isLoading) return;
      _position = d;
      notifyListeners();
      _persistStateThrottled();
    });
    _durSub = player.onDurationChanged.listen((d) {
      if (_isLoading) return;
      _duration = d;
      notifyListeners();
    });
    _stateSub = player.onPlayerStateChanged.listen((s) {
      _isPlaying = s == PlayerState.playing;
      notifyListeners();
      if (s == PlayerState.paused || s == PlayerState.stopped) {
        _persistStateNow();
      }
    });
    _completeSub = player.onPlayerComplete.listen((_) {
      if (_queue.isEmpty) return;
      if (_loopMode == PlayLoopMode.single) {
        final t = _currentTrack;
        if (t != null) {
          unawaited(playTrack(t));
        }
      } else {
        unawaited(playNext());
      }
    });
    _player = player;
    return player;
  }

  Future<void> _resetPlayer() async {
    await _posSub?.cancel();
    await _durSub?.cancel();
    await _stateSub?.cancel();
    await _completeSub?.cancel();
    _posSub = null;
    _durSub = null;
    _stateSub = null;
    _completeSub = null;
    final old = _player;
    _hasLoadedSource = false;
    _player = null;
    try {
      await old?.dispose();
    } catch (_) {}
  }

  final _deviceQueue = <String, DeviceAudio>{};
  final _deviceMetadataTracks = <String, Track>{};
  final _deviceStreams = <String, DeviceAudio>{};
  File? _temporaryDeviceAudio;

  Future<void> _clearDeviceStream() async {
    _deviceStreams.clear();
    final temporary = _temporaryDeviceAudio;
    _temporaryDeviceAudio = null;
    if (temporary != null) {
      try {
        await temporary.delete();
      } catch (_) {}
    }
  }

  Future<void> closeDevicePlayback() async {
    if (_deviceQueue.isEmpty) return;
    _deviceQueue.clear();
    _deviceMetadataTracks.clear();
    if (_currentTrack?.platformId == 'device') {
      ++_playSeq;
      await _player?.stop();
      _queue.clear();
      _queueSource = null;
      _queueIndex = 0;
      _currentTrack = null;
      _hasLoadedSource = false;
      _isPlaying = false;
      _isLoading = false;
      notifyListeners();
    }
    await _clearDeviceStream();
  }

  Future<void> playDeviceAudio(
    DeviceAudio audio,
    List<DeviceAudio> queue, {
    String? sourceLabel,
  }) async {
    _deviceQueue
      ..clear()
      ..addEntries(queue.map((item) => MapEntry(item.track.uniqueKey, item)));
    _deviceMetadataTracks
      ..clear()
      ..addEntries(
        queue
            .where((item) => item.sourceTrack != null)
            .map((item) => MapEntry(item.track.uniqueKey, item.sourceTrack!)),
      );
    _deviceQueue[audio.track.uniqueKey] = audio;
    if (audio.sourceTrack != null) {
      _deviceMetadataTracks[audio.track.uniqueKey] = audio.sourceTrack!;
    }
    await playTrack(
      audio.track,
      queue: queue.map((item) => item.track).toList(),
      sourceLabel: sourceLabel ?? '设备音乐',
    );
  }

  Future<Source> _deviceSource(DeviceAudio audio, int playSequence) async {
    if (!audio.folder.remote)
      return DeviceFileSource(audio.folder.filePath(audio.name));
    if (audio.folder.isSaf && audio.size > 1) {
      try {
        final probe = await audio.folder.readRange(audio.name, 1, 1);
        if (probe == null || probe.isEmpty) throw StateError('设备来源不支持定位读取');
      } catch (_) {
        final cached = await PlatformStorageService.deviceCall<String>(
          'deviceCacheSafFile',
          {'folder': audio.folder.location, 'name': audio.name},
        );
        if (cached == null) throw StateError('无法读取设备上的歌曲');
        final file = File(cached);
        if (playSequence != _playSeq) {
          await file.delete();
          throw StateError('已切换歌曲');
        }
        _temporaryDeviceAudio = file;
        return DeviceFileSource(cached);
      }
    }
    if (_proxyServer == null) {
      _proxyServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      _proxyServer!.listen(_handleProxyRequest);
    }
    final random = Random.secure();
    final token = List.generate(
      4,
      (_) => random.nextInt(1 << 30).toRadixString(16).padLeft(8, '0'),
    ).join();
    _deviceStreams[token] = audio;
    return UrlSource(
      'http://127.0.0.1:${_proxyServer!.port}/stream/$token${p.extension(audio.name)}',
    );
  }

  Future<void> _serveDeviceAudio(HttpRequest request, DeviceAudio audio) async {
    final response = request.response;
    final range = request.headers.value(HttpHeaders.rangeHeader);
    final match = range == null
        ? null
        : RegExp(r'^bytes=(\d*)-(\d*)$').firstMatch(range);
    var start = 0;
    var end = audio.size - 1;
    if (match != null) {
      final first = int.tryParse(match[1]!);
      final last = int.tryParse(match[2]!);
      if (first == null && last != null) {
        start = (audio.size - last).clamp(0, audio.size);
      } else {
        start = first ?? 0;
        if (last != null && last < end) end = last;
      }
    }
    if (start > end || (range != null && match == null)) {
      response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
      response.headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes */${audio.size}',
      );
      await response.close();
      return;
    }
    response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
    response.headers.set(
      HttpHeaders.contentTypeHeader,
      AudioIntegrity.mimeTypeForExtension(p.extension(audio.name)),
    );
    response.contentLength = end - start + 1;
    if (range != null) {
      response.statusCode = HttpStatus.partialContent;
      response.headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes $start-$end/${audio.size}',
      );
    }
    if (request.method != 'HEAD') {
      await response.addStream(
        audio.folder.readStream(
          audio.name,
          end + 1,
          offset: start,
          forPlayback: audio.folder.isUsb,
        ),
      );
    }
    await response.close();
  }

  Future<String> _registerStreamProxy(
    String url,
    Map<String, String> headers,
    String extension,
  ) async {
    _directHttp ??= (HttpClient()..findProxy = (_) => 'DIRECT');
    if (_proxyServer == null) {
      _proxyServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      _proxyServer!.listen(_handleProxyRequest);
    }
    _seq++;
    final token = '$_seq';
    _targets[token] = _StreamTarget(url, headers);
    if (_targets.length > 8) {
      _targets.remove(_targets.keys.first);
    }
    final ext = extension.startsWith('.') ? extension : '.$extension';
    return 'http://127.0.0.1:${_proxyServer!.port}/stream/$token$ext';
  }

  Future<void> _handleProxyRequest(HttpRequest req) async {
    try {
      final segs = req.uri.pathSegments;
      if (segs.length < 2 || segs[0] != 'stream') {
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
        return;
      }
      final rawToken = segs[1].split('.').first;
      final deviceAudio = _deviceStreams[rawToken];
      if (deviceAudio != null) {
        await _serveDeviceAudio(req, deviceAudio);
        return;
      }
      final target = _targets[rawToken];
      if (target == null) {
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
        return;
      }

      final upstreamReq = await _directHttp!.openUrl(
        req.method,
        Uri.parse(target.url),
      );
      for (final entry in target.headers.entries) {
        upstreamReq.headers.set(entry.key, entry.value);
      }
      final range = req.headers.value(HttpHeaders.rangeHeader);
      if (range != null) {
        upstreamReq.headers.set(HttpHeaders.rangeHeader, range);
      }

      final upstreamResp = await upstreamReq.close();
      debugPrint(
        '[PlayerProxy] ${req.method} ${req.uri.path} -> ${upstreamResp.statusCode} '
        'ct=${upstreamResp.headers.contentType}',
      );
      req.response.statusCode = upstreamResp.statusCode;
      for (final h in const [
        HttpHeaders.contentTypeHeader,
        HttpHeaders.contentLengthHeader,
        HttpHeaders.contentRangeHeader,
        HttpHeaders.acceptRangesHeader,
      ]) {
        final v = upstreamResp.headers.value(h);
        if (v != null) req.response.headers.set(h, v);
      }
      await upstreamResp.pipe(req.response);
    } catch (_) {
      try {
        req.response.statusCode = HttpStatus.badGateway;
        await req.response.close();
      } catch (_) {}
    }
  }

  Future<void> playNext() async {
    if (_queue.isEmpty) return;
    int nextIdx;
    if (_loopMode == PlayLoopMode.shuffle && _queue.length > 1) {
      nextIdx = _random.nextInt(_queue.length);
      if (nextIdx == _queueIndex) {
        nextIdx = (nextIdx + 1) % _queue.length;
      }
    } else {
      nextIdx = (_queueIndex + 1) % _queue.length;
    }
    _queueIndex = nextIdx;
    await playTrack(_queue[nextIdx]);
  }

  Future<void> playPrevious() async {
    if (_queue.isEmpty) return;
    final prevIdx = _queueIndex <= 0 ? _queue.length - 1 : _queueIndex - 1;
    _queueIndex = prevIdx;
    await playTrack(_queue[prevIdx]);
  }

  Future<void> playAt(int index) async {
    if (index < 0 || index >= _queue.length) return;
    _queueIndex = index;
    await playTrack(_queue[index]);
  }

  Future<void> playTrack(
    Track track, {
    List<Track>? queue,
    String? sourceLabel,
    Duration startPosition = Duration.zero,
  }) async {
    final adapter = _registry.byId(track.platformId);
    final deviceAudio = _deviceQueue[track.uniqueKey];
    if (adapter == null && deviceAudio == null) return;

    if (queue != null && queue.isNotEmpty) {
      _queueSource = sourceLabel ?? adapter?.displayName;
      _queue
        ..clear()
        ..addAll(queue);
      _queueIndex = _queue.indexWhere((t) => t.uniqueKey == track.uniqueKey);
      if (_queueIndex < 0) {
        _queue.insert(0, track);
        _queueIndex = 0;
      }
    } else {
      final existing = _queue.indexWhere((t) => t.uniqueKey == track.uniqueKey);
      if (existing >= 0) {
        _queueIndex = existing;
      } else {
        _queueSource = sourceLabel ?? adapter?.displayName;
        _queue
          ..clear()
          ..add(track);
        _queueIndex = 0;
      }
    }

    final mySeq = ++_playSeq;
    _playCancelToken?.cancel('switched_track');
    final cancelToken = CancelToken();
    _playCancelToken = cancelToken;

    _currentTrack = track;
    _isLoading = true;
    _hasLoadedSource = false;
    _error = null;
    _position = startPosition;
    _duration = Duration(milliseconds: track.durationMs);
    _lyrics = null;
    notifyListeners();
    _persistStateNow();

    try {
      final player = _ensurePlayer();
      await player.setAudioContext(
        AudioContext(
          android: AudioContextAndroid(
            audioFocus: deviceAudio == null
                ? AndroidAudioFocus.gain
                : AndroidAudioFocus.none,
          ),
        ),
      );
      await player.stop();

      await _clearDeviceStream();
      if (mySeq != _playSeq) return;
      if (deviceAudio != null) {
        final source = await _deviceSource(deviceAudio, mySeq);
        if (mySeq != _playSeq) return;
        await player.play(source);
        if (startPosition > Duration.zero) await player.seek(startPosition);
        _hasLoadedSource = true;
        _isLoading = false;
        final actualDuration = await player.getDuration();
        if (mySeq == _playSeq && actualDuration != null) {
          _duration = actualDuration;
        }
        final metadataTrack = _deviceMetadataTracks[track.uniqueKey];
        final metadataAdapter = metadataTrack == null
            ? null
            : _registry.byId(metadataTrack.platformId);
        if (metadataTrack != null && metadataAdapter != null) {
          metadataAdapter
              .fetchLyrics(metadataTrack)
              .then((lyrics) {
                if (_currentTrack?.uniqueKey == track.uniqueKey) {
                  _lyrics = lyrics;
                  notifyListeners();
                }
              })
              .catchError((_) {});
        }
        notifyListeners();
        return;
      }
      if (adapter == null) return;

      final cachedPath = _decryptedPreviewCache[track.uniqueKey];
      if (cachedPath != null && await File(cachedPath).exists()) {
        adapter
            .fetchLyrics(track)
            .then((lrc) {
              if (_currentTrack?.uniqueKey == track.uniqueKey) {
                _lyrics = lrc;
                notifyListeners();
              }
            })
            .catchError((_) {});
        try {
          await player.play(DeviceFileSource(cachedPath));
          if (startPosition > Duration.zero) {
            await player.seek(startPosition);
          }
          _hasLoadedSource = true;
          _isLoading = false;
          notifyListeners();
          return;
        } catch (_) {
          // Evict broken cached file and re-resolve/re-download cleanly.
          _decryptedPreviewCache.remove(track.uniqueKey);
          await _resetPlayer();
          if (mySeq != _playSeq) return;
        }
      }

      final stream = await adapter.resolveTrackStream(
        track,
        AudioQuality.standard,
      );
      if (mySeq != _playSeq) return;

      adapter
          .fetchLyrics(track)
          .then((lrc) {
            if (_currentTrack?.uniqueKey == track.uniqueKey) {
              _lyrics = lrc;
              notifyListeners();
            }
          })
          .catchError((_) {});

      if (stream.decryptKey != null) {
        final tempDir = await Directory.systemTemp.createTemp(
          'music_sync_play_',
        );
        final rawPath = p.join(tempDir.path, 'preview${stream.extension}');
        final directDio = _ensureDirectDio();
        try {
          await directDio.download(
            stream.url,
            rawPath,
            cancelToken: cancelToken,
            options: Options(headers: stream.headers),
          );
        } catch (e) {
          if (e is DioException && CancelToken.isCancel(e)) {
            return;
          }
          if (stream.backupUrl != null && stream.backupUrl!.isNotEmpty) {
            await directDio.download(
              stream.backupUrl!,
              rawPath,
              cancelToken: cancelToken,
              options: Options(headers: stream.headers),
            );
          } else {
            rethrow;
          }
        }
        if (mySeq != _playSeq) return;
        final finalPath = await adapter.postProcessDownloadedFile(
          rawPath,
          track,
          stream,
        );
        if (mySeq != _playSeq) return;
        final activePlayer = _ensurePlayer();
        await activePlayer.play(DeviceFileSource(finalPath));
        if (startPosition > Duration.zero) {
          await activePlayer.seek(startPosition);
        }
        _hasLoadedSource = true;
        if (_decryptedPreviewCache.length >= 24) {
          _decryptedPreviewCache.remove(_decryptedPreviewCache.keys.first);
        }
        _decryptedPreviewCache[track.uniqueKey] = finalPath;
      } else {
        final localUrl = await _registerStreamProxy(
          stream.url,
          stream.headers,
          stream.extension,
        );
        if (mySeq != _playSeq) return;
        final activePlayer = _ensurePlayer();
        await activePlayer.play(UrlSource(localUrl));
        if (startPosition > Duration.zero) {
          await activePlayer.seek(startPosition);
        }
        _hasLoadedSource = true;
      }
      final actualDuration = await player.getDuration();
      if (mySeq == _playSeq && actualDuration != null) {
        _duration = actualDuration;
      }
      _isLoading = false;
      notifyListeners();
    } catch (e) {
      if (mySeq != _playSeq) return;
      if (e is DioException && CancelToken.isCancel(e)) return;
      _isLoading = false;
      _isPlaying = false;
      if (e is PlatformException) {
        _error = e.message;
      } else if (e is services.PlatformException) {
        await _resetPlayer();
        _error = e.code == 'LinuxAudioError'
            ? '音频流加载失败（已重置播放器），请重试或切换下一首'
            : (e.message ?? e.code);
      } else {
        final msg = e.toString();
        if (msg.contains('LinuxAudioError')) {
          await _resetPlayer();
          _error = '播放流加载失败，请检查网络连接或稍后重试';
        } else {
          _error = msg;
        }
      }
      notifyListeners();
    }
  }

  Future<void> togglePlayPause() async {
    if (!_hasLoadedSource) {
      final track = _currentTrack;
      if (track != null) {
        await playTrack(track, startPosition: _position);
      }
      return;
    }
    final player = _player;
    if (player == null) return;
    try {
      if (_isPlaying) {
        await player.pause();
      } else {
        await player.resume();
      }
    } catch (_) {
      await _resetPlayer();
      _isPlaying = false;
      _error = '播放器状态异常，请重新点击播放';
      notifyListeners();
    }
  }

  Future<void> seek(Duration position) async {
    if (!_hasLoadedSource) {
      _position = position;
      notifyListeners();
      _persistStateNow();
      return;
    }
    try {
      await _player?.seek(position);
      _persistStateNow();
    } catch (_) {}
  }

  @override
  void dispose() {
    _persistStateNow();
    _posSub?.cancel();
    _durSub?.cancel();
    _stateSub?.cancel();
    _completeSub?.cancel();
    _player?.dispose();
    unawaited(_clearDeviceStream());
    _proxyServer?.close(force: true);
    _directHttp?.close(force: true);
    super.dispose();
  }
}
