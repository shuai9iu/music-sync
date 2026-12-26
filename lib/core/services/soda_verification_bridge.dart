import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart' show rootBundle;

import '../platform/music_platform.dart';

typedef SodaVerificationRequestHandler = Future<Map<String, dynamic>> Function(
  Map<String, dynamic> request,
);
typedef SodaVerificationCompleteHandler = Future<QrPollResult> Function();

/// Loopback-only host for Soda's official browser security component.
///
/// The host page is served by the app, while every Passport/XHR request is
/// forwarded back into the same in-memory QR session. This keeps cookies and
/// device identity consistent without embedding credentials in the page.
class SodaVerificationBridge {
  SodaVerificationBridge._(
    this._server,
    this.key,
    this._decision,
    this._generalParams,
    this._requestHandler,
    this._completeHandler,
  ) {
    _server.listen((request) => unawaited(_handle(request)));
  }

  static const _assetNames = {
    'security_host.html': 'text/html; charset=utf-8',
    'react.js': 'text/javascript; charset=utf-8',
    'react-dom.js': 'text/javascript; charset=utf-8',
    'sdk-glue.js': 'text/javascript; charset=utf-8',
    'bdms.js': 'text/javascript; charset=utf-8',
  };

  final HttpServer _server;
  final String key;
  final Map<String, dynamic> _decision;
  final Map<String, String> _generalParams;
  final SodaVerificationRequestHandler _requestHandler;
  final SodaVerificationCompleteHandler _completeHandler;
  final Map<String, String> _assets = {};
  final Completer<QrPollResult> _completion = Completer<QrPollResult>();
  Future<QrPollResult>? _completing;
  bool _closed = false;

  Uri get pageUri => Uri(
    scheme: 'http',
    host: InternetAddress.loopbackIPv4.address,
    port: _server.port,
    path: '/security_host.html',
    queryParameters: {'key': key, 'bridgeRoot': '/admin/qr/qishui/verify'},
  );

  Future<QrPollResult> get completion => _completion.future;

  static Future<SodaVerificationBridge> start({
    required Map<String, dynamic> decision,
    required Map<String, String> generalParams,
    required SodaVerificationRequestHandler requestHandler,
    required SodaVerificationCompleteHandler completeHandler,
  }) async {
    final random = Random.secure();
    final key = base64UrlEncode(
      List<int>.generate(24, (_) => random.nextInt(256)),
    ).replaceAll('=', '');
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.autoCompress = true;
    return SodaVerificationBridge._(
      server,
      key,
      Map<String, dynamic>.from(decision),
      Map<String, String>.from(generalParams),
      requestHandler,
      completeHandler,
    );
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _server.close(force: true);
  }

  Future<void> _handle(HttpRequest request) async {
    try {
      final path = request.uri.path;
      if (request.method == 'GET' &&
          _assetNames.containsKey(path.substring(1))) {
        await _serveAsset(request, path.substring(1));
        return;
      }
      if (request.method == 'POST' && path == '/admin/qr/qishui/verify/start') {
        final body = await _readJsonObject(request);
        _verifyKey(body['key']);
        await _writeJson(request.response, {
          'data': {'decision': _decision, 'generalParams': _generalParams},
        });
        return;
      }
      if (request.method == 'POST' &&
          path == '/admin/qr/qishui/verify/request') {
        final body = await _readJsonObject(request);
        _verifyKey(body['key']);
        final rawRequest = body['request'];
        if (rawRequest is! Map) throw const FormatException('验证请求格式无效');
        final result = await _requestHandler(
          rawRequest.map((key, value) => MapEntry(key.toString(), value)),
        );
        await _writeJson(request.response, result);
        return;
      }
      if (request.method == 'POST' &&
          path == '/admin/qr/qishui/verify/complete') {
        final body = await _readJsonObject(request);
        _verifyKey(body['key']);
        final result = await (_completing ??= _completeOnce());
        final accepted =
            result.status == QrLoginStatus.confirmed ||
            result.status == QrLoginStatus.verificationRequired ||
            result.status == QrLoginStatus.waiting ||
            result.status == QrLoginStatus.scanned;
        await _writeJson(request.response, {
          'success': accepted,
          'nextStatus': result.status.name,
          'message': result.message ?? '',
          if (!accepted) 'error': result.message ?? '二次验证未完成',
        });
        return;
      }
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
    } catch (error) {
      try {
        await _writeJson(request.response, {
          'success': false,
          'error': '本地验证桥接失败：$error',
        });
      } catch (_) {
        try {
          request.response.statusCode = HttpStatus.internalServerError;
          await request.response.close();
        } catch (_) {}
      }
    }
  }

  Future<QrPollResult> _completeOnce() async {
    QrPollResult result;
    try {
      result = await _completeHandler();
    } catch (error) {
      result = QrPollResult(
        status: QrLoginStatus.failed,
        message: '提交二次验证失败：$error',
      );
    }
    if (!_completion.isCompleted) _completion.complete(result);
    return result;
  }

  void _verifyKey(Object? candidate) {
    if (candidate?.toString() != key) {
      throw const FormatException('验证会话已失效');
    }
  }

  Future<void> _serveAsset(HttpRequest request, String name) async {
    final cached = _assets[name];
    final content =
        cached ??
        await rootBundle.loadString('assets/soda_security/$name', cache: true);
    _assets[name] = content;
    request.response.headers.contentType = ContentType.parse(
      _assetNames[name]!,
    );
    request.response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    request.response.write(content);
    await request.response.close();
  }

  Future<Map<String, dynamic>> _readJsonObject(HttpRequest request) async {
    final raw = await utf8.decoder.bind(request).join();
    if (raw.trim().isEmpty) return <String, dynamic>{};
    final decoded = jsonDecode(raw);
    if (decoded is! Map) throw const FormatException('请求体必须是 JSON 对象');
    return decoded.map((key, value) => MapEntry(key.toString(), value));
  }

  Future<void> _writeJson(
    HttpResponse response,
    Map<String, dynamic> payload,
  ) async {
    response.headers.contentType = ContentType.json;
    response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    response.write(jsonEncode(payload));
    await response.close();
  }
}
