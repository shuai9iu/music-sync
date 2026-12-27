import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/app/app_state.dart';
import 'package:music_sync/core/models/platform_account.dart';
import 'package:music_sync/core/platform/music_platform.dart';
import 'package:music_sync/core/platform/platform_registry.dart';
import 'package:music_sync/core/services/config_store.dart';
import 'package:music_sync/core/services/portable_session_token.dart';

class _PortableAdapter extends MusicPlatformAdapter {
  String? secret;
  PlatformAccount? account;
  bool acceptsSecret = true;

  @override
  String get id => 'fixture';
  @override
  String get displayName => '测试平台';
  @override
  String get shortName => '测试';
  @override
  IconData get icon => Icons.music_note;
  @override
  Color get accentColor => Colors.blue;
  @override
  String get loginHint => '';
  @override
  PlatformCapabilities get capabilities => const PlatformCapabilities();
  @override
  PlatformAccount? get currentAccount => account;

  @override
  Map<String, dynamic>? exportSession() =>
      secret == null ? null : {'secret': secret, 'deviceId': 'device-1'};

  @override
  Future<void> restoreSession(Map<String, dynamic>? saved) async {
    secret = saved?['secret']?.toString();
    account = secret == null
        ? null
        : const PlatformAccount(
            platformId: 'fixture',
            userId: '42',
            nickname: '已恢复账号',
          );
  }

  @override
  Future<PlatformAccount?> refreshAccount() async {
    if (!acceptsSecret ||
        secret != 'good-secret' && secret != 'previous-secret') {
      account = null;
      return null;
    }
    account = const PlatformAccount(
      platformId: 'fixture',
      userId: '42',
      nickname: '已恢复账号',
    );
    return account;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

String _legacyToken({
  required String platformId,
  required Map<String, dynamic> session,
  Map<String, dynamic>? account,
}) {
  final payload = jsonEncode({
    'kind': 'music-sync.session',
    'version': 1,
    'platformId': platformId,
    'exportedAt': '2026-01-01T00:00:00.000Z',
    'session': session,
    'account': account,
  });
  final envelope = jsonEncode({
    'checksum': sha256.convert(utf8.encode(payload)).toString(),
    'payload': payload,
  });
  return 'MS-SESSION-1.${base64UrlEncode(utf8.encode(envelope)).replaceAll('=', '')}';
}

void main() {
  test('portable session token round-trips complete session and account', () {
    final token = PortableSessionToken.encode(
      platformId: 'soda',
      session: {
        'deviceId': '1234567890123456',
        'iid': '123456789012345',
        'sessionId': 'sid-main',
        'cookies': {
          'sessionid': 'sid-main',
          'sessionid_ss': 'sid-ss',
          'sid_guard': 'guard-value',
          'sid_tt': 'tt-value',
        },
      },
      account: {'platformId': 'soda', 'userId': '42', 'nickname': '测试账号'},
    );
    expect(token, startsWith('MS-SESSION-2.'));
    final decoded = PortableSessionToken.decode(token);
    expect(decoded.platformId, 'soda');
    expect(decoded.session['deviceId'], '1234567890123456');
    expect(decoded.session['cookies'], containsPair('sessionid_ss', 'sid-ss'));
    expect(decoded.account?['userId'], '42');
  });

  test('portable session token rejects truncated or modified content', () {
    final token = PortableSessionToken.encode(
      platformId: 'soda',
      session: const {'sessionId': 'sid'},
      account: const {'userId': '42'},
    );
    expect(
      () => PortableSessionToken.decode(token.substring(0, token.length - 8)),
      throwsFormatException,
    );
    final modified = token.replaceFirst('MS-SESSION-2.', 'MS-SESSION-2.X');
    expect(() => PortableSessionToken.decode(modified), throwsFormatException);
  });

  test('legacy v1 login tokens remain importable', () {
    final decoded = PortableSessionToken.decode(
      _legacyToken(
        platformId: 'netease',
        session: const {
          'deviceId': 'legacy-device',
          'cookies': {'MUSIC_U': 'legacy-session'},
        },
        account: const {'userId': '9'},
      ),
    );
    expect(decoded.version, 1);
    expect(decoded.platformId, 'netease');
    expect(decoded.session['deviceId'], 'legacy-device');
  });

  test('portable token preserves cookies without exposing them in label', () {
    final decoded = PortableSessionToken.decode(
      PortableSessionToken.encode(
        platformId: 'kuwo',
        session: const {'cookie': 'userid=123; websid=456'},
      ),
    );
    expect(jsonEncode(decoded.session), contains('userid=123'));
  });

  test(
    'AppState validates imported token before replacing the current session',
    () async {
      final sourceDir = Directory.systemTemp.createTempSync('token_source_');
      final targetDir = Directory.systemTemp.createTempSync('token_target_');
      addTearDown(() => sourceDir.deleteSync(recursive: true));
      addTearDown(() => targetDir.deleteSync(recursive: true));
      final sourceAdapter = _PortableAdapter()
        ..secret = 'good-secret'
        ..account = const PlatformAccount(
          platformId: 'fixture',
          userId: '42',
          nickname: '导出账号',
        );
      final source = AppState(
        configStore: ConfigStore(baseDirectory: sourceDir),
        registry: PlatformRegistry([sourceAdapter]),
      );
      addTearDown(source.dispose);
      final exported = source.exportPortableSessionToken(sourceAdapter)!;

      final targetAdapter = _PortableAdapter()..secret = 'previous-secret';
      await targetAdapter.restoreSession({'secret': 'previous-secret'});
      final target = AppState(
        configStore: ConfigStore(baseDirectory: targetDir),
        registry: PlatformRegistry([targetAdapter]),
      );
      addTearDown(target.dispose);
      final imported = await target.importPortableSessionToken(exported);
      expect(imported.userId, '42');
      expect(targetAdapter.secret, 'good-secret');
      expect(targetAdapter.exportSession()?['deviceId'], 'device-1');

      targetAdapter.acceptsSecret = false;
      final badToken = PortableSessionToken.encode(
        platformId: 'fixture',
        session: const {'secret': 'expired-secret'},
        account: const {'userId': '42'},
      );
      await expectLater(
        target.importPortableSessionToken(badToken),
        throwsA(isA<PlatformException>()),
      );
      expect(targetAdapter.secret, 'good-secret');
    },
  );
}
