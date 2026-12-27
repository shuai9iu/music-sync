import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/platform/music_platform.dart';
import 'package:music_sync/core/services/portable_session_token.dart';
import 'package:music_sync/platforms/soda/soda_platform.dart';

Response<dynamic> _json(
  RequestOptions options,
  Map<String, dynamic> data, {
  Map<String, List<String>>? headers,
}) {
  return Response<dynamic>(
    requestOptions: options,
    statusCode: 200,
    headers: headers == null ? null : Headers.fromMap(headers),
    data: jsonEncode(data),
  );
}

void main() {
  test('Soda keeps one persistent device identity across QR sessions', () async {
    final queries = <Map<String, String>>[];
    var sequence = 0;
    final http = Dio();
    addTearDown(http.close);
    http.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          queries.add(Map<String, String>.from(options.uri.queryParameters));
          sequence++;
          handler.resolve(
            _json(options, {
              'message': 'success',
              'data': {
                'token': 'qr-$sequence',
                'qrcode_index_url':
                    'https://bff-pc.qishui.com/ucenter_web/app/sdk-next?token=qr-$sequence',
                'is_frontier': true,
                'error_code': 0,
              },
            }),
          );
        },
      ),
    );
    final platform = SodaPlatform(dio: http);
    await platform.restoreSession(null);
    final first = await platform.startQrLogin();
    final second = await platform.startQrLogin();
    expect(first.key, 'qr-1');
    expect(second.key, 'qr-2');
    expect(queries, hasLength(2));
    for (final key in const ['device_id', 'did', 'install_id', 'iid']) {
      expect(queries[0][key], isNotEmpty);
      expect(queries[0][key], queries[1][key]);
    }
    expect(queries[0]['device_id'], matches(RegExp(r'^\d{16}$')));
    expect(queries[0]['install_id'], matches(RegExp(r'^\d{15}$')));

    final exported = platform.exportSession()!;
    expect(exported['identityVersion'], 2);
    expect(exported['deviceId'], queries[0]['device_id']);
    expect(exported['iid'], queries[0]['install_id']);
    expect(exported['fp'], queries[0]['device_id']);
    expect(exported['cookieJar'], isA<List<dynamic>>());
  });

  test(
    'confirmed QR session mirrors critical web cookies to the API host',
    () async {
      String? meCookie;
      final http = Dio();
      addTearDown(http.close);
      http.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            if (options.uri.path.endsWith('/get_qrcode/')) {
              handler.resolve(
                _json(options, {
                  'message': 'success',
                  'data': {
                    'token': 'qr-token',
                    'qrcode_index_url': 'https://bff-pc.qishui.com/ucenter_web/app/sdk-next?token=qr-token',
                    'error_code': 0,
                  },
                }),
              );
              return;
            }
            if (options.uri.path.endsWith('/check_qrconnect/')) {
              handler.resolve(
                _json(options, {
                  'message': 'success',
                  'data': {
                    'error_code': 0,
                    'status': 'confirmed',
                    'redirect_url': 'https://music.douyin.com/landing',
                  },
                }),
              );
              return;
            }
            if (options.uri.host == 'music.douyin.com' &&
                options.uri.path == '/landing') {
              handler.resolve(
                _json(
                  options,
                  const {'ok': true},
                  headers: {
                    'set-cookie': [
                      'sessionid=web-sid; Domain=.douyin.com; Path=/; Secure; HttpOnly',
                    ],
                  },
                ),
              );
              return;
            }
            if (options.uri.path.endsWith('/luna/pc/me')) {
              meCookie = options.headers['Cookie']?.toString() ?? '';
              handler.resolve(
                _json(options, {
                  'status_code': 0,
                  'my_info': {'id': '42', 'nickname': '汽水账号'},
                }),
              );
              return;
            }
            fail('unexpected request ${options.uri}');
          },
        ),
      );
      final platform = SodaPlatform(dio: http);
      final session = await platform.startQrLogin();
      final result = await platform.pollQrLogin(session);
      expect(result.status, QrLoginStatus.confirmed);
      expect(meCookie, contains('sessionid=web-sid'));
    },
  );

  test('portable export carries complete Soda identity and cookies', () async {
    final platform = SodaPlatform(dio: Dio());
    await platform.restoreSession({
      'deviceId': '1234567890123456',
      'iid': '123456789012345',
      'fp': '1234567890123456',
      'sessionId': 'sid-main',
      'cookies': {
        'sessionid': 'sid-main',
        'sessionid_ss': 'sid-ss',
        'sid_guard': 'guard',
        'passport_csrf_token': 'csrf',
      },
    });
    final session = platform.exportSession()!;
    final token = PortableSessionToken.encode(
      platformId: 'soda',
      session: session,
      account: const {'userId': '42'},
    );
    expect(token, startsWith('MS-SESSION-2.'));
    final decoded = PortableSessionToken.decode(token);
    expect(decoded.session['deviceId'], '1234567890123456');
    expect(decoded.session['iid'], '123456789012345');
    expect(decoded.session['fp'], '1234567890123456');
    expect(decoded.session['cookieJar'], isA<List<dynamic>>());
    final cookies = decoded.session['cookies'] as Map;
    expect(cookies['sessionid'], 'sid-main');
    expect(cookies['sessionid_ss'], 'sid-ss');
    expect(cookies['sid_guard'], 'guard');
    expect(cookies['passport_csrf_token'], 'csrf');
  });

  test(
    'Soda token import verification never trusts a cached account',
    () async {
      final http = Dio();
      addTearDown(http.close);
      http.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            handler.reject(
              DioException(
                requestOptions: options,
                type: DioExceptionType.connectionError,
                message: 'offline',
              ),
            );
          },
        ),
      );
      final platform = SodaPlatform(dio: http);
      await platform.restoreSession({
        'deviceId': '1234567890123456',
        'iid': '123456789012345',
        'fp': '1234567890123456',
        'cookies': {'sessionid': 'sid'},
        'account': {'platformId': 'soda', 'userId': '42', 'nickname': '缓存账号'},
      });
      await expectLater(
        platform.verifyRestoredSession(),
        throwsA(isA<DioException>()),
      );
    },
  );

  test(
    'Soda error_code 7 uses cooldown instead of hammering the server',
    () async {
      var pollRequests = 0;
      final http = Dio();
      addTearDown(http.close);
      http.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            if (options.uri.path.endsWith('/get_qrcode/')) {
              handler.resolve(
                _json(options, {
                  'message': 'success',
                  'data': {
                    'token': 'qr-token',
                    'qrcode_index_url': 'https://bff-pc.qishui.com/ucenter_web/app/sdk-next?token=qr-token',
                    'is_frontier': false,
                    'error_code': 0,
                  },
                }),
              );
              return;
            }
            if (options.uri.path.endsWith('/check_qrconnect/')) {
              pollRequests++;
              handler.resolve(
                _json(options, {
                  'message': 'success',
                  'data': {
                    'error_code': 7,
                    'description': '访问太频繁',
                    'status': 'new',
                  },
                }),
              );
              return;
            }
            fail('unexpected request ${options.uri}');
          },
        ),
      );
      final platform = SodaPlatform(dio: http);
      final session = await platform.startQrLogin();
      final first = await platform.pollQrLogin(session);
      final second = await platform.pollQrLogin(session);
      expect(first.status, QrLoginStatus.waiting);
      expect(second.status, QrLoginStatus.waiting);
      expect(pollRequests, 1);
    },
  );

  test('Soda risk code 2156 is shown as a concrete risk error', () async {
    final http = Dio();
    addTearDown(http.close);
    http.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          if (options.uri.path.endsWith('/get_qrcode/')) {
            handler.resolve(
              _json(options, {
                'message': 'success',
                'data': {
                  'token': 'qr-token',
                  'qrcode_index_url': 'https://bff-pc.qishui.com/ucenter_web/app/sdk-next?token=qr-token',
                  'error_code': 0,
                },
              }),
            );
            return;
          }
          handler.resolve(
            _json(options, {
              'message': 'success',
              'data': {
                'error_code': 2156,
                'description': '安全风控',
                'status': 'new',
              },
            }),
          );
        },
      ),
    );
    final platform = SodaPlatform(dio: http);
    final session = await platform.startQrLogin();
    final result = await platform.pollQrLogin(session);
    expect(result.status, QrLoginStatus.failed);
    expect(result.message, contains('触发风控'));
  });
}
