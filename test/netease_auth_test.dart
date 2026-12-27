import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/platform/music_platform.dart';
import 'package:music_sync/core/services/portable_session_token.dart';
import 'package:music_sync/platforms/netease/netease_crypto.dart';
import 'package:music_sync/platforms/netease/netease_platform.dart';
import 'package:music_sync/platforms/netease/netease_xeapi.dart';

const _encryptedKey =
    '4+hVmeCQwLTgprLInve9fHSNDGu2fQk0eXSJWn0AQwej4hwIPigJPBD8Dppmf+ffzhWn0FTrxRq0zmGbVkri+jEFM3'
    'GCVoc4xtnf2hjsUYggW4Y4rS5k5i1lpQhXxgpJ';

Uint8List _hex(String value) {
  final out = Uint8List(value.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(value.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return out;
}

String _formValue(String body, String name) {
  for (final part in body.split('&')) {
    final split = part.indexOf('=');
    if (split <= 0) continue;
    if (Uri.decodeQueryComponent(part.substring(0, split)) == name) {
      return Uri.decodeQueryComponent(part.substring(split + 1));
    }
  }
  return '';
}

Map<String, dynamic> _decodeEapi(String requestBody) {
  final encoded = requestBody.substring('params='.length);
  final plain = utf8.decode(
    NeteaseCrypto.aes128EcbDecrypt(
      Uint8List.fromList(NeteaseCrypto.fromHex(encoded)),
    ),
  );
  final parts = plain.split('-36cd479b6b5-');
  expect(parts, hasLength(3));
  return (jsonDecode(parts[1]) as Map).map(
    (key, value) => MapEntry(key.toString(), value),
  );
}

Response<dynamic> _jsonResponse(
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
  test('portable export carries the complete NetEase identity', () async {
    final platform = NeteasePlatform(dio: Dio());
    await platform.restoreSession({
      'deviceId': '0123456789ABCDEF0123456789ABCDEF',
      'anonymousDeviceId': '0123456789ABCDEF0123456789ABCDEF',
      'anonymousTokenVerified': true,
      'cookies': {
        'MUSIC_U': 'account-u',
        'MUSIC_A': 'guest-a',
        '__csrf': 'csrf',
        'NMTID': 'nmtid',
      },
      'xeapiKey': {
        'version': 'v7',
        'publicKey': 'eaYx7t4b+cmPEgMs3q3Q56B5OY/HhriMyEbsia+FpRo=',
        'sk': 'sk-test-123',
      },
      'guestBootstrapComplete': true,
    });
    final session = platform.exportSession()!;
    final token = PortableSessionToken.encode(
      platformId: 'netease',
      session: session,
      account: const {'userId': '42'},
    );
    expect(token, startsWith('MS-SESSION-2.'));
    final decoded = PortableSessionToken.decode(token);
    expect(decoded.session['deviceId'], session['deviceId']);
    expect(decoded.session['cookieJar'], isA<List<dynamic>>());
    expect(decoded.session['xeapiKey'], isA<Map>());
    final cookies = decoded.session['cookies'] as Map;
    expect(cookies['MUSIC_U'], 'account-u');
    expect(cookies['MUSIC_A'], 'guest-a');
    expect(cookies['NMTID'], 'nmtid');
  });

  test('EAPI QR login uses the current PC profile and type 3', () async {
    final calls = <Map<String, dynamic>>[];
    final http = Dio();
    addTearDown(http.close);
    http.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          calls.add({
            'uri': options.uri,
            'headers': Map<String, dynamic>.from(options.headers),
            'body': options.data?.toString() ?? '',
          });
          handler.resolve(
            _jsonResponse(options, {'code': 200, 'unikey': 'qr-key'}),
          );
        },
      ),
    );
    final platform = NeteasePlatform(dio: http);
    await platform.restoreSession({
      'deviceId': '0123456789ABCDEF0123456789ABCDEF',
      'anonymousDeviceId': '0123456789ABCDEF0123456789ABCDEF',
      'anonymousTokenVerified': true,
      'cookies': {
        'MUSIC_U': 'account-u',
        'MUSIC_A': 'guest-a',
        '__csrf': 'csrf-value',
        'NMTID': 'nmtid-value',
        '_ntes_nuid': 'nuid-value',
      },
    });

    final session = await platform.startQrLogin();
    expect(session.key, 'qr-key');
    expect(calls, hasLength(1));
    final call = calls.single;
    expect((call['uri'] as Uri).host, 'interfacepc.music.163.com');
    expect((call['uri'] as Uri).path, '/eapi/login/qrcode/unikey');
    final headers = call['headers'] as Map<String, dynamic>;
    expect(
      headers['User-Agent'],
      'NeteaseMusic 9.0.90/5038 (iPhone; iOS 16.2; zh_CN)',
    );
    expect(headers['Cookie'], isNot(contains('MUSIC_U=account-u')));
    expect(headers['Cookie'], contains('MUSIC_A=guest-a'));
    expect(headers['Cookie'], contains('NMTID=nmtid-value'));
    expect(headers['Cookie'], contains('__csrf=csrf-value'));
    expect(headers['Cookie'], contains('appver=3.1.17.204416'));
    expect(headers['Cookie'], contains('versioncode=140'));
    expect(headers['Cookie'], isNot(contains('_ntes_nuid=')));
    expect(headers['Cookie'], isNot(contains('MUSIC_U=')));

    final body = _decodeEapi(call['body'] as String);
    expect(body['type'], 3);
    expect(body['e_r'], false);
    final profile = body['header'] as Map<String, dynamic>;
    expect(
      profile['osver'],
      'Microsoft-Windows-10-Professional-build-19045-64bit',
    );
    expect(profile['appver'], '3.1.17.204416');
    expect(profile['versioncode'], '140');
    expect(profile['NMTID'], 'nmtid-value');
    expect(profile['MUSIC_U'], isNull);
    expect(profile['MUSIC_A'], 'guest-a');
    expect(profile['requestId'], matches(RegExp(r'^\d+_\d{4}$')));

    final exported = platform.exportSession()!;
    expect(exported['identityVersion'], 2);
    expect(exported['cookieJar'], isA<List<dynamic>>());
    expect(exported['cookies'], containsPair('MUSIC_U', 'account-u'));
  });

  test(
    'QR polling uses guest identity and never leaks the logged-in account',
    () async {
      final pollCookies = <String>[];
      final http = Dio();
      addTearDown(http.close);
      http.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            if (options.uri.path == '/eapi/login/qrcode/unikey') {
              handler.resolve(
                _jsonResponse(options, {'code': 200, 'unikey': 'qr-key'}),
              );
              return;
            }
            if (options.uri.path == '/eapi/login/qrcode/client/login') {
              final cookie = options.headers['Cookie']?.toString() ?? '';
              pollCookies.add(cookie);
              expect(cookie, contains('MUSIC_A=guest-a'));
              expect(cookie, isNot(contains('MUSIC_U=account-u')));
              handler.resolve(
                _jsonResponse(options, {'code': 801, 'message': '等待扫码'}),
              );
              return;
            }
            fail('unexpected request ${options.uri}');
          },
        ),
      );
      final platform = NeteasePlatform(dio: http);
      await platform.restoreSession({
        'deviceId': '0123456789ABCDEF0123456789ABCDEF',
        'anonymousDeviceId': '0123456789ABCDEF0123456789ABCDEF',
        'anonymousTokenVerified': true,
        'cookies': {
          'MUSIC_U': 'account-u',
          'MUSIC_A': 'guest-a',
          '__csrf': 'csrf',
          'NMTID': 'nmtid',
        },
      });
      final session = await platform.startQrLogin();
      final result = await platform.pollQrLogin(session);
      expect(result.status, QrLoginStatus.waiting);
      expect(pollCookies, hasLength(1));
      expect(
        (platform.exportSession()!['cookies'] as Map)['MUSIC_U'],
        'account-u',
      );
    },
  );

  test('guest bootstrap uses XEAPI, persists MUSIC_A and reusable key', () async {
    final calls = <String>[];
    final http = Dio();
    addTearDown(http.close);
    http.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          calls.add(options.uri.toString());
          if (options.uri.host == 'interface.music.163.com' &&
              options.uri.path ==
                  '/api/gorilla/anti/crawler/security/key/get') {
            final form = options.data.toString();
            final nonce = _formValue(form, 'nonce');
            final timestamp = _formValue(form, 'timestamp');
            handler.resolve(
              _jsonResponse(options, {
                'code': 200,
                'data': {
                  'encryptedData': _encryptedKey,
                  'signature': NeteaseXeapi.signature(timestamp, nonce),
                  'timestamp': timestamp,
                },
              }),
            );
            return;
          }
          if (options.uri.host == 'interface3.music.163.com' &&
              options.uri.path == '/xeapi/register/anonimous') {
            final headers = Map<String, dynamic>.from(options.headers);
            expect(headers['X-Client-Enc-State'], 'ENCRYPTED');
            expect(headers['x-aeapi'], 'true');
            expect(headers['Cookie'], contains('appver=9.1.65'));
            expect(headers['Cookie'], contains('__csrf='));
            expect(headers['Cookie'], contains('NMTID='));
            handler.resolve(
              Response<dynamic>(
                requestOptions: options,
                statusCode: 200,
                headers: Headers.fromMap({
                  'set-cookie': [
                    'MUSIC_A=anon-token; Domain=.music.163.com; Path=/; Secure',
                  ],
                }),
                data: _hex(
                  'e879bf9ce6ae320a55d1da6ac1d8b823a871f700a5a8fa0ea80d444039c2aa09',
                ),
              ),
            );
            return;
          }
          if (options.uri.path == '/eapi/login/qrcode/unikey') {
            expect((_decodeEapi(options.data.toString()))['type'], 3);
            handler.resolve(
              _jsonResponse(options, {'code': 200, 'unikey': 'guest-qr'}),
            );
            return;
          }
          fail('unexpected request ${options.uri}');
        },
      ),
    );

    final platform = NeteasePlatform(dio: http);
    await platform.restoreSession({
      'deviceId': '0123456789ABCDEF0123456789ABCDEF',
      'anonymousDeviceId': '0123456789ABCDEF0123456789ABCDEF',
      'cookies': {'MUSIC_A': 'unverified-old-token'},
    });
    final session = await platform.startQrLogin();
    expect(session.key, 'guest-qr');
    expect(calls, hasLength(3));
    expect(calls[0], contains('/api/gorilla/anti/crawler/security/key/get'));
    expect(calls[1], contains('/xeapi/register/anonimous'));
    expect(calls[2], contains('/eapi/login/qrcode/unikey'));

    final exported = platform.exportSession()!;
    expect((exported['cookies'] as Map)['MUSIC_A'], 'anon-token');
    expect(exported['anonymousDeviceId'], exported['deviceId']);
    expect(exported['guestBootstrapComplete'], isTrue);
    expect(exported['xeapiKey'], isA<Map<String, dynamic>>());
  });

  test('failed guest bootstrap is not hammered on every QR refresh', () async {
    var keyRequests = 0;
    var qrRequests = 0;
    final http = Dio();
    addTearDown(http.close);
    http.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          if (options.uri.path ==
              '/api/gorilla/anti/crawler/security/key/get') {
            keyRequests++;
            handler.resolve(
              _jsonResponse(options, {'code': 400, 'message': '游客注册过于频繁'}),
            );
            return;
          }
          if (options.uri.path == '/eapi/login/qrcode/unikey') {
            qrRequests++;
            handler.resolve(
              _jsonResponse(options, {'code': 200, 'unikey': 'qr-$qrRequests'}),
            );
            return;
          }
          fail('unexpected request ${options.uri}');
        },
      ),
    );
    final platform = NeteasePlatform(dio: http);
    await platform.restoreSession(null);
    final first = await platform.startQrLogin();
    final second = await platform.startQrLogin();
    expect(first.key, 'qr-1');
    expect(second.key, 'qr-2');
    expect(keyRequests, 1);
    expect(qrRequests, 2);
    expect(second.warning, contains('游客身份初始化失败'));
  });

  test(
    'cached account identity is not trusted without server confirmation',
    () async {
      final http = Dio();
      addTearDown(http.close);
      http.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            handler.resolve(
              _jsonResponse(options, {'code': 200, 'message': 'ok'}),
            );
          },
        ),
      );
      final platform = NeteasePlatform(dio: http);
      await platform.restoreSession({
        'deviceId': '0123456789ABCDEF0123456789ABCDEF',
        'cookies': {'MUSIC_U': 'stale', '__csrf': 'csrf', 'NMTID': 'nmtid'},
        'account': {'platformId': 'netease', 'userId': '7', 'nickname': '旧账号'},
      });
      expect(await platform.refreshAccount(), isNull);
      expect(platform.currentAccount, isNull);
    },
  );

  test(
    'verification URLs stay on NetEase hosts and receive session cookies',
    () async {
      var verifyUrl = 'https://evil.example/verify';
      final http = Dio();
      addTearDown(http.close);
      http.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            handler.resolve(
              _jsonResponse(options, {
                'code': -460,
                'message': '检测到您的网络环境存在风险，请稍后再试',
                'redirectUrl': verifyUrl,
              }),
            );
          },
        ),
      );
      final platform = NeteasePlatform(dio: http);
      await platform.restoreSession({
        'deviceId': '0123456789ABCDEF0123456789ABCDEF',
        'cookies': {
          'MUSIC_U': 'account-u',
          '__csrf': 'csrf',
          'NMTID': 'nmtid',
          '_ntes_nuid': 'nuid',
        },
      });
      expect(platform.browserVerificationCookies()['_ntes_nuid'], 'nuid');
      await expectLater(
        platform.loginWithPassword('13800138000', 'password'),
        throwsA(
          isA<VerificationRequiredException>().having(
            (error) => error.verifyUrl,
            'verifyUrl',
            isNull,
          ),
        ),
      );
      verifyUrl = 'https://qa-yyy.igame.163.com/verify?token=abc';
      await expectLater(
        platform.loginWithPassword('13800138000', 'password'),
        throwsA(
          isA<VerificationRequiredException>().having(
            (error) => error.verifyUrl,
            'verifyUrl',
            isNull,
          ),
        ),
      );
      verifyUrl = 'https://music.163.com/verify?token=abc';
      await expectLater(
        platform.loginWithPassword('13800138000', 'password'),
        throwsA(
          isA<VerificationRequiredException>().having(
            (error) => error.verifyUrl,
            'verifyUrl',
            verifyUrl,
          ),
        ),
      );
    },
  );

  test(
    'risk code 8821 is surfaced without retrying or refreshing QR',
    () async {
      var requests = 0;
      final http = Dio();
      addTearDown(http.close);
      http.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            requests++;
            handler.resolve(
              _jsonResponse(options, {'code': 8821, 'message': '当前登录环境存在安全风险'}),
            );
          },
        ),
      );
      final platform = NeteasePlatform(dio: http);
      await platform.restoreSession({
        'deviceId': '0123456789ABCDEF0123456789ABCDEF',
        'anonymousDeviceId': '0123456789ABCDEF0123456789ABCDEF',
        'anonymousTokenVerified': true,
        'cookies': {
          'MUSIC_U': 'account-u',
          'MUSIC_A': 'guest-a',
          '__csrf': 'csrf',
          'NMTID': 'nmtid',
        },
      });

      await expectLater(
        platform.startQrLogin(),
        throwsA(
          isA<PlatformException>()
              .having((error) => error.code, 'code', '8821')
              .having((error) => error.message, 'message', contains('安全风控')),
        ),
      );
      expect(requests, 1);
      final exported = platform.exportSession()!;
      expect((exported['cookies'] as Map)['MUSIC_U'], 'account-u');
    },
  );

  test(
    '50000005 refreshes the guest identity and retries polling once',
    () async {
      var pollCount = 0;
      var anonymousCount = 0;
      final http = Dio();
      addTearDown(http.close);
      http.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            if (options.uri.path == '/eapi/login/qrcode/client/login') {
              pollCount++;
              if (pollCount == 1) {
                handler.resolve(
                  _jsonResponse(options, {
                    'code': 50000005,
                    'message': '当前设备身份无效',
                  }),
                );
              } else {
                handler.resolve(
                  _jsonResponse(options, {'code': 801, 'message': '等待扫码'}),
                );
              }
              return;
            }
            if (options.uri.path ==
                '/api/gorilla/anti/crawler/security/key/get') {
              final form = options.data.toString();
              final nonce = _formValue(form, 'nonce');
              final timestamp = _formValue(form, 'timestamp');
              handler.resolve(
                _jsonResponse(options, {
                  'code': 200,
                  'data': {
                    'encryptedData': _encryptedKey,
                    'signature': NeteaseXeapi.signature(timestamp, nonce),
                    'timestamp': timestamp,
                  },
                }),
              );
              return;
            }
            if (options.uri.path == '/xeapi/register/anonimous') {
              anonymousCount++;
              handler.resolve(
                Response<dynamic>(
                  requestOptions: options,
                  statusCode: 200,
                  headers: Headers.fromMap({
                    'set-cookie': [
                      'MUSIC_A=refreshed-anon; Domain=.music.163.com; Path=/; Secure',
                    ],
                  }),
                  data: _hex(
                    'e879bf9ce6ae320a55d1da6ac1d8b823a871f700a5a8fa0ea80d444039c2aa09',
                  ),
                ),
              );
              return;
            }
            fail('unexpected request ${options.uri}');
          },
        ),
      );
      final platform = NeteasePlatform(dio: http);
      await platform.restoreSession({
        'deviceId': '0123456789ABCDEF0123456789ABCDEF',
        'anonymousDeviceId': '0123456789ABCDEF0123456789ABCDEF',
        'anonymousTokenVerified': true,
        'cookies': {
          'MUSIC_A': 'stale-anon',
          '__csrf': 'csrf',
          'NMTID': 'nmtid',
        },
        'guestBootstrapComplete': true,
      });
      final result = await platform.pollQrLogin(
        const QrLoginSession(key: 'qr-key', qrContent: 'qr'),
      );
      expect(result.status, QrLoginStatus.waiting);
      expect(pollCount, 2);
      expect(anonymousCount, 1);
      expect(
        (platform.exportSession()!['cookies'] as Map)['MUSIC_A'],
        'refreshed-anon',
      );
    },
  );

  test('QR 803 is not accepted until account identity is verified', () async {
    final paths = <String>[];
    final http = Dio();
    addTearDown(http.close);
    http.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          paths.add(options.uri.path);
          if (options.uri.path == '/eapi/login/qrcode/client/login') {
            expect((_decodeEapi(options.data.toString()))['type'], 3);
            handler.resolve(
              _jsonResponse(options, {
                'code': 803,
                'cookie': 'MUSIC_U=new-account; Domain=.music.163.com; Path=/',
              }),
            );
            return;
          }
          if (options.uri.path == '/weapi/w/nuser/account/get') {
            handler.resolve(
              _jsonResponse(options, {
                'code': 200,
                'profile': {'userId': 42, 'nickname': '测试账号', 'avatarUrl': ''},
                'account': {'vipType': 11},
              }),
            );
            return;
          }
          fail('unexpected request ${options.uri}');
        },
      ),
    );
    final platform = NeteasePlatform(dio: http);
    await platform.restoreSession({
      'deviceId': '0123456789ABCDEF0123456789ABCDEF',
      'anonymousDeviceId': '0123456789ABCDEF0123456789ABCDEF',
      'anonymousTokenVerified': true,
      'cookies': {'MUSIC_A': 'guest-token', '__csrf': 'csrf', 'NMTID': 'nmtid'},
      'guestBootstrapComplete': true,
    });
    final result = await platform.pollQrLogin(
      const QrLoginSession(key: 'qr-key', qrContent: 'qr'),
    );
    expect(result.status, QrLoginStatus.confirmed);
    expect(paths, [
      '/eapi/login/qrcode/client/login',
      '/weapi/w/nuser/account/get',
    ]);
    expect(platform.currentAccount?.userId, '42');
    expect(platform.currentAccount?.isVip, isTrue);
  });

  test(
    'QR 803 harvests redirected login cookies before identity check',
    () async {
      String? accountCookie;
      final http = Dio();
      addTearDown(http.close);
      http.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            if (options.uri.path == '/eapi/login/qrcode/client/login') {
              handler.resolve(
                _jsonResponse(options, {
                  'code': 803,
                  'redirect_url': 'https://music.163.com/qr/finish',
                }),
              );
              return;
            }
            if (options.uri.host == 'music.163.com' &&
                options.uri.path == '/qr/finish') {
              handler.resolve(
                Response<dynamic>(
                  requestOptions: options,
                  statusCode: 302,
                  headers: Headers.fromMap({
                    'location': ['https://music.163.com/qr/done'],
                    'set-cookie': [
                      'MUSIC_U=redirected-u; Domain=.music.163.com; Path=/; Secure; HttpOnly',
                    ],
                  }),
                ),
              );
              return;
            }
            if (options.uri.path == '/weapi/w/nuser/account/get') {
              accountCookie = options.headers['Cookie']?.toString() ?? '';
              handler.resolve(
                _jsonResponse(options, {
                  'code': 200,
                  'profile': {'userId': 77, 'nickname': '扫码账号'},
                }),
              );
              return;
            }
            fail('unexpected request ${options.uri}');
          },
        ),
      );
      final platform = NeteasePlatform(dio: http);
      await platform.restoreSession({
        'deviceId': '0123456789ABCDEF0123456789ABCDEF',
        'anonymousDeviceId': '0123456789ABCDEF0123456789ABCDEF',
        'anonymousTokenVerified': true,
        'cookies': {'MUSIC_A': 'guest', '__csrf': 'csrf', 'NMTID': 'nmtid'},
      });
      final result = await platform.pollQrLogin(
        const QrLoginSession(key: 'qr-key', qrContent: 'qr'),
      );
      expect(result.status, QrLoginStatus.confirmed);
      expect(accountCookie, contains('MUSIC_U=redirected-u'));
      expect(
        (platform.exportSession()!['cookies'] as Map)['MUSIC_U'],
        'redirected-u',
      );
    },
  );

  test('cookie login rolls back when the full identity is rejected', () async {
    final http = Dio();
    addTearDown(http.close);
    final seenCookies = <String>[];
    http.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          expect(options.uri.path, '/weapi/w/nuser/account/get');
          final cookie = options.headers['Cookie']?.toString() ?? '';
          seenCookies.add(cookie);
          if (seenCookies.length == 1) {
            expect(cookie, contains('MUSIC_U=bad'));
          }
          if (cookie.contains('MUSIC_U=bad')) {
            handler.resolve(
              _jsonResponse(options, {'code': 301, 'message': '需要登录'}),
            );
          } else {
            handler.resolve(
              _jsonResponse(options, {
                'code': 200,
                'profile': {'userId': 7, 'nickname': '旧账号'},
              }),
            );
          }
        },
      ),
    );
    final platform = NeteasePlatform(dio: http);
    await platform.restoreSession({
      'deviceId': '0123456789ABCDEF0123456789ABCDEF',
      'cookies': {
        'MUSIC_U': 'good',
        '__csrf': 'old-csrf',
        'NMTID': 'old-nmtid',
      },
    });
    await platform.restoreSession(platform.exportSession());
    await expectLater(
      platform.loginWithCookie('MUSIC_U=bad; __csrf=new-csrf; NMTID=new-nmtid'),
      throwsA(isA<PlatformException>()),
    );
    expect(seenCookies, isNotEmpty);
    expect(seenCookies.first, contains('MUSIC_U=bad'));
    final exported = platform.exportSession()!;
    expect((exported['cookies'] as Map)['MUSIC_U'], 'good');
    expect((exported['cookies'] as Map)['__csrf'], 'old-csrf');
    expect((exported['cookies'] as Map)['NMTID'], 'old-nmtid');
  });
}
