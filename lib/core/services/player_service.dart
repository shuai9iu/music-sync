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
import '../models/audio_length.dart';
import '../utils/file_utils.dart' show formatDuration;
import '../utils/audio_integrity.dart';
import 'device_audio.dart';
import 'platform_storage_service.dart';
import 'song_metadata.dart';
import 'lrc_codec.dart';
import '../models/track.dart';
import '../platform/music_platform.dart';
import '../platform/platform_registry.dart';

export 'device_audio.dart';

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
  PlayerService({
    required PlatformRegistry registry,
    Future<void> Function(Map<String, dynamic> state)? onPersistState,
    AudioPlayer Function()? createAudioPlayer,
  }) : _registry = registry,
       _createAudioPlayer = createAudioPlayer ?? AudioPlayer.new,
       _onPersistState = onPersistState;

  final PlatformRegistry _registry;
  final AudioPlayer Function() _createAudioPlayer;
  final Future<void> Function(Map<String, dynamic> state)? _onPersistState;
  AudioPlayer? _player;
  HttpServer? _proxyServer;
  HttpClient? _directHttp;
  Dio? _directDio;
  CancelToken? _playCancelToken;
  int _playSeq = 0;
  bool _hasLoadedSource = false;
  DateTime _lastPersistAt = DateTime.fromMillisecondsSinceEpoch(0);
  Directory? _temporaryPlaybackDirectory;
  ({String id, bool vip, DateTime? signedInAt})? _playingAccount;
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
  final _clock = ValueNotifier(Duration.zero);
  ValueListenable<Duration> get clock => _clock;
  Duration get _position => _clock.value;
  set _position(Duration value) => _clock.value = value;
  String? _format;
  String? _quality;
  String? _failureCategory;
  int? get averageKbps {
    final size = _deviceQueue[_currentTrack?.uniqueKey]?.size;
    final ms = duration.inMilliseconds;
    if (!_mediaDurationKnown || size == null || size <= 0 || ms <= 0)
      return null;
    return (size * 8 / ms).round();
  }

  void Function(String, Map<String, Object?>)? onLog;

  String get sourceName {
    final id = _currentTrack?.platformId;
    if (id == 'device') return '随身听';
    return id == null ? '未播放' : _registry.byId(id)?.displayName ?? id;
  }

  Map<String, Object?> get diagnostics => {
    'platform': _currentTrack?.platformId,
    'playing': _isPlaying,
    'loading': _isLoading,
    'durationMs': _mediaDurationKnown ? duration.inMilliseconds : null,
    'expectedMs': _currentTrack?.durationMs,
    'format': _format,
    'quality': _quality,
    'averageKbps': averageKbps,
    if (_failureCategory != null) 'reasonCode': _failureCategory,
    'excerpt': excerptLabel,
    'preview': excerptLabel != null,
    'access': _error != null
        ? 'failed'
        : !_hasLoadedSource
        ? 'pending'
        : excerptLabel != null
        ? 'preview'
        : _mediaDurationKnown
        ? 'measured'
        : 'unknown',
    'loaded': _hasLoadedSource,
    'temporary':
        _temporaryPlaybackDirectory != null || _temporaryDeviceAudio != null,
    'local': _currentTrack?.platformId == 'device',
    'failed': _error != null,
  };

  String get mediaLabel => [
    sourceName,
    if (_format != null) _format,
    if (_quality != null) _quality,
    if (averageKbps case final kbps?) '约 $kbps kbps',
  ].join(' · ');

  Future<void> accountChanged() async {
    if (!canRefreshPlaybackAccess || (!_hasLoadedSource && !_isLoading)) return;
    final adapter = _registry.byId(_currentTrack!.platformId);
    if (_accountFor(adapter) == _playingAccount) return;
    ++_playSeq;
    _playCancelToken?.cancel('account_changed');
    _targets.clear();
    _format = null;
    _quality = null;
    final old = _temporaryPlaybackDirectory;
    _temporaryPlaybackDirectory = null;
    _hasLoadedSource = false;
    _isLoading = false;
    _isPlaying = false;
    _failureCategory = 'account_changed';
    _error = '账号已变化，点击播放重新获取音源';
    notifyListeners();
    try {
      await _player?.stop();
    } catch (_) {
      await _resetPlayer();
    } finally {
      await _discardTemporaryAudio(old);
    }
  }

  Duration _duration = Duration.zero;
  bool _explicitTrial = false;
  bool _mediaDurationKnown = false;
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

  String? get excerptLabel {
    final track = _currentTrack;
    if (track == null) return null;
    final catalogue = _deviceMetadataTracks[track.uniqueKey] ?? track;
    final actual = _mediaDurationKnown ? _duration.inMilliseconds : 0;
    final kind = classifyAudio(
      catalogue,
      actual,
      providerTrial: _explicitTrial,
    );
    final label = switch (kind) {
      AudioLength.preview => '试听片段',
      AudioLength.shortened when actual < catalogue.durationMs => '音频片段',
      _ => null,
    };
    return label == null || actual <= 0
        ? label
        : '$label · ${formatDuration(actual)}';
  }

  bool get canRefreshPlaybackAccess {
    final track = _currentTrack;
    return track != null &&
        !_deviceQueue.containsKey(track.uniqueKey) &&
        _registry.byId(track.platformId) != null;
  }

  ({String id, bool vip, DateTime? signedInAt})? _accountFor(
    MusicPlatformAdapter? adapter,
  ) {
    final account = adapter?.currentAccount;
    if (account == null) return null;
    return (
      id: account.userId,
      vip: account.isVip,
      signedInAt: account.loggedInAt,
    );
  }

  Future<void> refreshPlaybackAccess(Track expectedTrack) async {
    if (_isLoading ||
        _currentTrack?.uniqueKey != expectedTrack.uniqueKey ||
        !canRefreshPlaybackAccess)
      return;
    final adapter = _registry.byId(expectedTrack.platformId);
    await playTrack(
      expectedTrack,
      refreshAccess: adapter is PlaybackAccessSource,
    );
  }

  void cycleLoopMode() {
    final values = PlayLoopMode.values;
    _loopMode = values[(_loopMode.index + 1) % values.length];
    notifyListeners();
    _persistStateNow();
  }

  Map<String, dynamic> exportState() {
    final start = (_queueIndex - 250)
        .clamp(0, max(0, _queue.length - 500))
        .toInt();
    return {
      'queue': _queue.skip(start).take(500).map((t) => t.toJson()).toList(),
      'queueIndex': _queueIndex - start,
      'queueSource': _queueSource,
      'loopMode': _loopMode.name,
      'positionMs': _position.inMilliseconds,
      'durationMs': _duration.inMilliseconds,
      'mediaDurationKnown': _mediaDurationKnown,
      'explicitTrial': _explicitTrial,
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
    _queueSource = state['queueSource']?.toString();
    _loopMode = loop;
    _currentTrack = track;
    _position = Duration(milliseconds: posMs);
    _duration = Duration(milliseconds: durMs > 0 ? durMs : track.durationMs);
    final savedDurationKnown = state['mediaDurationKnown'];
    // Older builds stored the player's measured duration without the flag.
    // A shorter saved duration can only have come from the audio source.
    _mediaDurationKnown = savedDurationKnown is bool
        ? savedDurationKnown
        : durMs > 0 &&
              durMs + durationTolerance(track.durationMs) < track.durationMs;
    _explicitTrial = state['explicitTrial'] == true;
    _isPlaying = false;
    _isLoading = false;
    _hasLoadedSource = false;
    _failureCategory = null;
    _error = null;
    notifyListeners();

    final sequence = ++_playSeq;
    final adapter = _registry.byId(track.platformId);
    adapter
        ?.fetchLyrics(track)
        .then((lrc) {
          if (sequence == _playSeq &&
              _currentTrack?.uniqueKey == track.uniqueKey) {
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
    final player = _createAudioPlayer();
    _posSub = player.onPositionChanged.listen((d) {
      if (_isLoading) return;
      _position = d;
      _persistStateThrottled();
    });
    _durSub = player.onDurationChanged.listen((d) {
      if (_isLoading) return;
      _duration = d;
      _mediaDurationKnown = d > Duration.zero;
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
    final directory = _temporaryPlaybackDirectory;
    _temporaryPlaybackDirectory = null;
    await _disposePlayerAudio(old, directory);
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

  static Future<void> _discardTemporaryAudio(Directory? directory) async {
    if (directory == null) return;
    try {
      await directory.delete(recursive: true);
    } on FileSystemException {
      // The player may still be releasing the file during shutdown.
    }
  }

  static Future<void> _disposePlayerAudio(
    AudioPlayer? player,
    Directory? directory,
  ) async {
    try {
      await player?.dispose();
    } catch (_) {
      // Shutdown should also clean up the temporary file if the player fails.
    }
    await _discardTemporaryAudio(directory);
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

  Future<void> _loadDeviceLyrics(DeviceAudio audio, int sequence) async {
    String? lyrics;
    final name = '${p.basenameWithoutExtension(audio.name)}.lrc';
    try {
      final bytes = await audio.folder.readRange(name, 0, 512 * 1024);
      if (bytes != null) {
        lyrics = SongMetadataSources.lrc(LrcCodec.decode(bytes));
      }
    } catch (_) {
      // Browsing a missing or unreadable sidecar does not interrupt audio.
    }
    if (sequence != _playSeq) return;
    if (lyrics == null) {
      final metadataTrack = _deviceMetadataTracks[audio.track.uniqueKey];
      final adapter = metadataTrack == null
          ? null
          : _registry.byId(metadataTrack.platformId);
      try {
        if (metadataTrack != null && adapter != null)
          lyrics = await adapter.fetchLyrics(metadataTrack);
      } catch (_) {
        return;
      }
    }
    if (sequence == _playSeq && lyrics != null) {
      _lyrics = lyrics;
      notifyListeners();
    }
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
        '[PlayerProxy] ${req.method} -> ${upstreamResp.statusCode} '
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
    bool refreshAccess = false,
  }) async {
    final adapter = _registry.byId(track.platformId);
    final deviceAudio = _deviceQueue[track.uniqueKey];
    if (adapter == null && deviceAudio == null) return;
    if (refreshAccess &&
        (deviceAudio != null || adapter is! PlaybackAccessSource))
      return;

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
    _targets.clear();
    _format = deviceAudio == null
        ? null
        : p.extension(deviceAudio.name).replaceFirst('.', '').toUpperCase();
    _quality = null;
    _isLoading = true;
    _hasLoadedSource = false;
    _failureCategory = null;
    _error = null;
    _position = startPosition;
    _duration = Duration(milliseconds: track.durationMs);
    _explicitTrial = false;
    _mediaDurationKnown = false;
    _lyrics = null;
    notifyListeners();
    _persistStateNow();

    final account = _accountFor(adapter);
    _playingAccount = account;
    final timer = Stopwatch()..start();
    Directory? pendingTemporaryAudio;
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
      if (mySeq != _playSeq) return;
      final oldDirectory = _temporaryPlaybackDirectory;
      _temporaryPlaybackDirectory = null;
      await _discardTemporaryAudio(oldDirectory);
      if (mySeq != _playSeq) return;
      await _clearDeviceStream();
      if (mySeq != _playSeq) return;
      if (deviceAudio != null) {
        final source = await _deviceSource(deviceAudio, mySeq);
        if (mySeq != _playSeq) return;
        await player.play(source);
        if (mySeq != _playSeq) return;
        if (startPosition > Duration.zero) await player.seek(startPosition);
        if (mySeq != _playSeq) return;
        _hasLoadedSource = true;
        _isLoading = false;
        final actualDuration = await player.getDuration();
        if (mySeq == _playSeq && actualDuration != null) {
          _duration = actualDuration;
          _mediaDurationKnown = actualDuration > Duration.zero;
        }
        unawaited(_loadDeviceLyrics(deviceAudio, mySeq));
        notifyListeners();
        return;
      }
      if (adapter == null) return;

      final stream = refreshAccess
          ? await (adapter as PlaybackAccessSource).refreshPlaybackSource(track)
          : await adapter.resolveTrackStream(track, AudioQuality.standard);
      if (mySeq != _playSeq) return;
      if (refreshAccess) {
        final uri = Uri.tryParse(stream.url);
        if (stream.decryptKey != null ||
            uri == null ||
            !uri.hasAuthority ||
            uri.userInfo.isNotEmpty ||
            !const {'https', 'http'}.contains(uri.scheme)) {
          throw PlatformException('当前账号未获得可用的播放源');
        }
      }
      _explicitTrial = stream.isTrial;
      _quality = stream.actualQuality.shortLabel;
      _format = stream.extension.replaceFirst('.', '').toUpperCase();

      adapter
          .fetchLyrics(track)
          .then((lrc) {
            if (mySeq == _playSeq &&
                _currentTrack?.uniqueKey == track.uniqueKey) {
              _lyrics = lrc;
              notifyListeners();
            }
          })
          .catchError((_) {});

      if (stream.decryptKey != null) {
        final tempDir = await Directory.systemTemp.createTemp(
          'music_sync_play_',
        );
        pendingTemporaryAudio = tempDir;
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
        if (mySeq != _playSeq) return;
        _temporaryPlaybackDirectory = tempDir;
        pendingTemporaryAudio = null;
        _hasLoadedSource = true;
      } else {
        final localUrl = await _registerStreamProxy(
          stream.url,
          stream.headers,
          stream.extension,
        );
        if (mySeq != _playSeq) return;
        final activePlayer = _ensurePlayer();
        final source = UrlSource(localUrl);
        if (stream.previewDurationLimit != null) {
          await activePlayer.setSource(source);
          if (mySeq != _playSeq) return;
          final preparedDuration = await activePlayer.getDuration();
          if (mySeq != _playSeq) return;
          if (!stream.permitsPreparedPreview(preparedDuration)) {
            await activePlayer.stop();
            if (mySeq == _playSeq) await _clearDeviceStream();
            throw PlatformException('这首歌的试听请在官方客户端中播放');
          }
          if (startPosition > Duration.zero &&
              startPosition < preparedDuration!) {
            await activePlayer.seek(startPosition);
          }
          if (mySeq != _playSeq) return;
          await activePlayer.resume();
        } else {
          await activePlayer.play(source);
          if (startPosition > Duration.zero && mySeq == _playSeq) {
            await activePlayer.seek(startPosition);
          }
        }
        if (mySeq != _playSeq) return;
        _hasLoadedSource = true;
      }
      final actualDuration = await player.getDuration();
      if (mySeq == _playSeq && actualDuration != null) {
        _duration = actualDuration;
        _mediaDurationKnown = actualDuration > Duration.zero;
      }
      if (mySeq != _playSeq) return;
      _playingAccount = account;
      _isLoading = false;
      notifyListeners();
    } catch (e) {
      if (mySeq != _playSeq) return;
      if (e is DioException && CancelToken.isCancel(e)) return;
      _isLoading = false;
      _isPlaying = false;
      _failureCategory = switch (e) {
        DioException() when e.response?.statusCode == 401 => 'login',
        DioException() when e.response?.statusCode == 403 => 'access',
        DioException() => 'network',
        TimeoutException() => 'timeout',
        SocketException() => 'connection',
        FileSystemException() => 'storage',
        PlatformException() => 'platform',
        _ => 'player',
      };
      if (e is DioException) {
        _error = switch (e.response?.statusCode) {
          401 => '登录已失效，请重新登录',
          403 => '当前账号没有播放权限，或播放链接已过期',
          _ => '无法连接音乐平台，请检查网络后重试',
        };
      } else if (e is TimeoutException || e is SocketException) {
        _error = '连接超时，请检查网络或设备后重试';
      } else if (e is FileSystemException) {
        _error = '无法读取音频文件，请检查设备连接和文件权限';
      } else if (e is PlatformException) {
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
          _error = deviceAudio == null ? '音源加载失败，请重试' : '设备音频无法播放，请检查文件是否损坏';
        }
      }
      notifyListeners();
    } finally {
      if (mySeq == _playSeq) {
        onLog?.call('playback.result', {
          ...diagnostics,
          'elapsedMs': timer.elapsedMilliseconds,
        });
      }
      await _discardTemporaryAudio(pendingTemporaryAudio);
    }
  }

  Future<void> togglePlayPause() async {
    if (_isLoading) return;
    final track = _currentTrack;
    if (!_isPlaying && track != null && canRefreshPlaybackAccess) {
      final adapter = _registry.byId(track.platformId);
      final accountChanged =
          _hasLoadedSource && _accountFor(adapter) != _playingAccount;
      final retry = excerptLabel != null || _error != null;
      if (accountChanged || retry) {
        await refreshPlaybackAccess(track);
        return;
      }
    }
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
    ++_playSeq;
    _playCancelToken?.cancel('player_disposed');
    final directory = _temporaryPlaybackDirectory;
    _temporaryPlaybackDirectory = null;
    unawaited(_disposePlayerAudio(_player, directory));
    unawaited(_clearDeviceStream());
    _proxyServer?.close(force: true);
    _directHttp?.close(force: true);
    _clock.dispose();
    super.dispose();
  }
}
