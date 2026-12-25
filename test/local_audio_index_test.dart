import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/models/sync_target.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/services/local_audio_index.dart';

void main() {
  test('index skips excluded trees and reuses matching songs', () async {
    final root = await Directory.systemTemp.createTemp(
      'music_sync_index_test_',
    );
    addTearDown(() => root.delete(recursive: true));
    final excluded = await Directory('${root.path}/excluded').create();
    final nested = await Directory('${root.path}/music/disc')
        .create(recursive: true);
    final audio = await File('${nested.path}/Artist - Song.mp3')
        .writeAsBytes([1]);
    await File('${excluded.path}/Artist - Song.mp3').writeAsBytes([2]);
    final index = await LocalAudioIndex.scan(
      root.path,
      excludedRoots: [excluded.path],
    );
    final checked = <String>[];
    final found = await index!.find(
      const Track(
        platformId: 'test',
        songId: '1',
        title: 'Song',
        artists: ['Artist'],
      ),
      '{artist} - {title}',
      (_) => true,
      (file) async {
        checked.add(file.path);
        return true;
      },
    );
    expect(found?.path, audio.path);
    expect(checked, [audio.path]);
  });

  test(
    'cancelled indexing exits without silently falling back to downloads',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'music_sync_cancel_index_',
      );
      addTearDown(() => root.delete(recursive: true));
      final token = SyncCancelToken()..cancel();
      await expectLater(
        LocalAudioIndex.scan(root.path, cancelToken: token),
        throwsA(isA<SyncCancelledException>()),
      );
    },
  );
}
