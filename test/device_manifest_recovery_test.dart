import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/services/device_manifest.dart';
import 'package:music_sync/core/services/device_storage.dart';

void main() {
  test('salvages complete tracks from a partially damaged backup', () async {
    final temp = await Directory.systemTemp.createTemp('music-sync-manifest-');
    addTearDown(() => temp.delete(recursive: true));
    final valid = jsonEncode({
      'version': 3,
      'name': '测试',
      'playlists': [
        {
          'platformId': 'test',
          'playlistId': '1',
          'title': '歌单',
          'track_ids': ['test:1', 'test:2', 'test:3'],
        },
      ],
      'tracks': {
        'test:1': {'filename': 'a.mp3', 'title': 'A'},
        'test:2': {'filename': 'b.mp3', 'title': 'B'},
        'test:3': {'filename': 'c.mp3', 'title': 'C'},
      },
    });
    final cut = valid.lastIndexOf('"test:3"');
    await File('${temp.path}/.music-sync.json')
        .writeAsBytes([0x85, 0x03, 0x20, 0x00]);
    await File('${temp.path}/.music-sync.json.bak').writeAsBytes([
      ...utf8.encode(valid.substring(0, cut + 10)),
      0x85,
      0x03,
      0x20,
      0x00,
    ]);

    final manifest = await DeviceManifest.load(DeviceFolder(temp.path));
    expect(manifest.recovered, isTrue);
    expect(manifest.readOnly, isFalse);
    final tracks = manifest.data['tracks'] as Map;
    expect(tracks.keys, containsAll(['test:1', 'test:2']));
  });
}
