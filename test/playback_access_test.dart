import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/models/audio_quality.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/models/platform_account.dart';
import 'package:music_sync/core/platform/music_platform.dart';
import 'package:music_sync/core/platform/platform_registry.dart';
import 'package:music_sync/core/services/player_service.dart';
import 'package:music_sync/platforms/netease/netease_platform.dart';

class _PlayableCatalogue implements MusicPlatformAdapter {
  _PlayableCatalogue(this.previewUrl);
  final String previewUrl;
  bool fullAllowed = false;
  int requests = 0;

  @override
  String get id => 'soda';
  @override
  String get displayName => '汽水音乐';
  @override
  PlatformAccount? currentAccount = const PlatformAccount(
    platformId: 'soda',
    userId: 'fixture',
    nickname: '测试账号',
  );

  @override
  Future<ResolvedMediaStream> resolveTrackStream(
    Track track,
    AudioQuality requestedQuality,
  ) async {
    requests++;
    return ResolvedMediaStream(
      url: fullAllowed ? 'https://example.invalid/full.mp3' : previewUrl,
      extension: '.mp3',
      actualQuality: requestedQuality,
      isTrial: !fullAllowed,
      // The fixture is ordinary plaintext; this selects the temporary-file
      // path so the test can check that the old file is dropped.
      decryptKey: fullAllowed ? null : 'fixture-only',
    );
  }

  @override
  Future<String> postProcessDownloadedFile(
    String rawFilePath,
    Track track,
    ResolvedMediaStream stream,
  ) async => rawFilePath;

  @override
  Future<String?> fetchLyrics(Track track) async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _PlaybackProbe implements AudioPlayer {
  _PlaybackProbe(this.previewLength);
  final Duration previewLength;
  final _states = StreamController<PlayerState>.broadcast(sync: true);
  String? previewPath;
  Duration? length;

  @override
  Stream<PlayerState> get onPlayerStateChanged => _states.stream;
  @override
  Stream<Duration> get onPositionChanged => const Stream.empty();
  @override
  Stream<Duration> get onDurationChanged => const Stream.empty();
  @override
  Stream<void> get onPlayerComplete => const Stream.empty();

  @override
  Future<void> setAudioContext(AudioContext ctx) async {}

  @override
  Future<void> play(
    Source source, {
    double? volume,
    double? balance,
    AudioContext? ctx,
    Duration? position,
    PlayerMode? mode,
  }) async {
    if (source is DeviceFileSource) {
      previewPath = source.path;
      length = previewLength;
    } else {
      length = const Duration(minutes: 4);
    }
    _states.add(PlayerState.playing);
  }

  @override
  Future<Duration?> getDuration() async => length;
  @override
  Future<void> stop() async => _states.add(PlayerState.stopped);
  @override
  Future<void> pause() async => _states.add(PlayerState.paused);
  @override
  Future<void> dispose() => _states.close();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('restored legacy Soda clip exposes its duration and source refresh', () {
    final adapter = _PlayableCatalogue('https://example.invalid/preview.mp3');
    final player = PlayerService(registry: PlatformRegistry([adapter]));
    addTearDown(player.dispose);
    const track = Track(
      platformId: 'soda',
      songId: 'fixture-legacy',
      title: '旧版试听记录',
      artists: ['测试歌手'],
      durationMs: 161803,
    );
    final legacy = {
      'queue': [track.toJson()],
      'queueIndex': 0,
      'durationMs': 30000,
      'positionMs': 5220,
    };
    player.restoreState(legacy);
    expect(player.excerptLabel, '试听片段 · 00:30');
    expect(player.canRefreshPlaybackAccess, isTrue);
    expect(player.duration, const Duration(seconds: 30));
    expect(player.position, const Duration(milliseconds: 5220));
    player.restoreState({...legacy, 'mediaDurationKnown': false});
    expect(player.excerptLabel, isNull);
    player.restoreState({...legacy, 'durationMs': track.durationMs});
    expect(player.excerptLabel, isNull);
  });

  for (final previewSeconds in [30, 60]) {
    test(
      'Soda re-resolves a ${previewSeconds}s clip after mobile play access changes',
      () async {
        final fixture = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        fixture.listen((request) {
          request.response.add([0, 1, 2, 3]);
          unawaited(request.response.close());
        });
        addTearDown(() => fixture.close(force: true));
        final source = _PlayableCatalogue(
          'http://127.0.0.1:${fixture.port}/preview.mp3',
        );
        final probe = _PlaybackProbe(Duration(seconds: previewSeconds));
        final player = PlayerService(
          registry: PlatformRegistry([source]),
          createAudioPlayer: () => probe,
        );
        addTearDown(player.dispose);
        const song = Track(
          platformId: 'soda',
          songId: 'fixture',
          title: '测试曲目',
          artists: ['歌手'],
          durationMs: 240000,
        );
        await player.playTrack(song);
        expect(source.requests, 1);
        expect(
          player.excerptLabel,
          '试听片段 · ${previewSeconds == 30 ? '00:30' : '01:00'}',
        );
        final oldPreview = File(probe.previewPath!);
        expect(await oldPreview.exists(), isTrue);
        await player.togglePlayPause();
        source.fullAllowed = true;
        if (previewSeconds == 60) {
          source.currentAccount = const PlatformAccount(
            platformId: 'soda',
            userId: 'vip-fixture',
            nickname: '会员账号',
            isVip: true,
          );
        }
        await player.togglePlayPause();
        expect(source.requests, 2);
        expect(player.isPlaying, isTrue);
        expect(player.duration, const Duration(minutes: 4));
        expect(player.excerptLabel, isNull);
        expect(await oldPreview.exists(), isFalse);
      },
    );
  }

  test('fresh NetEase playback accepts a bounded preview, downloads still reject it', () async {
    final calls = <String>[];
    final http = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            calls.add(options.uri.path);
            final preview = {
              'url': 'https://media.invalid/clip.mp3',
              'type': 'mp3',
              'freeTrialInfo': {'start': 20, 'end': 50},
            };
            final data = options.uri.path.contains('/player/')
                ? [preview]
                : preview;
            handler.resolve(
              Response<dynamic>(
                requestOptions: options,
                statusCode: 200,
                data: jsonEncode({'code': 200, 'data': data}),
              ),
            );
          },
        ),
      );
    addTearDown(http.close);
    final platform = NeteasePlatform(dio: http);
    const track = Track(
      platformId: 'netease',
      songId: '1',
      title: '歌',
      artists: ['歌手'],
    );
    final preview = await platform.refreshPlaybackSource(track);
    expect(calls.where((path) => path.contains('/player/')), hasLength(1));
    expect(calls.where((path) => path.contains('/download/')), isEmpty);
    expect(preview.isTrial, isTrue);
    expect(preview.permitsPreparedPreview(const Duration(seconds: 30)), isTrue);
    expect(preview.permitsPreparedPreview(const Duration(minutes: 4)), isFalse);
    expect(preview.permitsPreparedPreview(Duration.zero), isFalse);
    expect(preview.permitsPreparedPreview(null), isFalse);
    await expectLater(
      platform.resolveDownloadStream(track, AudioQuality.standard),
      throwsA(isA<DownloadSourceUnavailable>()),
    );
  });
}
