import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/platform/music_platform.dart';
import 'package:music_sync/platforms/soda/soda_platform.dart';

void main() {
  test('Soda 2046 challenge completes official verification and keeps full cookies', () async {
    final calls = <Map<String, dynamic>>[];
    final http = Dio();
    addTearDown(http.close);
    http.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          calls.add({
            'path': options.uri.path,
            'query': options.uri.queryParameters,
            'body': options.data?.toString() ?? '',
            'cookie': options.headers['Cookie']?.toString() ?? '',
          });
          if (options.uri.path.endsWith('/get_qrcode/')) {
            handler.resolve(
              Response<dynamic>(
                requestOptions: options,
                statusCode: 200,
                data: jsonEncode({
                  'message': 'success',
                  'data': {
                    'token': 'qr-token',
                    'qrcode_index_url': 'https://bff-pc.qishui.com/light/invoke/scan_login?token=qr-token',
                    'is_frontier': true,
                    'error_code': 0,
                  },
                }),
              ),
            );
            return;
          }
          if (options.uri.path.endsWith('/check_qrconnect/') &&
              !options.uri.queryParameters.containsKey('isResend')) {
            handler.resolve(
              Response<dynamic>(
                requestOptions: options,
                statusCode: 200,
                data: {
                  'message': 'success',
                  'data': {
                    'error_code': 2046,
                    'status': 'scanned',
                    'description': '需要二次验证',
                    'verify_ways': [
                      {
                        'verify_way': 'mobile_sms_verify',
                        'mobile': '138****0000',
                      },
                    ],
                    'biz_params': jsonEncode({
                      'aid': '386088',
                      'scene': 'login',
                    }),
                    'url': 'https://auth.zijieapi.com/verify',
                  },
                },
              ),
            );
            return;
          }
          if (options.uri.path.endsWith('/check_qrconnect/') &&
              options.uri.queryParameters['isResend'] == 'true') {
            handler.resolve(
              Response<dynamic>(
                requestOptions: options,
                statusCode: 200,
                headers: Headers.fromMap({
                  'set-cookie': [
                    'sessionid=sid-main; Path=/; HttpOnly',
                    'sessionid_ss=sid-ss; Path=/',
                    'sid_guard=guard-value; Path=/',
                  ],
                }),
                data: {
                  'message': 'success',
                  'data': {'error_code': 0, 'status': 'confirmed'},
                },
              ),
            );
            return;
          }
          if (options.uri.path.endsWith('/luna/pc/me')) {
            handler.resolve(
              Response<dynamic>(
                requestOptions: options,
                statusCode: 200,
                data: {
                  'status_code': 0,
                  'my_info': {'id': '42', 'nickname': '汽水测试账号', 'is_vip': true},
                },
              ),
            );
            return;
          }
          handler.resolve(
            Response<dynamic>(
              requestOptions: options,
              statusCode: 200,
              data: const <String, dynamic>{},
            ),
          );
        },
      ),
    );

    final platform = SodaPlatform(dio: http);
    final session = await platform.startQrLogin();
    expect(session.key, 'qr-token');
    final challenge = await platform.pollQrLogin(session);
    expect(challenge.status, QrLoginStatus.verificationRequired);
    expect(platform.hasPendingSecondVerification, isTrue);
    expect(challenge.verification?.decision['verify_ways'], isNotEmpty);

    final completed = await platform.completeSecondVerification();
    expect(completed.status, QrLoginStatus.confirmed);
    expect(platform.hasPendingSecondVerification, isFalse);
    final resend = calls.lastWhere(
      (call) =>
          call['path'].toString().endsWith('/check_qrconnect/') &&
          (call['query'] as Map)['isResend'] == 'true',
    );
    expect(resend['body'], contains('aid=386088'));
    expect(resend['body'], contains('scene=login'));

    final exported = platform.exportSession()!;
    final cookies = exported['cookies'] as Map<String, String>;
    expect(cookies['sessionid'], 'sid-main');
    expect(cookies['sessionid_ss'], 'sid-ss');
    expect(cookies['sid_guard'], 'guard-value');
    final me = calls.lastWhere(
      (call) => call['path'].toString().endsWith('/luna/pc/me'),
    );
    expect(me['cookie'], contains('sessionid=sid-main'));
    expect(me['cookie'], contains('sid_guard=guard-value'));
  });

  test(
    'Soda cookie login keeps every exported cookie and rejects wrong session',
    () async {
      var accept = true;
      final cookieHeaders = <String>[];
      final http = Dio();
      addTearDown(http.close);
      http.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            cookieHeaders.add(options.headers['Cookie']?.toString() ?? '');
            handler.resolve(
              Response<dynamic>(
                requestOptions: options,
                statusCode: 200,
                data: accept
                    ? {
                        'status_code': 0,
                        'my_info': {'id': '7', 'nickname': '账号七'},
                      }
                    : {'status_code': 1000016, 'status_msg': '登录状态已失效'},
              ),
            );
          },
        ),
      );
      final platform = SodaPlatform(dio: http);
      final restored = await platform.loginWithCookie(
        'sessionid=a; sessionid_ss=b; sid_guard=c; sid_tt=d',
      );
      expect(restored.userId, '7');
      expect(platform.exportSession()!['cookies'], {
        'sessionid': 'a',
        'sessionid_ss': 'b',
        'sid_guard': 'c',
        'sid_tt': 'd',
      });
      expect(cookieHeaders.single, contains('sessionid_ss=b'));
      expect(cookieHeaders.single, contains('sid_guard=c'));

      accept = false;
      await expectLater(
        platform.loginWithCookie('sessionid=bad'),
        throwsA(isA<PlatformException>()),
      );
      expect(
        platform.exportSession()!['cookies'],
        containsPair('sessionid', 'a'),
      );
    },
  );
}
