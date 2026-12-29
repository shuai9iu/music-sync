import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:music_sync/core/models/sync_target.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/services/lrc_codec.dart';
import 'package:music_sync/core/services/metadata_tagger.dart';
import 'package:music_sync/core/services/song_metadata.dart';

void main() {
  test('LRC encodings roundtrip and normalize lines once', () {
    const text = '[00:00]中文\r\n[00:02]第二行\n';
    for (final encoding in LrcEncoding.values) {
      final bytes = LrcCodec.encode(text, encoding);
      expect(LrcCodec.decode(bytes), '[00:00]中文\r\n[00:02]第二行\r\n');
      expect(LrcCodec.encode(LrcCodec.decode(bytes), encoding), bytes);
    }
    expect(LrcCodec.encode('中文', LrcEncoding.gbk), [
      0xd6,
      0xd0,
      0xce,
      0xc4,
      13,
      10,
    ]);
    expect(LrcCodec.encode(text, LrcEncoding.utf8Bom).take(3), [
      0xef,
      0xbb,
      0xbf,
    ]);
    expect(LrcCodec.encode(text, LrcEncoding.utf16le).take(2), [255, 254]);
    expect(LrcCodec.decode(utf8.encode(text)), text);
    expect(
      () => LrcCodec.encode('中文🎧', LrcEncoding.gbk),
      throwsFormatException,
    );
  });

  const sample = Track(
    platformId: 'netease',
    songId: '1',
    title: '测试',
    artists: ['测试'],
    album: '测试',
    coverUrl: 'https://p1.music.126.net/test/123.jpg',
  );
  for (final fallback in [false, true]) {
    test('APIC uses thumbnail before original, fallback=$fallback', () async {
      final temp = await Directory.systemTemp.createTemp('cover_tag');
      addTearDown(() => temp.delete(recursive: true));
      final f = await File('${temp.path}/song.mp3')
          .writeAsBytes(Uint8List(128));
      final calls = <String>[];
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (o, h) {
              calls.add(o.uri.toString());
              expect(o.responseType, ResponseType.bytes);
              final data = fallback && calls.length == 1
                  ? utf8.encode('not an image')
                  : img.encodePng(img.Image(width: 8, height: 8));
              h.resolve(
                Response<List<int>>(
                  requestOptions: o,
                  statusCode: 200,
                  data: data,
                ),
              );
            },
          ),
        );
      addTearDown(dio.close);
      Future<void> tag() => MetadataTagger.embedMetadata(
        filePath: f.path,
        track: sample,
        lyrics: '[00:01]测试',
        dio: dio,
        fillMissingOnly: true,
      );
      await tag();
      expect(await MetadataTagger.missingFileFields(f), isEmpty);
      final tagged = await f.readAsBytes();
      await tag();
      expect(await f.readAsBytes(), tagged);
      expect(calls, [
        '${sample.coverUrl}?param=300y300',
        if (fallback) sample.coverUrl,
      ]);
      expect(latin1.decode(tagged), contains('APIC'));
    });
  }
  test(
    'catalogue fills gaps for the same id and keeps original timed lyrics',
    () async {
      final source = SongMetadataSources();
      final base = Track.fromJson({
        ...sample.toJson(),
        'album': '',
        'coverUrl': null,
      });
      final res = await source.resolve(
        base,
        needCover: true,
        needAlbum: true,
        originalLyrics: () async => '[00:01]测试',
        catalogue: () async => [
          Track.fromJson({...sample.toJson(), 'songId': '2', 'album': '另一版本'}),
          sample,
        ],
      );
      expect(res.track.album, sample.album);
      expect(res.track.coverUrl, sample.coverUrl);
      expect(res.lyrics, '[00:01]测试');
      for (final id in ['qq', 'kugou', 'bodian', 'soda', 'netease', 'kuwo']) {
        expect(
          SongMetadataSources.hasOriginalLyrics(
            Track.fromJson({...sample.toJson(), 'platformId': id}),
          ),
          isTrue,
        );
      }
    },
  );
}
