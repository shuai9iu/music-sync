import 'dart:convert';

import 'package:crypto/crypto.dart';

class PortableSessionPayload {
  const PortableSessionPayload({
    required this.version,
    required this.platformId,
    required this.session,
    this.account,
  });

  final int version;
  final String platformId;
  final Map<String, dynamic> session;
  final Map<String, dynamic>? account;
}

class PortableSessionToken {
  static const int _currentVersion = 2;
  static const _prefixV1 = 'MS-SESSION-1.';
  static const _prefixV2 = 'MS-SESSION-2.';

  static String encode({
    required String platformId,
    required Map<String, dynamic> session,
    Map<String, dynamic>? account,
  }) {
    final payload = jsonEncode({
      'kind': 'music-sync.session',
      'version': _currentVersion,
      'platformId': platformId,
      'exportedAt': DateTime.now().toUtc().toIso8601String(),
      'session': session,
      'account': account,
    });
    final envelope = jsonEncode({
      'checksum': _checksum(payload),
      'payload': payload,
    });
    return '$_prefixV2${base64UrlEncode(utf8.encode(envelope)).replaceAll('=', '')}';
  }

  static PortableSessionPayload decode(String raw) {
    final token = raw.trim().replaceAll(RegExp(r'\s+'), '');
    final int tokenVersion;
    final String prefix;
    if (token.startsWith(_prefixV2)) {
      tokenVersion = 2;
      prefix = _prefixV2;
    } else if (token.startsWith(_prefixV1)) {
      tokenVersion = 1;
      prefix = _prefixV1;
    } else {
      throw const FormatException('这不是 Music Sync 导出的登录令牌');
    }
    final encoded = token.substring(prefix.length);
    final padded = encoded.padRight((encoded.length + 3) & ~3, '=');
    final dynamic envelope;
    try {
      envelope = jsonDecode(utf8.decode(base64Url.decode(padded)));
    } on FormatException {
      throw const FormatException('登录令牌已损坏或不完整');
    }
    if (envelope is! Map) {
      throw const FormatException('登录令牌格式无效');
    }
    final payloadText = envelope['payload']?.toString() ?? '';
    final checksum = envelope['checksum']?.toString() ?? '';
    if (payloadText.isEmpty || checksum != _checksum(payloadText)) {
      throw const FormatException('登录令牌校验失败，请重新导出');
    }
    final dynamic payload;
    try {
      payload = jsonDecode(payloadText);
    } on FormatException {
      throw const FormatException('登录令牌内容无效');
    }
    if (payload is! Map ||
        payload['kind'] != 'music-sync.session' ||
        payload['version'] != tokenVersion) {
      throw const FormatException('不支持的登录令牌版本');
    }
    final platformId = payload['platformId']?.toString().trim() ?? '';
    final session = payload['session'];
    if (platformId.isEmpty || session is! Map) {
      throw const FormatException('登录令牌缺少平台或会话信息');
    }
    final account = payload['account'];
    return PortableSessionPayload(
      version: tokenVersion,
      platformId: platformId,
      session: session.map((key, value) => MapEntry(key.toString(), value)),
      account: account is Map
          ? account.map((key, value) => MapEntry(key.toString(), value))
          : null,
    );
  }

  static String _checksum(String value) =>
      sha256.convert(utf8.encode(value)).toString();
}
