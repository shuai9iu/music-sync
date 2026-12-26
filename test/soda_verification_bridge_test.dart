import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/platform/music_platform.dart';
import 'package:music_sync/core/services/soda_verification_bridge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('loopback verification bridge serves assets and gated routes', () async {
    HttpOverrides.global = null;
    final requests = <Map<String, dynamic>>[];
    final bridge = await SodaVerificationBridge.start(
      decision: const {
        'verify_ways': [
          {'verify_way': 'mobile_sms_verify'},
        ],
      },
      generalParams: const {'aid': '386088', 'msToken': 'fixture'},
      requestHandler: (request) async {
        requests.add(request);
        return {
          'status': 200,
          'body': '{"ok":true}',
          'responseURL': request['url'].toString(),
          'headers': 'content-type: application/json',
        };
      },
      completeHandler: () async =>
          const QrPollResult(status: QrLoginStatus.confirmed, message: '登录成功'),
    );
    addTearDown(bridge.close);
    final client = HttpClient();
    addTearDown(() => client.close(force: true));

    Future<Map<String, dynamic>> post(
      String path,
      Map<String, dynamic> body,
    ) async {
      final request = await client.postUrl(
        Uri.parse('http://127.0.0.1:${bridge.pageUri.port}$path'),
      );
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode(body));
      final response = await request.close();
      final raw = await utf8.decoder.bind(response).join();
      return jsonDecode(raw) as Map<String, dynamic>;
    }

    final page = await client.getUrl(bridge.pageUri);
    final pageResponse = await page.close();
    final html = await utf8.decoder.bind(pageResponse).join();
    expect(pageResponse.statusCode, 200);
    expect(html, contains('qishuiSecondVerify'));

    final start = await post('/admin/qr/qishui/verify/start', {
      'key': bridge.key,
    });
    final startData = start['data'] as Map<String, dynamic>;
    expect(startData['generalParams'], containsPair('aid', '386088'));

    final proxied = await post('/admin/qr/qishui/verify/request', {
      'key': bridge.key,
      'request': {
        'method': 'POST',
        'url': 'https://api.qishui.com/passport/web/send_code/',
        'headers': {'Content-Type': 'application/x-www-form-urlencoded'},
        'body': 'type=22',
      },
    });
    expect(proxied['status'], 200);
    expect(requests, hasLength(1));

    final complete = await post('/admin/qr/qishui/verify/complete', {
      'key': bridge.key,
    });
    expect(complete['success'], isTrue);
    final result = await bridge.completion;
    expect(result.status, QrLoginStatus.confirmed);

    final denied = await post('/admin/qr/qishui/verify/start', {
      'key': 'wrong',
    });
    expect(denied['success'], isFalse);
  });
}
