import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:pointycastle/export.dart';

class NeteaseCrypto {
  static final Uint8List _eapiKey =
      Uint8List.fromList(utf8.encode('e82ckenh8dichen8'));
  static const String _eapiSeparator = '-36cd479b6b5-';
  static final Uint8List _anonymousKey =
      Uint8List.fromList(utf8.encode(r'3go8&$8*3*3h0k(2)2'));

  static String md5Hex(String input) {
    return md5.convert(utf8.encode(input)).toString();
  }

  static Uint8List aes128EcbEncrypt(Uint8List plain) {
    final cipher = PaddedBlockCipherImpl(
      PKCS7Padding(),
      ECBBlockCipher(AESEngine()),
    )..init(
        true,
        PaddedBlockCipherParameters<KeyParameter, Null>(
          KeyParameter(_eapiKey),
          null,
        ),
      );
    return cipher.process(plain);
  }

  static Uint8List aes128EcbDecrypt(Uint8List encrypted) {
    final cipher = PaddedBlockCipherImpl(
      PKCS7Padding(),
      ECBBlockCipher(AESEngine()),
    )..init(
        false,
        PaddedBlockCipherParameters<KeyParameter, Null>(
          KeyParameter(_eapiKey),
          null,
        ),
      );
    return cipher.process(encrypted);
  }

  static String toUpperHex(Uint8List bytes) {
    final buffer = StringBuffer();
    for (final b in bytes) {
      buffer.write(b.toRadixString(16).padLeft(2, '0').toUpperCase());
    }
    return buffer.toString();
  }

  static Uint8List fromHex(String hex) {
    final clean = hex.trim();
    final result = Uint8List(clean.length ~/ 2);
    for (var i = 0; i < result.length; i++) {
      result[i] = int.parse(clean.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return result;
  }

  /// Builds `params` form value for NetEase `/eapi/...` endpoints.
  static String eapiParams(String apiPath, String jsonBody) {
    final digest = md5Hex('nobody${apiPath}use${jsonBody}md5forencrypt');
    final plain = '$apiPath$_eapiSeparator$jsonBody$_eapiSeparator$digest';
    final encrypted = aes128EcbEncrypt(Uint8List.fromList(utf8.encode(plain)));
    return toUpperHex(encrypted);
  }

  /// Generates anonymous guest registration username (`MUSIC_A`).
  static String anonymousUsername(String deviceId) {
    final idBytes = utf8.encode(deviceId);
    final xored = Uint8List(idBytes.length);
    for (var i = 0; i < idBytes.length; i++) {
      xored[i] = idBytes[i] ^ _anonymousKey[i % _anonymousKey.length];
    }
    final digest = md5.convert(xored).bytes;
    final inner = base64Encode(digest);
    return base64Encode(utf8.encode('$deviceId $inner'));
  }
}
