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

class PlayerService extends ChangeNotifier {
  PlayerService({required PlatformRegistry registry}) : _registry = registry;

  final PlatformRegistry _registry;
  AudioPlayer? _player;
  HttpServer? _proxyServer;
  HttpClient? _directHttp;
  Dio? _directDio;
  CancelToken? _playCancelToken;
  int _playSeq = 0;
  final Map<String, String> _decryptedPreviewCache = {};
  final Map<String, _StreamTarget> _targets = {};
  int _seq = 0;

  Dio _ensureDirectDio() {
    if (_directDio != null) return _directDio!;
    final dio = Dio(BaseOptions(
      connectTimeout: const Duration(seconds: 8),
      receiveTimeout: const Duration(seconds: 25),
    ));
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
  }

  AudioPlayer _ensurePlayer() {
    if (_player != null) return _player!;
    final player = AudioPlayer();
    _posSub = player.onPositionChanged.listen((d) {
      _position = d;
      notifyListeners();
    });
    _durSub = player.onDurationChanged.listen((d) {
      _duration = d;
      notifyListeners();
    });
    _stateSub = player.onPlayerStateChanged.listen((s) {
      _isPlaying = s == PlayerState.playing;
      notifyListeners();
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
    _player = null;
    try {
      await old?.dispose();
    } catch (_) {}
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

  Future<void> playTrack(Track track, {List<Track>? queue}) async {
    final adapter = _registry.byId(track.platformId);
    if (adapter == null) return;

    if (queue != null && queue.isNotEmpty) {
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
    _error = null;
    _position = Duration.zero;
    _duration = Duration(milliseconds: track.durationMs);
    _lyrics = null;
    notifyListeners();

    try {
      final player = _ensurePlayer();
      await player.stop();

      final cachedPath = _decryptedPreviewCache[track.uniqueKey];
      if (cachedPath != null && await File(cachedPath).exists()) {
        adapter.fetchLyrics(track).then((lrc) {
          if (_currentTrack?.uniqueKey == track.uniqueKey) {
            _lyrics = lrc;
            notifyListeners();
          }
        }).catchError((_) {});
        try {
          await player.play(DeviceFileSource(cachedPath));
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

      final stream = await adapter.resolveTrackStream(track, AudioQuality.standard);
      if (mySeq != _playSeq) return;

      adapter.fetchLyrics(track).then((lrc) {
        if (_currentTrack?.uniqueKey == track.uniqueKey) {
          _lyrics = lrc;
          notifyListeners();
        }
      }).catchError((_) {});

      if (stream.decryptKey != null) {
        final tempDir = await Directory.systemTemp.createTemp('music_sync_play_');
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
    try {
      await _player?.seek(position);
    } catch (_) {}
  }

  @override
  void dispose() {
    _posSub?.cancel();
    _durSub?.cancel();
    _stateSub?.cancel();
    _completeSub?.cancel();
    _player?.dispose();
    _proxyServer?.close(force: true);
    _directHttp?.close(force: true);
    super.dispose();
  }
}
