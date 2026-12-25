import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:m3e_collection/m3e_collection.dart';
import 'package:music_sync/app/app_state.dart';
import 'package:music_sync/app/theme.dart';
import 'package:music_sync/core/models/audio_quality.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/services/config_store.dart';
import 'package:music_sync/core/services/device_sync_service.dart';
import 'package:music_sync/core/services/update_service.dart';
import 'package:music_sync/core/utils/audio_integrity.dart';
import 'package:music_sync/main.dart';
import 'package:music_sync/platforms/kugou/kugou_platform.dart';
import 'package:music_sync/platforms/netease/netease_crypto.dart';
import 'package:music_sync/platforms/soda/soda_decryptor.dart';
import 'package:music_sync/ui/widgets/expressive_shapes.dart';

void main() {
  test('NeteaseCrypto eapiParams roundtrip', () {
    const path = '/api/song/enhance/player/url/v1';
    const json = '{"ids":"[347230]","level":"jymaster","encodeType":"flac"}';
    final hex = NeteaseCrypto.eapiParams(path, json);
    expect(hex, matches(RegExp(r'^[0-9A-F]+$')));

    final decrypted = utf8.decode(
      NeteaseCrypto.aes128EcbDecrypt(NeteaseCrypto.fromHex(hex)),
    );
    final parts = decrypted.split('-36cd479b6b5-');
    expect(parts.length, 3);
    expect(parts[0], path);
    expect(parts[1], json);
    expect(parts[2], NeteaseCrypto.md5Hex('nobody${path}use${json}md5forencrypt'));
  });

  test('NeteaseCrypto anonymousUsername format', () {
    final name = NeteaseCrypto.anonymousUsername('0123456789ABCDEF0123456789ABCDEF');
    final decoded = utf8.decode(base64Decode(name));
    final parts = decoded.split(' ');
    expect(parts.length, 2);
    expect(parts[0], '0123456789ABCDEF0123456789ABCDEF');
    expect(base64Decode(parts[1]).length, 16);
  });

  test('SodaDecryptor detects plaintext containers', () {
    final flac = Uint8List.fromList([...ascii.encode('fLaC'), 0, 0, 0, 0, 0, 0, 0, 0]);
    expect(SodaDecryptor.detectPlaintextContainer(flac), '.flac');

    final mp3 = Uint8List.fromList([...ascii.encode('ID3'), 3, 0, 0, 0, 0, 0, 0, 0, 0]);
    expect(SodaDecryptor.detectPlaintextContainer(mp3), '.mp3');
  });

  test('Track filename formatting sanitizes invalid chars', () {
    const track = Track(
      platformId: 'netease',
      songId: '12345',
      title: 'Hello: World/Test?',
      artists: ['Artist*A', 'Artist"B'],
    );
    final filename = track.formatFilename('{artist} - {title}', 'flac');
    expect(filename, 'Artist_A, Artist_B - Hello_ World_Test_.flac');
  });

  test('AudioQuality fallbackChain orders from requested down to standard', () {
    final chain = AudioQuality.master.fallbackChain();
    expect(chain.first, AudioQuality.master);
    expect(chain.last, AudioQuality.standard);
    expect(chain.length, AudioQuality.values.length);
  });

  testWidgets('MusicSyncApp renders MD3 shell', (tester) async {
    final tempDir = Directory.systemTemp.createTempSync('music_sync_test_');
    addTearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    final state = AppState(configStore: ConfigStore(baseDirectory: tempDir));
    await tester.runAsync(() => state.init());
    await tester.pumpWidget(MusicSyncApp(appState: state));
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Music Sync'), findsOneWidget);
    expect(find.text('网易云音乐'), findsOneWidget);
    expect(find.text('酷狗音乐'), findsOneWidget);
    expect(find.text('汽水音乐'), findsOneWidget);
  });

  test('AudioIntegrity detects corrupted HTML and validates FLAC/MP3 headers',
      () async {
    final tempDir = Directory.systemTemp.createTempSync('audio_integrity_');
    addTearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    final htmlFake = File('${tempDir.path}/bad.mp3')
      ..writeAsStringSync('<html><body>403 Forbidden</body></html>' * 200);
    expect(await AudioIntegrity.isValidAudioFile(htmlFake), isFalse);

    final tiny = File('${tempDir.path}/tiny.flac')
      ..writeAsBytesSync([0x66, 0x4C, 0x61, 0x43, 0x00, 0x01]);
    expect(await AudioIntegrity.isValidAudioFile(tiny), isFalse);

    final validFlac = File('${tempDir.path}/good.flac')
      ..writeAsBytesSync([0x66, 0x4C, 0x61, 0x43, ...List.filled(5000, 1)]);
    expect(await AudioIntegrity.isValidAudioFile(validFlac), isTrue);

    final validMp3 = File('${tempDir.path}/good.mp3')
      ..writeAsBytesSync([0x49, 0x44, 0x33, ...List.filled(5000, 0)]);
    expect(await AudioIntegrity.isValidAudioFile(validMp3), isTrue);
  });

  test('KugouPlatform decodeKrcBytes and parseKrcToLrc extract translations', () {
    final langPayload = base64Encode(utf8.encode(jsonEncode({
      'content': [
        {
          'type': 1,
          'lyricContent': [
            ['你好世界'],
            ['再见'],
          ],
        }
      ],
    })));
    final krcText = '[ti:Test]\n[language:$langPayload]\n'
        '[1000,2000]<0,500,0>Hello <500,500,0>world\n'
        '[3500,1500]<0,500,0>Goodbye\n';

    const key = [64, 71, 97, 119, 94, 50, 116, 71, 81, 54, 49, 45, 206, 210, 110, 105];
    final compressed = zlib.encode(utf8.encode(krcText));
    final encoded = Uint8List(4 + compressed.length);
    encoded.setRange(0, 4, utf8.encode('krc1'));
    for (var i = 0; i < compressed.length; i++) {
      encoded[4 + i] = compressed[i] ^ key[i % key.length];
    }

    final decoded = KugouPlatform.decodeKrcBytes(encoded);
    expect(decoded, isNotNull);
    final parsed = KugouPlatform.parseKrcToLrc(decoded!);
    expect(parsed.hasTranslation, isTrue);
    expect(parsed.lrc, contains('[00:01.00]Hello world'));
    expect(parsed.lrc, contains('[00:01.00]你好世界'));
    expect(parsed.lrc, contains('[00:03.50]Goodbye'));
    expect(parsed.lrc, contains('[00:03.50]再见'));
  });

  test('UpdateService.isNewerVersion compares semver correctly', () {
    expect(UpdateService.isNewerVersion('0.0.2', '0.0.1'), isTrue);
    expect(UpdateService.isNewerVersion('0.1.0', '0.0.9'), isTrue);
    expect(UpdateService.isNewerVersion('1.0.0', '0.9.9'), isTrue);
    expect(UpdateService.isNewerVersion('0.0.1', '0.0.1'), isFalse);
    expect(UpdateService.isNewerVersion('0.0.1', '0.0.2'), isFalse);
    expect(UpdateService.isNewerVersion('0.0.6-beta.5', '0.0.6-beta.4'), isTrue);
    expect(UpdateService.isNewerVersion('0.0.6-beta.10', '0.0.6-beta.9'), isTrue);
    expect(UpdateService.isNewerVersion('0.0.6', '0.0.6-beta.5'), isTrue);
    expect(UpdateService.isNewerVersion('0.0.6-beta.5', '0.0.6'), isFalse);
    expect(UpdateService.isNewerVersion('0.0.6-beta.5+10', '0.0.6-beta.5+9'), isFalse);
  });

  test('UpdateService uses the Flutter build version', () {
    final declaredVersion = RegExp(r'^version: ([^+\s]+)', multiLine: true)
        .firstMatch(File('pubspec.yaml').readAsStringSync())!
        .group(1);
    expect(UpdateService.currentVersion, declaredVersion);
    expect(UpdateService.currentVersion, matches(RegExp(r'^\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?$')));
    expect(UpdateService.currentVersion, isNot('0.0.1'));
  });

  test('UpdateService selects the newest beta release', () {
    final release = UpdateService.latestReleaseFromPayload([
      {'tag_name': 'v0.0.4', 'name': 'Old stable', 'html_url': 'https://example.test/stable'},
      {'tag_name': 'v0.0.6-beta.4', 'name': 'Older beta', 'html_url': 'https://example.test/beta4'},
      {'tag_name': 'v0.0.6-beta.5', 'name': 'Newest beta', 'html_url': 'https://example.test/beta5'},
      {'tag_name': 'v8.0.0-beta.10', 'name': 'Next beta', 'html_url': 'https://example.test/beta10'},
      {'tag_name': 'v9.0.0', 'draft': true, 'name': 'Unpublished draft'},
    ]);

    expect(release?.tagName, 'v8.0.0-beta.10');
    expect(release?.name, 'Next beta');
    expect(release?.htmlUrl, 'https://github.com/shuai9iu/music-sync/releases/tag/v8.0.0-beta.10');
    expect(release?.hasUpdate, isTrue);
  });

  test('UpdateService ignores malformed release responses', () {
    expect(UpdateService.latestReleaseFromPayload('not-json'), isNull);
    expect(UpdateService.latestReleaseFromPayload({'tag_name': 'v1.0.0'}), isNull);
  });

  test('UpdateService parses GitHub Releases Atom fallback', () {
    const atom = '''
<?xml version="1.0" encoding="UTF-8"?>
<feed xmlns="http://www.w3.org/2005/Atom">
  <title>Release notes from music-sync</title>
  <entry>
    <id>tag:github.com,2008:Repository/1494980441/v0.0.6-beta.10</id>
    <link rel="alternate" type="text/html" href="https://github.com/shuai9iu/music-sync/releases/tag/v0.0.6-beta.10"/>
    <title>v0.0.6-beta.10</title>
    <content type="html">&lt;p&gt;Older beta&lt;/p&gt;</content>
  </entry>
  <entry>
    <id>tag:github.com,2008:Repository/1494980441/v0.0.6-beta.11</id>
    <link rel="alternate" type="text/html" href="https://github.com/shuai9iu/music-sync/releases/tag/v0.0.6-beta.11"/>
    <title>v0.0.6-beta.11</title>
    <content type="html">&lt;p&gt;Full Changelog&lt;/p&gt;</content>
  </entry>
  <entry>
    <id>tag:github.com,2008:Repository/1494980441/v0.0.4</id>
    <link rel="alternate" type="text/html" href="https://github.com/shuai9iu/music-sync/releases/tag/v0.0.4"/>
    <title>v0.0.4</title>
    <content type="html">&lt;p&gt;Stable&lt;/p&gt;</content>
  </entry>
</feed>
''';

    final release = UpdateService.latestReleaseFromAtomPayload(atom);
    expect(release?.tagName, 'v0.0.6-beta.11');
    expect(
      release?.htmlUrl,
      'https://github.com/shuai9iu/music-sync/releases/tag/v0.0.6-beta.11',
    );
    expect(release?.body, 'Full Changelog');
  });

  test('ConfigStore recognizes legacy Android default paths', () {
    const oldDownload =
        '/storage/emulated/0/Android/data/dev.musicsync.music_sync/'
        'files/Download/MusicSync';
    const oldRepository = '$oldDownload/Repository';
    expect(ConfigStore.isLegacyAndroidDownloadDirectory(oldDownload), isTrue);
    expect(
      ConfigStore.isLegacyAndroidDownloadDirectory(
        '/storage/emulated/0/Download/MyMusic',
      ),
      isFalse,
    );
    expect(ConfigStore.isLegacyAndroidRepositoryDirectory(oldRepository), isTrue);
    expect(
      ConfigStore.isLegacyAndroidRepositoryDirectory(
        '/storage/emulated/0/Download/MyMusic/Repository',
      ),
      isFalse,
    );
  });

  testWidgets('play button keeps polygon morph instead of falling back to circle', (
    tester,
  ) async {
    Widget buildButton(bool isPlaying) => MaterialApp(
      theme: AppTheme.build(Brightness.light),
      home: Scaffold(
        body: ExpressivePolygonPlayButton(
          size: 70,
          isPlaying: isPlaying,
          onPressed: () {},
        ),
      ),
    );

    ExpressivePolygonShapeBorder currentShape() {
      final material = tester.widget<Material>(
        find.descendant(
          of: find.byType(ExpressivePolygonPlayButton),
          matching: find.byType(Material),
        ),
      );
      return material.shape! as ExpressivePolygonShapeBorder;
    }

    await tester.pumpWidget(buildButton(false));
    final paused = currentShape();
    expect(paused.progress, closeTo(0, 0.001));
    expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);

    final pausedPath = paused.morph.toPath(progress: 0);
    final circlePath = MaterialShapes.circle.toPath();
    final pausedMetric = pausedPath.computeMetrics().first;
    final circleMetric = circlePath.computeMetrics().first;
    var maxDelta = 0.0;
    for (var index = 0; index < 24; index++) {
      final t = index / 24;
      final p1 = pausedMetric.getTangentForOffset(pausedMetric.length * t)!.position;
      final p2 = circleMetric.getTangentForOffset(circleMetric.length * t)!.position;
      final delta = (p1 - p2).distance;
      if (delta > maxDelta) maxDelta = delta;
    }
    expect(maxDelta, greaterThan(0.02));

    await tester.pumpWidget(buildButton(true));
    await tester.pump(const Duration(milliseconds: 500));
    expect(currentShape().progress, closeTo(1, 0.001));
    expect(find.byIcon(Icons.pause_rounded), findsOneWidget);
  });

  test('DeviceSyncService.salvageCorruptedManifest recovers intact entries', () {
    const truncated = '''
{
  "version": 2,
  "target_id": "t_123",
  "name": "My MP3",
  "format": "mp3_192",
  "playlists": [
    {"platformId": "netease", "playlistId": "999", "title": "Favorites"}
  ],
  "tracks": {
    "netease_111": {
      "filename": "Artist A - Song A.mp3",
      "format": "mp3_192",
      "size": 4567890
    },
    "qq_222": {
      "filename": "Artist B - Song B.mp3",
      "format": "mp3_192"
    },
    "kugou_333": {
      "filename": "Broken''' '\x00\x00';
    final salvaged = DeviceSyncService.salvageCorruptedManifest(truncated);
    expect(salvaged['target_id'], 't_123');
    expect(salvaged['name'], 'My MP3');
    expect(salvaged['format'], 'mp3_192');
    expect((salvaged['playlists'] as List).length, 1);
    final tracks = salvaged['tracks'] as Map<String, dynamic>;
    expect(tracks.containsKey('netease_111'), isTrue);
    expect(tracks.containsKey('qq_222'), isTrue);
    expect(tracks.containsKey('kugou_333'), isFalse);
  });
}
