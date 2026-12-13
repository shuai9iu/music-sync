import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:pointycastle/export.dart';

class NeteaseCrypto {
  static final Uint8List _eapiKey =
      Uint8List.fromList(utf8.encode('e82ckenh8dichen8'));
  static final Uint8List _weapiPresetKey =
      Uint8List.fromList(utf8.encode('0CoJUm6Qyw8W8jud'));
  static final Uint8List _weapiIv =
      Uint8List.fromList(utf8.encode('0102030405060708'));
  static const String _weapiModHex =
      'e0b509f6259df8642dbc35662901477df22677ec152b5ff68ace615bb7b72515'
      '2b3ab17a876aea8a5aa76d2e417629ec4ee341f56135fccf695280104e0312ec'
      'bda92557c93870114af6c9d05c4f7f0c3685b7a46bee255932575cce10b424d8'
      '13cfe4875d3e82047b97ddef52741d546b8e289dc6935b3ece0462db0a22b8e7';
  static const String _eapiSeparator = '-36cd479b6b5-';
  static final Uint8List _anonymousKey =
      Uint8List.fromList(utf8.encode(r'3go8&$8*3*3h0k(2)2'));

  static String _aes128CbcBase64(String plain, Uint8List key) {
    final cipher = PaddedBlockCipherImpl(
      PKCS7Padding(),
      CBCBlockCipher(AESEngine()),
    )..init(
        true,
        PaddedBlockCipherParameters<ParametersWithIV<KeyParameter>, Null>(
          ParametersWithIV<KeyParameter>(KeyParameter(key), _weapiIv),
          null,
        ),
      );
    final out = cipher.process(Uint8List.fromList(utf8.encode(plain)));
    return base64Encode(out);
  }

  static ({String params, String encSecKey}) weapiParams(String jsonText) {
    const chars =
        'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';
    final rng = Random.secure();
    final secret = List.generate(
      16,
      (_) => chars[rng.nextInt(chars.length)],
    ).join();

    final first = _aes128CbcBase64(jsonText, _weapiPresetKey);
    final params = _aes128CbcBase64(
      first,
      Uint8List.fromList(utf8.encode(secret)),
    );

    final reversedHex = secret.codeUnits.reversed
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
    final m = BigInt.parse(reversedHex, radix: 16);
    final mod = BigInt.parse(_weapiModHex, radix: 16);
    final c = m.modPow(BigInt.from(65537), mod);
    final encSecKey = c.toRadixString(16).padLeft(256, '0');
    return (params: params, encSecKey: encSecKey);
  }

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
