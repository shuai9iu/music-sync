import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:pointycastle/export.dart';

class XeapiPublicKey {
  const XeapiPublicKey({
    required this.version,
    required this.publicKey,
    required this.sk,
  });

  final String version;
  final Uint8List publicKey;
  final String sk;

  bool get isValid {
    if (version.isEmpty || utf8.encode(version).length > 64) return false;
    if (publicKey.length != 32) return false;
    if (sk.isEmpty || utf8.encode(sk).length > 1024) return false;
    return !NeteaseXeapi.hasControl(sk);
  }

  Map<String, dynamic> toJson() => {
    'version': version,
    'publicKey': base64Encode(publicKey),
    'sk': sk,
  };

  static XeapiPublicKey? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final version = raw['version']?.toString() ?? '';
    final sk = raw['sk']?.toString() ?? '';
    Uint8List publicKey;
    try {
      publicKey = base64Decode(raw['publicKey']?.toString() ?? '');
    } catch (_) {
      return null;
    }
    final key = XeapiPublicKey(version: version, publicKey: publicKey, sk: sk);
    return key.isValid ? key : null;
  }
}

class XeapiSessionKey {
  const XeapiSessionKey({required this.id, required this.key});

  final String id;
  final String key;

  bool get isValid =>
      id.isNotEmpty &&
      id.length <= 256 &&
      const [16, 24, 32].contains(utf8.encode(key).length);
}

class NeteaseXeapi {
  static final Uint8List _staticKey = Uint8List.fromList(
    _hexToBytes(
      'ab1d5a430f6bb04a3f01e81ddd72bd916d5ce591248ac128714806d7f8fb1b84',
    ),
  );
  static const String _signKey =
      'mUHCwVNWJbunMqAHf5MImuirT6plvs6VSFW62MGHstFQxhBGdEoIhLItH3djc4+FB/OKty3+lL2rGeoFBpVe5g==';
  static const String _anonymousXorKey = r'3go8&$8*3*3h0k(2)2';
  static final BigInt _prime = (BigInt.one << 255) - BigInt.from(19);

  static bool hasControl(String value) {
    for (final code in value.codeUnits) {
      if (code < 0x20 || code == 0x7f) return true;
    }
    return false;
  }

  static String anonymousUsername(String deviceId) {
    if (deviceId.isEmpty || deviceId.length > 128 || hasControl(deviceId)) {
      return '';
    }
    final id = utf8.encode(deviceId);
    final key = utf8.encode(_anonymousXorKey);
    final xored = Uint8List(id.length);
    for (var i = 0; i < id.length; i++) {
      xored[i] = id[i] ^ key[i % key.length];
    }
    final digest = md5.convert(xored).bytes;
    final inner = base64Encode(digest);
    return base64Encode(utf8.encode('$deviceId $inner'));
  }

  static String signature(String timestamp, String nonce) {
    return base64Encode(
      Hmac(
        sha256,
        utf8.encode(_signKey),
      ).convert(utf8.encode('$timestamp$nonce')).bytes,
    );
  }

  static XeapiPublicKey? decryptServerKey(String encryptedData) {
    if (encryptedData.isEmpty || encryptedData.length > 16 * 1024) return null;
    late Uint8List decoded;
    try {
      decoded = base64Decode(encryptedData);
    } catch (_) {
      return null;
    }
    if (decoded.isEmpty || decoded.length % 16 != 0) return null;
    late Uint8List plaintext;
    try {
      plaintext = aesEcbDecrypt(decoded, _staticKey);
    } catch (_) {
      return null;
    }
    late Object? json;
    try {
      json = jsonDecode(utf8.decode(plaintext));
    } catch (_) {
      return null;
    }
    if (json is! Map) return null;
    final version = json['version']?.toString() ?? '';
    late Uint8List publicKey;
    try {
      publicKey = base64Decode(json['publicKey']?.toString() ?? '');
    } catch (_) {
      return null;
    }
    final key = XeapiPublicKey(
      version: version,
      publicKey: publicKey,
      sk: json['sk']?.toString() ?? '',
    );
    return key.isValid ? key : null;
  }

  static Map<String, String> encodeRequest(
    Map<String, dynamic> body,
    XeapiPublicKey key, {
    XeapiSessionKey? session,
    Uint8List Function(int size)? randomBytes,
  }) {
    if (!key.isValid || (session != null && !session.isValid)) {
      throw const FormatException('XEAPI 协议密钥无效');
    }
    final draw = randomBytes ?? _secureRandomBytes;
    final fields =
        body.entries
            .where((entry) => entry.key != 'e_r')
            .map((entry) => MapEntry(entry.key, _scalar(entry.value)))
            .toList()
          ..sort((a, b) => a.key.compareTo(b.key));
    final form = encodeForm(fields);
    if (form.length > 512 * 1024) {
      throw const FormatException('XEAPI 请求过大');
    }
    final plaintext = jsonEncode({
      'body': base64Encode(utf8.encode(form)),
      'queryString': 'e_r=true',
    });
    final dynamicKey = session == null
        ? draw(16)
        : Uint8List.fromList(utf8.encode(session.key));
    final mask = draw(16);
    final ephemeralPrivate = draw(32);
    final iv = draw(12);
    _requireLength(dynamicKey, 16);
    _requireLength(mask, 16);
    _requireLength(ephemeralPrivate, 32);
    _requireLength(iv, 12);

    final inner = aesEcbEncrypt(
      Uint8List.fromList(utf8.encode(plaintext)),
      _staticKey,
    );
    final transformed = _midTransform(inner, mask);
    final b = aesEcbEncrypt(transformed, dynamicKey);
    final s = _encryptS(dynamicKey, key, ephemeralPrivate, iv);
    final routing = utf8.encode('${key.version}|${session?.id ?? ''}');
    final r = aesEcbEncrypt(Uint8List.fromList(routing), _staticKey);

    return {'B': base64Encode(b), 'S': base64Encode(s), 'R': base64Encode(r)};
  }

  static String encodeForm(Iterable<MapEntry<String, String>> fields) {
    return fields
        .map(
          (entry) =>
              '${encodeFormComponent(entry.key)}=${encodeFormComponent(entry.value)}',
        )
        .join('&');
  }

  static String encodeFormComponent(String value) {
    final bytes = utf8.encode(value);
    const hex = '0123456789ABCDEF';
    final out = StringBuffer();
    for (final byte in bytes) {
      final safe =
          (byte >= 0x61 && byte <= 0x7a) ||
          (byte >= 0x41 && byte <= 0x5a) ||
          (byte >= 0x30 && byte <= 0x39) ||
          byte == 0x2a ||
          byte == 0x2d ||
          byte == 0x2e ||
          byte == 0x5f;
      if (safe) {
        out.writeCharCode(byte);
      } else if (byte == 0x20) {
        out.write('+');
      } else {
        out
          ..write('%')
          ..write(hex[byte >> 4])
          ..write(hex[byte & 0x0f]);
      }
    }
    return out.toString();
  }

  static Uint8List aesEcbEncrypt(Uint8List plaintext, Uint8List key) {
    final cipher =
        PaddedBlockCipherImpl(PKCS7Padding(), ECBBlockCipher(AESEngine()))
          ..init(
            true,
            PaddedBlockCipherParameters<KeyParameter, Null>(
              KeyParameter(key),
              null,
            ),
          );
    return cipher.process(plaintext);
  }

  static Uint8List aesEcbDecrypt(Uint8List ciphertext, Uint8List key) {
    final cipher =
        PaddedBlockCipherImpl(PKCS7Padding(), ECBBlockCipher(AESEngine()))
          ..init(
            false,
            PaddedBlockCipherParameters<KeyParameter, Null>(
              KeyParameter(key),
              null,
            ),
          );
    return cipher.process(ciphertext);
  }

  static Uint8List x25519(Uint8List scalar, Uint8List uCoordinate) {
    _requireLength(scalar, 32);
    _requireLength(uCoordinate, 32);
    final k = Uint8List.fromList(scalar);
    k[0] &= 248;
    k[31] &= 127;
    k[31] |= 64;
    final scalarInt = _fromLittleEndian(k);
    final u =
        _fromLittleEndian(uCoordinate) & ((BigInt.one << 255) - BigInt.one);

    var x1 = u;
    var x2 = BigInt.one;
    var z2 = BigInt.zero;
    var x3 = u;
    var z3 = BigInt.one;
    var swap = BigInt.zero;
    final a24 = BigInt.from(121665);

    void cswap(BigInt condition) {
      if (condition == BigInt.zero) return;
      final tx = x2;
      x2 = x3;
      x3 = tx;
      final tz = z2;
      z2 = z3;
      z3 = tz;
    }

    for (var t = 254; t >= 0; t--) {
      final bit = (scalarInt >> t) & BigInt.one;
      swap ^= bit;
      cswap(swap);
      swap = bit;

      final a = _mod(x2 + z2);
      final aa = _mod(a * a);
      final b = _mod(x2 - z2);
      final bb = _mod(b * b);
      final e = _mod(aa - bb);
      final c = _mod(x3 + z3);
      final d = _mod(x3 - z3);
      final da = _mod(d * a);
      final cb = _mod(c * b);
      x3 = _mod((da + cb) * (da + cb));
      z3 = _mod(x1 * _mod((da - cb) * (da - cb)));
      x2 = _mod(aa * bb);
      z2 = _mod(e * _mod(aa + _mod(a24 * e)));
    }
    cswap(swap);

    final result = _mod(x2 * z2.modPow(_prime - BigInt.two, _prime));
    return _toLittleEndian(result, 32);
  }

  static Uint8List x25519PublicKey(Uint8List privateKey) {
    final base = Uint8List(32)..[0] = 9;
    return x25519(privateKey, base);
  }

  static Uint8List _encryptS(
    Uint8List dynamicKey,
    XeapiPublicKey key,
    Uint8List ephemeralPrivate,
    Uint8List iv,
  ) {
    final ephemeralPublic = x25519PublicKey(ephemeralPrivate);
    final shared = x25519(ephemeralPrivate, key.publicKey);
    if (shared.every((byte) => byte == 0)) {
      throw const FormatException('XEAPI 共享密钥无效');
    }
    final prk = Hmac(sha256, Uint8List(32)).convert(shared).bytes;
    final digestInput = Uint8List(ephemeralPublic.length + 1)
      ..setAll(0, ephemeralPublic)
      ..[ephemeralPublic.length] = 1;
    final okm = Hmac(sha256, prk).convert(digestInput).bytes;
    final aesKey = Uint8List.fromList(okm.take(16).toList());
    final plaintext = utf8.encode(
      '${base64Encode(dynamicKey)}|android|${key.sk}',
    );
    final gcm = GCMBlockCipher(AESEngine())
      ..init(true, AEADParameters(KeyParameter(aesKey), 128, iv, Uint8List(0)));
    final encrypted = gcm.process(Uint8List.fromList(plaintext));
    return Uint8List(ephemeralPublic.length + iv.length + encrypted.length)
      ..setAll(0, ephemeralPublic)
      ..setAll(ephemeralPublic.length, iv)
      ..setAll(ephemeralPublic.length + iv.length, encrypted);
  }

  static Uint8List _midTransform(Uint8List ciphertext, Uint8List mask) {
    final xored = Uint8List(ciphertext.length);
    for (var i = 0; i < ciphertext.length; i++) {
      xored[i] = ciphertext[i] ^ mask[i & 0x0f];
    }
    final encoded = base64Encode(xored);
    final rotation = (mask[0] & 0x0f) % encoded.length;
    final rotated =
        encoded.substring(rotation) + encoded.substring(0, rotation);
    return Uint8List.fromList([...mask, ...utf8.encode(rotated)]);
  }

  static String _scalar(Object? value) {
    if (value is String) return value;
    if (value is bool) return value ? 'true' : 'false';
    if (value is int) return value.toString();
    if (value is num && value == value.truncateToDouble()) {
      return value.toInt().toString();
    }
    throw const FormatException('XEAPI 字段只支持字符串、布尔值和整数');
  }

  static Uint8List _secureRandomBytes(int size) {
    final random = Random.secure();
    return Uint8List.fromList(
      List<int>.generate(size, (_) => random.nextInt(256)),
    );
  }

  static void _requireLength(Uint8List bytes, int expected) {
    if (bytes.length != expected) {
      throw const FormatException('XEAPI 随机数据长度异常');
    }
  }

  static BigInt _mod(BigInt value) {
    final result = value % _prime;
    return result.sign < 0 ? result + _prime : result;
  }

  static BigInt _fromLittleEndian(Uint8List bytes) {
    var result = BigInt.zero;
    for (var i = bytes.length - 1; i >= 0; i--) {
      result = (result << 8) | BigInt.from(bytes[i]);
    }
    return result;
  }

  static Uint8List _toLittleEndian(BigInt value, int length) {
    final out = Uint8List(length);
    var current = value;
    for (var i = 0; i < length; i++) {
      out[i] = (current & BigInt.from(0xff)).toInt();
      current >>= 8;
    }
    return out;
  }

  static Uint8List _hexToBytes(String value) {
    final out = Uint8List(value.length ~/ 2);
    for (var i = 0; i < out.length; i++) {
      out[i] = int.parse(value.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return out;
  }
}
