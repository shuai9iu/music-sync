import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/platforms/soda/soda_cookie_jar.dart';

void main() {
  test('Soda cookie jar keeps official domains, paths and expiry', () {
    final jar = SodaCookieJar();
    final api = Uri.parse(
      'https://api.qishui.com/passport/web/check_qrconnect/',
    );
    jar.applySetCookie(
      'sessionid=abc==; Domain=.qishui.com; Path=/; Secure; HttpOnly; Max-Age=3600',
      api,
    );
    jar.applySetCookie(
      'odin_tt=odin-value; Domain=.qishui.com; Path=/passport; Secure',
      api,
    );
    jar.applySetCookie(
      'expired=gone; Domain=.qishui.com; Path=/; Max-Age=0',
      api,
    );

    final pc = Uri.parse('https://api.qishui.com/luna/pc/me');
    expect(jar.valueFor('sessionid', pc), 'abc==');
    expect(jar.valueFor('odin_tt', pc), '');
    expect(jar.valueFor('expired', pc), '');
    expect(jar.headerFor(pc), contains('sessionid=abc=='));

    final passport = Uri.parse(
      'https://api.qishui.com/passport/web/check_qrconnect/',
    );
    expect(jar.valueFor('odin_tt', passport), 'odin-value');
  });

  test('Soda cookie jar round-trips complete metadata and legacy input', () {
    final jar = SodaCookieJar();
    jar.importCookieText(
      'sessionid=sid==; sessionid_ss=sid-ss; sid_guard=guard; uid_tt_ss=uid',
    );
    final encoded = jar.toJson();
    final restored = SodaCookieJar();
    expect(restored.restoreJson(encoded), isTrue);
    final uri = Uri.parse('https://api.qishui.com/luna/pc/me');
    expect(restored.valueFor('sessionid', uri), 'sid==');
    expect(restored.valueFor('sessionid_ss', uri), 'sid-ss');
    expect(restored.toValueMap(), containsPair('sid_guard', 'guard'));
  });

  test('conflicting Soda session cookies are never guessed', () {
    final jar = SodaCookieJar();
    jar.applySetCookie(
      'sessionid=one; Domain=.qishui.com; Path=/; Secure',
      Uri.parse('https://api.qishui.com/'),
    );
    jar.applySetCookie(
      'sessionid=two; Domain=.qishui.com; Path=/luna; Secure',
      Uri.parse('https://api.qishui.com/'),
    );
    final uri = Uri.parse('https://api.qishui.com/luna/pc/me');
    expect(jar.valueFor('sessionid', uri), isNull);
    expect(jar.headerFor(uri), isNot(contains('sessionid=')));
  });
}
