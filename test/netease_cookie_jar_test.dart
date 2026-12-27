import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/platforms/netease/netease_cookie_jar.dart';

void main() {
  test(
    'cookie jar keeps domain, path, expiry and cookie values with equals',
    () {
      final jar = NeteaseCookieJar();
      final origin = Uri.parse('https://music.163.com/login');
      jar.applySetCookie(
        'MUSIC_U=abc==; Domain=.music.163.com; Path=/; Secure; HttpOnly',
        origin,
      );
      jar.applySetCookie(
        'NMTID=qr-only; Path=/eapi/login/qrcode; Secure',
        Uri.parse(
          'https://interfacepc.music.163.com/eapi/login/qrcode/client/login',
        ),
      );
      jar.applySetCookie(
        'EXPIRED=gone; Domain=.music.163.com; Path=/; Max-Age=0',
        origin,
      );

      final search = Uri.parse(
        'https://interfacepc.music.163.com/eapi/cloudsearch/pc',
      );
      expect(jar.valueFor('MUSIC_U', search), 'abc==');
      expect(jar.valueFor('NMTID', search), '');
      expect(jar.valueFor('EXPIRED', search), '');
      expect(jar.headerFor(search), contains('MUSIC_U=abc=='));

      final qr = Uri.parse(
        'https://interfacepc.music.163.com/eapi/login/qrcode/client/login',
      );
      expect(jar.valueFor('NMTID', qr), 'qr-only');
    },
  );

  test('cookie jar round-trips complete metadata and legacy values', () {
    final jar = NeteaseCookieJar();
    jar.importCookieText(
      'MUSIC_U=account==; __csrf=csrf-token; NMTID=nmtid-token',
    );
    final encoded = jar.toJson();
    final restored = NeteaseCookieJar();
    expect(restored.restoreJson(encoded), isTrue);
    final uri = Uri.parse('https://music.163.com/weapi/w/nuser/account/get');
    expect(restored.valueFor('MUSIC_U', uri), 'account==');
    expect(restored.valueFor('__csrf', uri), 'csrf-token');
    expect(restored.valueFor('NMTID', uri), 'nmtid-token');
    expect(restored.toValueMap(), containsPair('MUSIC_U', 'account=='));
  });

  test('conflicting matching credentials are never guessed', () {
    final jar = NeteaseCookieJar();
    jar.applySetCookie(
      'MUSIC_U=one; Domain=.music.163.com; Path=/; Secure',
      Uri.parse('https://music.163.com/'),
    );
    jar.applySetCookie(
      'MUSIC_U=two; Domain=.music.163.com; Path=/weapi; Secure',
      Uri.parse('https://music.163.com/'),
    );
    final uri = Uri.parse('https://music.163.com/weapi/w/nuser/account/get');
    expect(jar.valueFor('MUSIC_U', uri), isNull);
    expect(jar.headerFor(uri), isNot(contains('MUSIC_U=')));
  });
}
