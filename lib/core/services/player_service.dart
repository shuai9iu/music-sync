import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../models/audio_quality.dart';
import '../models/track.dart';
import '../platform/music_platform.dart';
import '../platform/platform_registry.dart';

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

  Track? _currentTrack;
  bool _isPlaying = false;
  bool _isLoading = false;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  String? _lyrics;
  String? _error;

  Track? get currentTrack => _currentTrack;
  bool get isPlaying => _isPlaying;
  bool get isLoading => _isLoading;
  Duration get position => _position;
  Duration get duration => _duration;
  String? get lyrics => _lyrics;
  String? get error => _error;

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
    _player = player;
    return player;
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

  Future<void> playTrack(Track track) async {
    final adapter = _registry.byId(track.platformId);
    if (adapter == null) return;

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
        await player.play(DeviceFileSource(cachedPath));
        _isLoading = false;
        notifyListeners();
        return;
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
        if (_decryptedPreviewCache.length >= 24) {
          _decryptedPreviewCache.remove(_decryptedPreviewCache.keys.first);
        }
        _decryptedPreviewCache[track.uniqueKey] = finalPath;
        await player.play(DeviceFileSource(finalPath));
      } else {
        final localUrl = await _registerStreamProxy(
          stream.url,
          stream.headers,
          stream.extension,
        );
        if (mySeq != _playSeq) return;
        await player.play(UrlSource(localUrl));
      }
      _isLoading = false;
      notifyListeners();
    } catch (e) {
      if (mySeq != _playSeq) return;
      if (e is DioException && CancelToken.isCancel(e)) return;
      _isLoading = false;
      if (e is PlatformException) {
        _error = e.message;
      } else {
        final msg = e.toString();
        _error = msg.contains('LinuxAudioError')
            ? '播放流加载失败，请检查网络连接或稍后重试'
            : msg;
      }
      notifyListeners();
    }
  }

  Future<void> togglePlayPause() async {
    final player = _player;
    if (player == null) return;
    if (_isPlaying) {
      await player.pause();
    } else {
      await player.resume();
    }
  }

  Future<void> seek(Duration position) async {
    await _player?.seek(position);
  }

  @override
  void dispose() {
    _posSub?.cancel();
    _durSub?.cancel();
    _stateSub?.cancel();
    _player?.dispose();
    _proxyServer?.close(force: true);
    _directHttp?.close(force: true);
    super.dispose();
  }
}
