import 'dart:convert';

import 'package:crypto/crypto.dart';

class PortableSessionPayload {
  const PortableSessionPayload({
    required this.platformId,
    required this.session,
    this.account,
  });

  final String platformId;
  final Map<String, dynamic> session;
  final Map<String, dynamic>? account;
}

class PortableSessionToken {
  static const _prefix = 'MS-SESSION-1.';

  static String encode({
    required String platformId,
    required Map<String, dynamic> session,
    Map<String, dynamic>? account,
  }) {
    final payload = jsonEncode({
      'kind': 'music-sync.session',
      'version': 1,
      'platformId': platformId,
      'exportedAt': DateTime.now().toUtc().toIso8601String(),
      'session': session,
      'account': account,
    });
    final envelope = jsonEncode({
      'checksum': _checksum(payload),
      'payload': payload,
    });
    return '$_prefix${base64UrlEncode(utf8.encode(envelope)).replaceAll('=', '')}';
  }

  static PortableSessionPayload decode(String raw) {
    final token = raw.trim().replaceAll(RegExp(r'\s+'), '');
    if (!token.startsWith(_prefix)) {
      throw const FormatException('这不是 Music Sync 导出的登录令牌');
    }
    final encoded = token.substring(_prefix.length);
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
        payload['version'] != 1) {
      throw const FormatException('不支持的登录令牌版本');
    }
    final platformId = payload['platformId']?.toString().trim() ?? '';
    final session = payload['session'];
    if (platformId.isEmpty || session is! Map) {
      throw const FormatException('登录令牌缺少平台或会话信息');
    }
    final account = payload['account'];
    return PortableSessionPayload(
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
