import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/models/audio_quality.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/platform/platform_registry.dart';
import 'package:music_sync/core/services/download_sources.dart';
import 'package:music_sync/platforms/soda/soda_platform.dart';

void main() {
  test('Soda downloads use the stream returned to the player', () async {
    final videoModel = jsonEncode({
      'video_meta': {
        'main_url': 'https://cdn.invalid/soda-song.m4a',
        'spade_a': 'soda-stream-auth',
        'bitrate': 320000,
        'codec_type': 'mp4',
        'format': 'mp4',
        'size': 123456,
      },
    });
    final http = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            handler.resolve(
              Response<dynamic>(
                requestOptions: options,
                statusCode: 200,
                data: jsonEncode({
                  'track_player': {'video_model': videoModel},
                }),
              ),
            );
          },
        ),
      );
    addTearDown(http.close);
    final soda = SodaPlatform(dio: http);
    await soda.restoreSession({
      'deviceId': '1234567890123456',
      'iid': '123456789012345',
      'sessionId': 'fixture-session',
    });
    const track = Track(
      platformId: 'soda',
      songId: 'soda-1',
      title: '汽水歌曲',
      artists: ['歌手'],
      durationMs: 180000,
    );

    final source = await DownloadSources(PlatformRegistry([soda]))
        .candidates(
          track,
          AudioQuality.high,
          CancelToken(),
          allowAlternateSources: true,
        )
        .first;

    expect(source.track.platformId, 'soda');
    expect(source.stream.url, 'https://cdn.invalid/soda-song.m4a');
    expect(source.stream.decryptKey, 'soda-stream-auth');
    expect(source.stream.actualQuality, AudioQuality.high);
  });
}
