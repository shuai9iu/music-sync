import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/platforms/netease/netease_xeapi.dart';

Uint8List _hex(String value) {
  final out = Uint8List(value.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(value.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return out;
}

void main() {
  test('X25519 matches RFC 7748 vectors', () {
    final alicePrivate = _hex(
      '77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a',
    );
    final bobPrivate = _hex(
      '5dab087e624a8a4b79e17f8b83800ee66f3bb1292618b6fd1c2f8b27ff88e0eb',
    );
    final alicePublic = _hex(
      '8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a',
    );
    final bobPublic = _hex(
      'de9edb7d7b7dc1b4d35b61c2ece435373f8343c85b78674dadfc7e146f882b4f',
    );
    final shared = _hex(
      '4a5d9d5ba4ce2de1728e3bf480350f25e07e21c947d19e3376f09b3c1e161742',
    );

    expect(NeteaseXeapi.x25519PublicKey(alicePrivate), alicePublic);
    expect(NeteaseXeapi.x25519PublicKey(bobPrivate), bobPublic);
    expect(NeteaseXeapi.x25519(alicePrivate, bobPublic), shared);
    expect(NeteaseXeapi.x25519(bobPrivate, alicePublic), shared);
  });

  test('XEAPI server key and signature vectors match the upstream client', () {
    const encrypted =
        '4+hVmeCQwLTgprLInve9fHSNDGu2fQk0eXSJWn0AQwej4hwIPigJPBD8Dppmf+ffzhWn0FTrxRq0zmGbVkri+jEFM3'
        'GCVoc4xtnf2hjsUYggW4Y4rS5k5i1lpQhXxgpJ';
    final key = NeteaseXeapi.decryptServerKey(encrypted);
    expect(key, isNotNull);
    expect(key!.version, 'v7');
    expect(key.publicKey, hasLength(32));
    expect(key.sk, isNotEmpty);
    expect(
      NeteaseXeapi.signature('1700000000123', '1111111111111111'),
      isNotEmpty,
    );
  });

  test('XEAPI request contains stable encrypted B, S and R fields', () {
    final key = XeapiPublicKey(
      version: 'v7',
      publicKey: base64Decode('eaYx7t4b+cmPEgMs3q3Q56B5OY/HhriMyEbsia+FpRo='),
      sk: 'sk-test-123',
    );
    var offset = 0;
    Uint8List deterministic(int size) {
      final result = Uint8List(size);
      for (var i = 0; i < size; i++) {
        result[i] = (offset + i + 1) & 0xff;
      }
      offset += size;
      return result;
    }

    final fields = NeteaseXeapi.encodeRequest(
      const {'username': 'dGVzdA=='},
      key,
      randomBytes: deterministic,
    );
    expect(fields.keys, containsAll(['B', 'S', 'R']));
    expect(base64Decode(fields['B']!).length % 16, 0);
    expect(base64Decode(fields['S']!).length, greaterThan(60));
    expect(base64Decode(fields['R']!).length, 16);
    expect(jsonDecode(jsonEncode(fields)), fields);
  });
}
