import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../models/audio_quality.dart';
import '../models/track.dart';
import '../platform/platform_registry.dart';

class PlayerService extends ChangeNotifier {
  PlayerService({required PlatformRegistry registry}) : _registry = registry;

  final PlatformRegistry _registry;
  AudioPlayer? _player;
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

  Future<void> playTrack(Track track) async {
    final adapter = _registry.byId(track.platformId);
    if (adapter == null) return;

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

      final stream = await adapter.resolveTrackStream(track, AudioQuality.high);
      adapter.fetchLyrics(track).then((lrc) {
        if (_currentTrack?.uniqueKey == track.uniqueKey) {
          _lyrics = lrc;
          notifyListeners();
        }
      }).catchError((_) {});

      if (stream.decryptKey != null || stream.headers.isNotEmpty) {
        final tempDir = await Directory.systemTemp.createTemp('music_sync_play_');
        final rawPath = p.join(tempDir.path, 'preview${stream.extension}');
        await Dio().download(
          stream.url,
          rawPath,
          options: Options(headers: stream.headers),
        );
        final finalPath = await adapter.postProcessDownloadedFile(
          rawPath,
          track,
          stream,
        );
        await player.play(DeviceFileSource(finalPath));
      } else {
        await player.play(UrlSource(stream.url));
      }
      _isLoading = false;
      notifyListeners();
    } catch (e) {
      _isLoading = false;
      _error = e.toString();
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
    super.dispose();
  }
}
