import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/app/app_state.dart';
import 'package:music_sync/core/models/audio_quality.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/services/config_store.dart';
import 'package:music_sync/main.dart';
import 'package:music_sync/platforms/netease/netease_crypto.dart';
import 'package:music_sync/platforms/soda/soda_decryptor.dart';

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
    final filename = track.formatFilename('{artist} - {title} [{id}]', 'flac');
    expect(filename, 'Artist_A, Artist_B - Hello_ World_Test_ [12345].flac');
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
}
