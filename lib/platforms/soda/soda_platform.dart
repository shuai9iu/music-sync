import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../core/models/app_settings.dart';
import '../../core/models/audio_quality.dart';
import '../../core/models/platform_account.dart';
import '../../core/models/playlist.dart';
import '../../core/models/track.dart';
import '../../core/platform/music_platform.dart';
import 'soda_decryptor.dart';

class SodaPlatform extends MusicPlatformAdapter
    implements BrowserSecondVerificationSource {
  SodaPlatform({Dio? dio})
      : _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 12),
              receiveTimeout: const Duration(seconds: 30),
              headers: {'User-Agent': _webUa},
              validateStatus: (s) => s != null && s < 500,
            )) {
    if (!kIsWeb && _dio.httpClientAdapter is IOHttpClientAdapter) {
      (_dio.httpClientAdapter as IOHttpClientAdapter).createHttpClient = () {
        final client = HttpClient();
        client.findProxy = (_) => 'DIRECT';
        return client;
      };
    }
  }

  static const String _baseUrl = 'https://api.qishui.com';
  static const String _aid = '386088';
  static const String _passportUa = 'LunaPC/3.0.0(290101097)';
  static const String _pcAppUa = 'LunaPC/3.3.0(359450208)';
  static const String _imageBaseUrl = 'https://p3-luna.douyinpic.com/img';
  static const String _webUa =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/135.0.0.0 Safari/537.36';
  static const int _minCheckIntervalMs = 2500;
  static const int _rateLimitCooldownMs = 5000;

  final Dio _dio;
  final Random _random = Random();
  final Map<String, String> _qrCookies = {};
  final Map<String, String> _authCookies = {};
  final Map<String, String> _lyricCache = {};

  String _deviceId = '';
  String _iid = '';
  String _sessionId = '';
  PlatformAccount? _account;
  String _signerUrl = '';
  String _signerToken = '';

  void configureSigner({required String url, required String token}) {
    _signerUrl = url.trim();
    _signerToken = token.trim();
  }

  String _qrMsToken = '';
  String _qrVerifyPortraitId = '';
  String _qrTokenValue = '';
  bool _qrIsFrontier = false;
  DateTime? _qrCooldownUntil;
  DateTime? _qrLastCheckAt;
  QrPollResult? _qrLastResult;
  Map<String, dynamic>? _pendingSecondVerification;

  @override
  String get id => 'soda';

  @override
  String get displayName => '汽水音乐';

  @override
  String get shortName => '汽水';

  @override
  IconData get icon => Icons.local_drink_rounded;

  @override
  Color get accentColor => const Color(0xFF00BFA5);

  @override
  String get loginHint =>
      '若扫码触发风控，可在浏览器登录 music.douyin.com 后，从 Cookie 中复制 sessionid 粘贴到此处。';

  @override
  PlatformCapabilities get capabilities => const PlatformCapabilities(
        supportsQrLogin: true,
        supportsCookieLogin: true,
        supportsSearch: true,
        supportsUserPlaylists: true,
        supportsPlaylistLink: true,
        supportedQualities: [
          AudioQuality.lossless,
          AudioQuality.high,
          AudioQuality.standard,
        ],
      );

  @override
  PlatformAccount? get currentAccount => _account;

  String _randomDigits(int length) {
    final first = 1 + _random.nextInt(8);
    final rest = List.generate(length - 1, (_) => _random.nextInt(10)).join();
    return '$first$rest';
  }

  String _ensureDeviceId() {
    if (_deviceId.isNotEmpty) return _deviceId;
    _deviceId = _randomDigits(16);
    return _deviceId;
  }

  String _ensureIid() {
    if (_iid.isNotEmpty) return _iid;
    _iid = _randomDigits(15);
    return _iid;
  }

  String _randomHex(int bytesLen) => List.generate(
        bytesLen,
        (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join();

  String _randomBizTraceId() =>
      '${DateTime.now().millisecondsSinceEpoch.toRadixString(16)}${_randomHex(4)}';

  String _randomUuid() {
    final bytes = List<int>.generate(16, (_) => _random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
        '${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20, 32)}';
  }

  String _randomMsToken() {
    final bytes = List<int>.generate(88, (_) => _random.nextInt(256));
    return '${base64UrlEncode(bytes).replaceAll('=', '')}==';
  }

  Map<String, String> _commonPassportParams(String bizTraceId) => {
        'passport_jssdk_version': '2.4.13',
        'passport_jssdk_type': 'normal',
        'is_from_ttaccountsdk': '1',
        'aid': _aid,
        'language': 'zh',
        'account_sdk_source': 'web',
        'p_js_v': '2.4.13',
        'p_js_t': 'pro',
        'p_zt': '3.3.5',
        'p_ver': '1.0.29',
        'request_host': 'app://resources',
        'p_bd': '1.0.0.41',
        'is_new_login': '1',
        'is_from_iesaccountsaas': '1',
        'device_platform': 'PC',
        'version_code': '3.5.2',
        'account_sdk_source_info': '00',
        'biz_trace_id': bizTraceId,
        'device_id': _ensureDeviceId(),
        'install_id': _ensureIid(),
        'did': _ensureDeviceId(),
        'iid': _ensureIid(),
        'msToken': _qrMsToken,
      };

  void _mergeSetCookies(List<String> lines) {
    const ignoreNames = {
      'path',
      'domain',
      'expires',
      'max-age',
      'samesite',
      'secure',
      'httponly',
    };
    for (final line in lines) {
      final first = line.split(';').first;
      final idx = first.indexOf('=');
      if (idx <= 0) continue;
      final name = first.substring(0, idx).trim();
      final value = first.substring(idx + 1).trim();
      if (name.isEmpty || value.isEmpty || ignoreNames.contains(name.toLowerCase())) {
        continue;
      }
      _qrCookies[name] = value;
    }
  }

  void _mergeCookieString(String raw) {
    for (final part in raw.split(';')) {
      final idx = part.indexOf('=');
      if (idx <= 0) continue;
      final name = part.substring(0, idx).trim();
      final value = part.substring(idx + 1).trim();
      if (name.isNotEmpty && value.isNotEmpty) {
        _qrCookies[name] = value;
      }
    }
  }

  String _cookieHeader() =>
      _qrCookies.entries.map((e) => '${e.key}=${e.value}').join('; ');

  String _authCookieHeader() {
    if (_authCookies.isNotEmpty) {
      return _authCookies.entries
          .map((entry) => '${entry.key}=${entry.value}')
          .join('; ');
    }
    return _sessionId.isNotEmpty ? 'sessionid=$_sessionId;' : '';
  }

  String _encodeFormBody(Map<String, String> params) => params.entries
      .map((e) =>
          '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value)}')
      .join('&');

  String _md5HexUpper(String input) =>
      md5.convert(utf8.encode(input)).toString().toUpperCase();

  Map<String, String> _pcQuery([Map<String, String>? extra]) => {
        'aid': _aid,
        'app_name': 'luna_pc',
        'region': 'cn',
        'geo_region': 'cn',
        'os_region': 'cn',
        'sim_region': '',
        'device_id': _ensureDeviceId(),
        'cdid': '',
        'iid': _ensureIid(),
        'version_name': '3.3.0',
        'version_code': '30030000',
        'channel': 'official',
        'build_mode': 'master',
        'network_carrier': '',
        'ac': 'wifi',
        'tz_name': 'Asia/Shanghai',
        'resolution': '',
        'device_platform': 'windows',
        'device_type': 'Windows',
        'os_version': 'Windows 11',
        'fp': _ensureDeviceId(),
        ...?extra,
      };

  Map<String, String> _pcHeaders([Map<String, String>? extra]) => {
        'User-Agent': _pcAppUa,
        'x-luna-background-type': 'foreground',
        'x-luna-is-background-req': '0',
        'x-luna-is-local-user': '1',
        if (_authCookieHeader().isNotEmpty) 'Cookie': _authCookieHeader(),
        ...?extra,
      };

  String? _buildImageUrl(
    Map<String, dynamic>? image, {
    String suffix = '~c5_300x300.jpg',
  }) {
    if (image == null) return null;
    final urls = image['urls'] as List<dynamic>?;
    var cover = urls?.isNotEmpty == true ? urls!.first.toString().trim() : '';
    final uri = (image['uri'] ?? '').toString().trim();
    final templatePrefix = (image['template_prefix'] ?? '').toString().trim();
    if (uri.isNotEmpty && templatePrefix.isNotEmpty) {
      return '$_imageBaseUrl/$uri~$templatePrefix-resize:960:960.png';
    }
    if (uri.isNotEmpty && !cover.contains(uri)) {
      cover = '$cover$uri';
    }
    if (cover.isEmpty) return null;
    if (suffix.isNotEmpty && !cover.contains('~')) {
      cover = '$cover$suffix';
    }
    return cover;
  }

  Map<String, dynamic> _decodePcPayload(dynamic raw, String apiName) {
    final decoded = raw is String
        ? (raw.trim().isEmpty ? null : jsonDecode(raw))
        : raw;
    if (decoded is! Map<String, dynamic>) {
      throw PlatformException('汽水音乐 $apiName 返回为空，请检查登录状态或稍后重试');
    }
    final statusCode = (decoded['status_code'] as num?)?.toInt();
    if (statusCode != null && statusCode != 0) {
      final statusInfo = decoded['status_info'] as Map<String, dynamic>?;
      final msg = (statusInfo?['status_msg'] ?? decoded['status_msg'] ?? '')
          .toString()
          .trim();
      throw PlatformException(
        msg.isNotEmpty ? '$msg ($statusCode)' : '汽水音乐请求失败 ($statusCode)',
      );
    }
    return decoded;
  }

  @override
  Future<void> restoreSession(Map<String, dynamic>? saved) async {
    _sessionId = '';
    _authCookies.clear();
    _pendingSecondVerification = null;
    _account = null;
    if (saved == null) {
      _ensureDeviceId();
      _ensureIid();
      return;
    }
    _deviceId = (saved['deviceId'] as String?) ?? '';
    _ensureDeviceId();
    _iid = (saved['iid'] as String?) ?? '';
    _ensureIid();
    _sessionId = (saved['sessionId'] as String?) ?? '';
    final cookies = saved['cookies'];
    if (cookies is Map) {
      for (final entry in cookies.entries) {
        final name = entry.key.toString().trim();
        final value = entry.value?.toString().trim() ?? '';
        if (name.isNotEmpty && value.isNotEmpty) {
          _authCookies[name] = value;
        }
      }
    }
    if (_sessionId.isNotEmpty && !_authCookies.containsKey('sessionid')) {
      _authCookies['sessionid'] = _sessionId;
    }
    _sessionId = _authCookies['sessionid']?.trim() ?? _sessionId;
    if (saved['account'] is Map<String, dynamic>) {
      _account = PlatformAccount.fromJson(saved['account'] as Map<String, dynamic>);
    }
  }

  @override
  Map<String, dynamic>? exportSession() {
    return {
      'deviceId': _ensureDeviceId(),
      'iid': _ensureIid(),
      'sessionId': _sessionId,
      'cookies': Map<String, String>.from(_authCookies),
      'account': _account?.toJson(),
    };
  }

  @override
  Future<PlatformAccount?> refreshAccount() async {
    if (_sessionId.isEmpty && _authCookies.isEmpty) {
      _account = null;
      return null;
    }
    try {
      final resp = await _dio.get<dynamic>(
        '$_baseUrl/luna/pc/me',
        queryParameters: _pcQuery(),
        options: Options(headers: _pcHeaders()),
      );
      final data = resp.data is String ? jsonDecode(resp.data as String) : resp.data;
      if (data is! Map<String, dynamic>) {
        _account = null;
        return null;
      }
      final statusCode = (data['status_code'] as num?)?.toInt();
      if (statusCode != null && statusCode != 0) {
        _account = null;
        return null;
      }
      final user = (data['my_info'] ?? data['user'] ?? data['user_info'])
          as Map<String, dynamic>?;
      if (user == null) {
        _account = null;
        return null;
      }
      final uid = (user['id'] ?? user['uid'] ?? '').toString();
      if (uid.isEmpty || uid == '0') {
        _account = null;
        return null;
      }
      final nickname = (user['nickname'] ?? user['name'] ?? '').toString();
      final isVip = user['is_vip'] == true ||
          (user['vip_info'] is Map && user['vip_info']['is_vip'] == true) ||
          (user['vip_stage'] != null &&
              user['vip_stage'].toString().isNotEmpty &&
              user['vip_stage'].toString() != 'none');
      _account = PlatformAccount(
        platformId: id,
        userId: uid,
        nickname: nickname.isNotEmpty ? nickname : '汽水用户 $uid',
        avatarUrl: (user['avatar_url'] ?? user['avatar'])?.toString(),
        isVip: isVip,
        vipLabel: isVip ? '汽水 VIP' : '普通账号',
        loggedInAt: DateTime.now(),
      );
      return _account;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<QrLoginSession> startQrLogin() async {
    _qrCookies.clear();
    _qrCooldownUntil = null;
    _qrLastCheckAt = null;
    _qrLastResult = null;
    _pendingSecondVerification = null;
    _qrIsFrontier = false;
    _qrMsToken = _randomMsToken();
    _qrVerifyPortraitId = '${_randomUuid()}.login';
    _qrTokenValue = '';

    final bizTraceId = _randomBizTraceId();
    final resp = await _dio.get<dynamic>(
      '$_baseUrl/passport/web/get_qrcode/',
      queryParameters: {
        ..._commonPassportParams(bizTraceId),
        'next': _baseUrl,
        'need_logo': 'false',
        'need_short_url': 'false',
        'is_new_login': '1',
      },
      options: Options(headers: {
        'Accept': 'application/json, text/javascript',
        'User-Agent': _passportUa,
        'x-tt-passport-verify-portrait': _qrVerifyPortraitId,
        'x-tt-passport-trace-id': bizTraceId,
      }),
    );
    _mergeSetCookies(resp.headers.map['set-cookie'] ?? const <String>[]);
    final payload = resp.data is String ? jsonDecode(resp.data as String) : resp.data;
    final data = payload?['data'] as Map<String, dynamic>?;
    final token = data?['token']?.toString().trim() ?? '';
    final message = payload?['message']?.toString() ?? '';
    final errorCode = (data?['error_code'] as num?)?.toInt() ?? 0;
    final desc = data?['description']?.toString().trim() ?? '';
    if (message != 'success' || errorCode != 0 || token.isEmpty) {
      throw PlatformException(desc.isNotEmpty ? desc : '获取汽水音乐登录二维码失败');
    }

    // Use qrcode_index_url as-is (do NOT rewrite sdk-next to light/invoke/scan_login,
    // which causes the server to get stuck on `scanned` instead of `confirmed`).
    final qrIndexUrl = data?['qrcode_index_url']?.toString().trim() ?? '';
    if (qrIndexUrl.isEmpty) {
      throw PlatformException('获取汽水音乐登录二维码失败：缺少扫码地址');
    }
    _qrIsFrontier = data?['is_frontier'] == true;
    _qrTokenValue = token;
    return QrLoginSession(
      key: token,
      qrContent: qrIndexUrl,
    );
  }

  String _extractSessionId(Headers headers, Map<String, dynamic> payload) {
    _mergeSetCookies(headers.map['set-cookie'] ?? const <String>[]);
    final data = payload['data'] as Map<String, dynamic>?;
    for (final key in const ['session_cookie', 'cookie']) {
      final v1 = data?[key]?.toString().trim() ?? '';
      if (v1.isNotEmpty) _mergeCookieString(v1);
      final v2 = payload[key]?.toString().trim() ?? '';
      if (v2.isNotEmpty) _mergeCookieString(v2);
    }
    for (final key in const ['sessionid', 'session_id']) {
      final direct = data?[key]?.toString().trim() ?? '';
      if (direct.isNotEmpty) _qrCookies['sessionid'] = direct;
    }
    final auth = data?['auth'];
    if (auth is Map) {
      for (final key in const ['sessionid', 'session_id']) {
        final v = auth[key]?.toString().trim() ?? '';
        if (v.isNotEmpty) _qrCookies['sessionid'] = v;
      }
    }
    final redirect = data?['redirect_url']?.toString() ?? '';
    if (redirect.isNotEmpty) {
      final uri = Uri.tryParse(redirect);
      final sid = uri?.queryParameters['sessionid'];
      if (sid != null && sid.isNotEmpty) _qrCookies['sessionid'] = sid;
    }
    for (final key in const ['sessionid', 'sessionid_ss', 'sid_guard', 'sid_tt']) {
      final val = _qrCookies[key]?.trim() ?? '';
      if (val.isNotEmpty) return val;
    }
    return '';
  }

  Future<void> _harvestRedirectCookies(String startUrl) async {
    var currentUrl = startUrl;
    for (var hop = 0; hop < 5; hop++) {
      final cookieHeader = _cookieHeader();
      final rResp = await _dio.get<dynamic>(
        currentUrl,
        options: Options(
          followRedirects: false,
          validateStatus: (_) => true,
          headers: {
            'Accept': 'application/json, text/javascript',
            'User-Agent': _passportUa,
            if (cookieHeader.isNotEmpty) 'Cookie': cookieHeader,
          },
        ),
      );
      _mergeSetCookies(rResp.headers.map['set-cookie'] ?? const <String>[]);
      if (const ['sessionid', 'sessionid_ss', 'sid_guard', 'sid_tt'].any(
        (key) => (_qrCookies[key] ?? '').isNotEmpty,
      )) {
        return;
      }
      final location = rResp.headers.value('location')?.trim() ?? '';
      if (location.isEmpty) return;
      currentUrl = Uri.parse(currentUrl).resolve(location).toString();
    }
  }

  @override
  Future<QrPollResult> pollQrLogin(QrLoginSession session) async {
    final now = DateTime.now();
    if (_qrCooldownUntil != null && now.isBefore(_qrCooldownUntil!)) {
      if (_qrLastResult != null) return _qrLastResult!;
    }
    if (_qrLastResult != null &&
        _qrLastCheckAt != null &&
        now.difference(_qrLastCheckAt!).inMilliseconds < _minCheckIntervalMs) {
      return _qrLastResult!;
    }

    final bizTraceId = _randomBizTraceId();
    final bodyStr = _encodeFormBody({
      'need_logo': 'false',
      'need_short_url': 'false',
      'is_frontier': _qrIsFrontier ? 'true' : 'false',
      'token': session.key,
      'is_new_login': '1',
      'next': _baseUrl,
    });
    final cookieHeader = _cookieHeader();

    final resp = await _dio.post<dynamic>(
      '$_baseUrl/passport/web/check_qrconnect/',
      queryParameters: _commonPassportParams(bizTraceId),
      data: bodyStr,
      options: Options(
        headers: {
          'Accept': 'application/json, text/javascript',
          'User-Agent': _passportUa,
          'Content-Type': 'application/x-www-form-urlencoded',
          'x-ss-stub': _md5HexUpper(bodyStr),
          'x-tt-passport-verify-portrait': _qrVerifyPortraitId,
          'x-tt-passport-trace-id': bizTraceId,
          if (cookieHeader.isNotEmpty) 'Cookie': cookieHeader,
        },
      ),
    );
    _mergeSetCookies(resp.headers.map['set-cookie'] ?? const <String>[]);
    final payload = (resp.data is String ? jsonDecode(resp.data as String) : resp.data)
        as Map<String, dynamic>;
    return _interpretQrPayload(resp.headers, payload, now);
  }

  Future<QrPollResult> _interpretQrPayload(
    Headers responseHeaders,
    Map<String, dynamic> payload,
    DateTime now,
  ) async {
    final data = payload['data'] as Map<String, dynamic>? ?? const {};
    final errorCode = (data['error_code'] as num?)?.toInt() ?? 0;
    final desc = (data['description'] ?? payload['message'] ?? '').toString().trim();
    final rawStatus = (data['status']?.toString() ?? '').trim().toLowerCase();
    final confirmed = rawStatus == '3' ||
        rawStatus == 'confirmed' ||
        rawStatus == 'success' ||
        data['logged_in'] == true ||
        data['session_cookie'] != null;

    if (errorCode == 2046) {
      _pendingSecondVerification = Map<String, dynamic>.from(data);
      final result = QrPollResult(
        status: QrLoginStatus.verificationRequired,
        message: '已扫码，需要完成汽水官方安全验证',
        verification: SecondVerificationChallenge(
          decision: Map<String, dynamic>.from(data),
          generalParams: _commonPassportParams(_randomBizTraceId()),
        ),
      );
      _qrLastResult = result;
      _qrLastCheckAt = now;
      return result;
    }

    if (errorCode == 2 ||
        rawStatus == 'expired' ||
        rawStatus == 'expire' ||
        rawStatus == 'timeout') {
      return const QrPollResult(
        status: QrLoginStatus.expired,
        message: '二维码已过期，请刷新',
      );
    }

    if (errorCode == 7 && !confirmed) {
      _qrCooldownUntil = now.add(const Duration(milliseconds: _rateLimitCooldownMs));
      _qrLastCheckAt = now;
      final res = _qrLastResult ??
          const QrPollResult(
            status: QrLoginStatus.waiting,
            message: '汽水正在确认登录，请稍候…',
          );
      _qrLastResult = res;
      return res;
    }

    if (errorCode != 0 &&
        !confirmed &&
        !desc.contains('访问太频繁') &&
        !desc.contains('操作频繁')) {
      final hint = errorCode == 2156
          ? '汽水扫码触发风控 ($errorCode)，请切换到上方「Cookie / Token」标签页粘贴 sessionid 登录'
          : (desc.isNotEmpty ? '$desc (错误码: $errorCode)' : '登录校验失败 (错误码: $errorCode)');
      return QrPollResult(
        status: QrLoginStatus.failed,
        message: hint,
      );
    }

    if (confirmed) {
      var sid = _extractSessionId(responseHeaders, payload);
      if (sid.isEmpty) {
        final redirectUrl = data['redirect_url']?.toString().trim() ?? '';
        if (redirectUrl.isNotEmpty) {
          try {
            await _harvestRedirectCookies(redirectUrl);
            sid = _extractSessionId(Headers(), const {});
          } catch (_) {}
        }
      }
      if (sid.isNotEmpty) {
        _adoptQrCookies();
        final acc = await refreshAccount();
        if (acc != null) {
          _pendingSecondVerification = null;
          _qrCookies.clear();
          _qrTokenValue = '';
          return const QrPollResult(status: QrLoginStatus.confirmed, message: '登录成功');
        }
        _sessionId = '';
        _authCookies.clear();
      }
      return const QrPollResult(
        status: QrLoginStatus.failed,
        message: '扫码已确认，但未获取到有效登录态，请切换到「Cookie / Token」标签页粘贴 sessionid 登录',
      );
    }

    final res = (rawStatus == 'scanned' || rawStatus == '2')
        ? const QrPollResult(
            status: QrLoginStatus.scanned,
            message: '已扫码，请在手机上确认登录',
          )
        : const QrPollResult(
            status: QrLoginStatus.waiting,
            message: '等待扫码…',
          );
    _qrLastResult = res;
    _qrLastCheckAt = now;
    return res;
  }

  void _adoptQrCookies() {
    _authCookies.addAll(_qrCookies);
    final sid = _qrCookies['sessionid']?.trim() ??
        _qrCookies['sessionid_ss']?.trim() ??
        _qrCookies['sid_guard']?.trim() ??
        _qrCookies['sid_tt']?.trim() ??
        '';
    if (sid.isNotEmpty) {
      _sessionId = sid;
    }
  }

  @override
  bool get hasPendingSecondVerification => _pendingSecondVerification != null;

  @override
  Future<Map<String, dynamic>> proxySecondVerificationRequest(
    Map<String, dynamic> request,
  ) async {
    final method = (request['method']?.toString() ?? 'GET').toUpperCase();
    final uri = Uri.tryParse(request['url']?.toString().trim() ?? '');
    if (uri == null || !_isAllowedVerificationUri(uri)) {
      return {
        'status': 0,
        'body': jsonEncode({'error': '二次验证请求地址不在允许范围'}),
        'responseURL': uri?.toString() ?? '',
        'headers': 'content-type: application/json\r\n',
      };
    }

    final requestHeaders = <String, String>{};
    final supplied = request['headers'];
    if (supplied is Map) {
      for (final entry in supplied.entries) {
        final name = entry.key.toString().trim();
        final value = entry.value?.toString() ?? '';
        if (name.isNotEmpty) requestHeaders[name] = value;
      }
    }
    final suppliedCookie = requestHeaders.entries
        .where((entry) => entry.key.toLowerCase() == 'cookie')
        .map((entry) => entry.value)
        .join('; ');
    if (suppliedCookie.trim().isNotEmpty) _mergeCookieString(suppliedCookie);
    requestHeaders.removeWhere(
      (name, _) => const {
        'cookie',
        'host',
        'content-length',
        'connection',
      }.contains(name.toLowerCase()),
    );
    if (!requestHeaders.keys.any(
      (name) => name.toLowerCase() == 'x-forwarded-for',
    )) {
      requestHeaders['X-Forwarded-For'] = _randomDomesticIp();
    }

    final rawBody = request['body'];
    final body = rawBody?.toString();
    final timeoutMs = int.tryParse(request['timeout']?.toString() ?? '') ?? 30000;
    final timeout = Duration(milliseconds: timeoutMs.clamp(1000, 180000));
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 12);
    try {
      var currentMethod = method;
      var currentUri = uri;
      var currentBody = body;
      for (var hop = 0; hop < 6; hop++) {
        final rawRequest = await client.openUrl(currentMethod, currentUri);
        rawRequest.followRedirects = false;
        for (final entry in requestHeaders.entries) {
          rawRequest.headers.set(entry.key, entry.value);
        }
        final cookie = _cookieHeader();
        if (cookie.isNotEmpty) rawRequest.headers.set('Cookie', cookie);
        if (currentBody != null) rawRequest.write(currentBody);
        final response = await rawRequest.close().timeout(timeout);
        _mergeSetCookies(
          response.headers[HttpHeaders.setCookieHeader] ?? const <String>[],
        );
        final bytes = await response.fold<List<int>>(
          <int>[],
          (all, chunk) => all..addAll(chunk),
        );
        final location = response.headers.value(HttpHeaders.locationHeader);
        final redirectStatus = response.statusCode == 301 ||
            response.statusCode == 302 ||
            response.statusCode == 303 ||
            response.statusCode == 307 ||
            response.statusCode == 308;
        if (redirectStatus && location != null && location.isNotEmpty) {
          currentUri = currentUri.resolve(location);
          if (response.statusCode == 301 ||
              response.statusCode == 302 ||
              response.statusCode == 303) {
            currentMethod = 'GET';
            currentBody = null;
          }
          continue;
        }
        final headerLines = <String>[];
        response.headers.forEach((name, values) {
          for (final value in values) {
            headerLines.add('$name: $value');
          }
        });
        return {
          'status': response.statusCode,
          'body': utf8.decode(bytes, allowMalformed: true),
          'responseURL': currentUri.toString(),
          'headers': headerLines.join('\r\n'),
        };
      }
      return {
        'status': 0,
        'body': jsonEncode({'error': '二次验证重定向次数过多'}),
        'responseURL': currentUri.toString(),
        'headers': '',
      };
    } catch (error) {
      return {
        'status': 0,
        'body': jsonEncode({'error': '二次验证网络请求失败', 'detail': '$error'}),
        'responseURL': uri.toString(),
        'headers': '',
      };
    } finally {
      client.close(force: true);
    }
  }

  @override
  Future<QrPollResult> completeSecondVerification() async {
    final decision = _pendingSecondVerification;
    if (decision == null) {
      throw PlatformException('当前没有待完成的汽水二次验证');
    }
    final bizTraceId = _randomBizTraceId();
    final params = <String, String>{
      'need_logo': 'false',
      'need_short_url': 'false',
      'is_frontier': _qrIsFrontier ? 'true' : 'false',
      'token': _qrTokenValue,
      'is_new_login': '1',
      'next': _baseUrl,
      ..._normalizeBizParams(decision['biz_params']),
    };
    final bodyStr = _encodeFormBody(params);
    final cookieHeader = _cookieHeader();
    final resp = await _dio.post<dynamic>(
      '$_baseUrl/passport/web/check_qrconnect/',
      queryParameters: {
        ..._commonPassportParams(bizTraceId),
        'isResend': 'true',
      },
      data: bodyStr,
      options: Options(
        headers: {
          'Accept': 'application/json, text/javascript',
          'User-Agent': _passportUa,
          'Content-Type': 'application/x-www-form-urlencoded',
          'x-ss-stub': _md5HexUpper(bodyStr),
          'x-tt-passport-verify-portrait': _qrVerifyPortraitId,
          'x-tt-passport-trace-id': bizTraceId,
          if (cookieHeader.isNotEmpty) 'Cookie': cookieHeader,
        },
      ),
    );
    _mergeSetCookies(resp.headers.map['set-cookie'] ?? const <String>[]);
    final payload = (resp.data is String ? jsonDecode(resp.data as String) : resp.data)
        as Map<String, dynamic>;
    return _interpretQrPayload(resp.headers, payload, DateTime.now());
  }

  bool _isAllowedVerificationUri(Uri uri) {
    if (!const {'http', 'https'}.contains(uri.scheme)) return false;
    final host = uri.host.toLowerCase();
    return host == 'api.qishui.com' ||
        host.endsWith('.qishui.com') ||
        host.endsWith('.zijieapi.com') ||
        host.endsWith('.douyin.com') ||
        host == 'mssdk.bytedance.com' ||
        host.endsWith('.bytedance.com');
  }

  Map<String, String> _normalizeBizParams(Object? value) {
    if (value == null) return const {};
    if (value is String) {
      final text = value.trim();
      if (text.isEmpty) return const {};
      try {
        return _normalizeBizParams(jsonDecode(text));
      } on FormatException {
        final result = <String, String>{};
        for (final pair in text.split('&')) {
          final idx = pair.indexOf('=');
          if (idx <= 0) continue;
          final key = Uri.decodeQueryComponent(pair.substring(0, idx));
          final val = Uri.decodeQueryComponent(pair.substring(idx + 1));
          if (key.isNotEmpty) result[key] = val;
        }
        return result;
      }
    }
    if (value is Map) {
      final result = <String, String>{};
      for (final entry in value.entries) {
        if (entry.value == null) continue;
        final key = entry.key.toString();
        final raw = entry.value;
        result[key] = raw is String ? raw : jsonEncode(raw);
      }
      return result;
    }
    return const {};
  }

  String _randomDomesticIp() =>
      '116.${20 + _random.nextInt(60)}.${_random.nextInt(255)}.${_random.nextInt(255)}';

  @override
  Future<PlatformAccount> loginWithCookie(String cookieInput) async {
    var raw = cookieInput.trim();
    if (raw.isEmpty) throw PlatformException('sessionid / Cookie 不能为空');
    if (raw.toLowerCase().startsWith('cookie:')) {
      raw = raw.substring(raw.indexOf(':') + 1).trim();
    }
    final parsed = _parseCookiePairs(raw);
    if (parsed.isEmpty && !raw.contains('=')) {
      parsed['sessionid'] = raw;
    }
    final sid = parsed['sessionid'] ??
        parsed['sessionid_ss'] ??
        parsed['sid_guard'] ??
        parsed['sid_tt'] ??
        '';
    if (sid.isEmpty) {
      throw PlatformException('Cookie 中缺少有效的汽水 sessionid');
    }
    final previousSessionId = _sessionId;
    final previousCookies = Map<String, String>.from(_authCookies);
    _authCookies
      ..clear()
      ..addAll(parsed);
    _sessionId = sid;
    final acc = await refreshAccount();
    if (acc == null) {
      _sessionId = previousSessionId;
      _authCookies
        ..clear()
        ..addAll(previousCookies);
      throw PlatformException('sessionid 无效或已过期');
    }
    return acc;
  }

  Map<String, String> _parseCookiePairs(String raw) {
    final result = <String, String>{};
    for (final part in raw.split(';')) {
      final idx = part.indexOf('=');
      if (idx <= 0) continue;
      final name = part.substring(0, idx).trim();
      final value = part.substring(idx + 1).trim();
      if (name.isNotEmpty && value.isNotEmpty) result[name] = value;
    }
    return result;
  }

  @override
  Future<void> logout() async {
    _sessionId = '';
    _authCookies.clear();
    _qrCookies.clear();
    _pendingSecondVerification = null;
    _account = null;
  }

  bool _isTrackVip(Map<String, dynamic> track, [Map<String, dynamic>? entity]) {
    if (track['vip_only'] == true ||
        entity?['is_vip'] == true ||
        (track['status'] as num?)?.toInt() == 2) {
      return true;
    }
    final labelInfo = track['label_info'] ?? entity?['label_info'];
    if (labelInfo is Map) {
      if (labelInfo['only_vip_download'] == true ||
          labelInfo['only_vip_playable'] == true) {
        return true;
      }
      final vipDl = labelInfo['quality_only_vip_can_download'];
      if (vipDl is List && vipDl.isNotEmpty) return true;
      final vipPlay = labelInfo['quality_only_vip_can_play'];
      if (vipPlay is List && vipPlay.isNotEmpty) return true;
    }
    return false;
  }

  Future<Uri> _signPcRequest({
    required Uri targetUri,
    required String method,
    required String body,
    required Map<String, String> headers,
  }) async {
    if (_signerUrl.isEmpty) return targetUri;

    final endpoints = <({String url, String token})>[
      (url: _signerUrl, token: _signerToken),
      if (_signerUrl == AppSettings.defaultSodaSignerUrl)
        (
          url: 'https://signer.xxx91n.com/sign',
          token: '79a91f8685c343e2cc6ade18ada6ccaadcd17578cf1cea59',
        ),
    ];

    Object? lastError;
    for (final ep in endpoints) {
      for (var attempt = 0; attempt < 2; attempt++) {
        try {
          final signResp = await _dio.post<dynamic>(
            ep.url,
            data: jsonEncode({
              'url': targetUri.toString(),
              'method': method,
              'body': body,
              'ts_ms': DateTime.now().millisecondsSinceEpoch,
              'headers': headers,
            }),
            options: Options(
              sendTimeout: const Duration(seconds: 6),
              receiveTimeout: const Duration(seconds: 7),
              contentType: 'application/json; charset=utf-8',
              headers: {
                'Accept': 'application/json',
                if (ep.token.isNotEmpty) 'Authorization': 'Bearer ${ep.token}',
              },
            ),
          );
          final code = signResp.statusCode ?? 500;
          if (code == 429 || code >= 500) {
            lastError = PlatformException('签名服务暂时繁忙 ($code)');
            if (attempt == 0) {
              await Future<void>.delayed(const Duration(milliseconds: 350));
              continue;
            }
            break;
          }
          if (code >= 400) {
            throw PlatformException('签名服务返回错误 ($code)，请检查服务地址与令牌');
          }
          final signData = signResp.data is String
              ? jsonDecode(signResp.data as String)
              : signResp.data;
          if (signData is! Map<String, dynamic>) {
            throw PlatformException('签名服务返回格式无效');
          }
          final signedHeaders = signData['headers'];
          if (signedHeaders is Map) {
            for (final entry in signedHeaders.entries) {
              final k = entry.key.toString();
              final v = entry.value?.toString() ?? '';
              if (k.isNotEmpty && v.isNotEmpty) {
                headers[k] = v;
              }
            }
          }
          final msToken =
              (signData['msToken'] ?? signData['ms_token'])?.toString().trim() ??
                  '';
          final aBogus =
              (signData['aBogus'] ?? signData['a_bogus'])?.toString().trim() ??
                  '';
          if (msToken.isNotEmpty || aBogus.isNotEmpty) {
            return targetUri.replace(queryParameters: {
              ...targetUri.queryParameters,
              if (msToken.isNotEmpty) 'msToken': msToken,
              if (aBogus.isNotEmpty) 'a_bogus': aBogus,
            });
          }
          return targetUri;
        } catch (e) {
          if (e is PlatformException && !e.message.contains('暂时繁忙')) {
            rethrow;
          }
          lastError = e;
          if (attempt == 0) {
            await Future<void>.delayed(const Duration(milliseconds: 350));
          }
        }
      }
    }
    if (lastError is PlatformException) throw lastError;
    throw PlatformException('签名服务连接失败，请稍后重试');
  }

  @override
  Future<List<Track>> searchTracks(String keyword, {int page = 1, int pageSize = 30}) async {
    final q = keyword.trim();
    if (q.isEmpty) return const [];
    final safePage = page < 1 ? 1 : page;
    final safeSize = pageSize <= 0 ? 20 : pageSize;
    final cursor = ((safePage - 1) * safeSize).toString();
    final rticket = DateTime.now().millisecondsSinceEpoch.toString();

    Map<String, dynamic> payload;
    if (_signerUrl.isNotEmpty) {
      final targetUri = Uri.parse('$_baseUrl/luna/pc/search/all').replace(
        queryParameters: {
          ..._pcQuery(),
          'version_name': '3.7.0',
          'version_code': '30070000',
          'q': q,
          'cursor': cursor,
          'search_id': _randomUuid(),
          'search_method': 'input',
          'debug_params': '',
          'from_search_id': '',
          'search_scene': '',
          '_rticket': rticket,
        },
      );
      final headers = <String, String>{
        'User-Agent': 'LunaPC/3.7.0(452316191)',
        'Accept': 'application/json',
        'Accept-Encoding': 'identity',
        'X-Luna-Background-Type': 'foreground',
        'X-Luna-Is-Background-Req': '0',
        'X-Luna-Is-Local-User': '0',
        if (_authCookieHeader().isNotEmpty) 'Cookie': _authCookieHeader(),
      };
      final signedUri = await _signPcRequest(
        targetUri: targetUri,
        method: 'GET',
        body: '',
        headers: headers,
      );
      final resp = await _dio.get<dynamic>(
        signedUri.toString(),
        options: Options(headers: headers),
      );
      payload = _decodePcPayload(resp.data, '综合搜索');
    } else {
      final resp = await _dio.get<dynamic>(
        '$_baseUrl/luna/search/track',
        queryParameters: {
          'device_platform': 'android',
          'os': 'android',
          'ssmix': 'a',
          'channel': 'xiaomi_8478_64',
          'aid': _aid,
          'app_name': 'luna',
          'version_code': '100198030',
          'version_name': '19.8.0',
          'language': 'zh',
          'os_api': '35',
          'os_version': '15',
          'ac': 'wifi',
          'tz_name': 'Asia/Shanghai',
          'tz_offset': '28800',
          'sim_region': 'cn',
          'iid': _ensureIid(),
          'device_id': _ensureDeviceId(),
          '_rticket': rticket,
          'q': q,
          'cursor': cursor,
          'count': safeSize.toString(),
        },
        options: Options(headers: {
          'User-Agent':
              'com.luna.music/100198030 (Linux; U; Android 15; zh_CN_#Hans; ABR-AL80; Build/V417IR;tt-ok/3.12.13.19)',
          if (_authCookieHeader().isNotEmpty) 'Cookie': _authCookieHeader(),
        }),
      );
      payload = _decodePcPayload(resp.data, '曲目搜索');
    }

    final results = <Track>[];
    final seenIds = <String>{};
    final groups = payload['result_groups'] as List<dynamic>? ?? const [];
    for (final group in groups.whereType<Map<String, dynamic>>()) {
      final items = group['data'] as List<dynamic>? ?? const [];
      for (final item in items.whereType<Map<String, dynamic>>()) {
        final track = _parseMediaResource(item);
        if (track != null && seenIds.add(track.songId)) {
          results.add(track);
        }
      }
    }
    return results;
  }

  PlaylistSummary? _parsePlaylistItem(
    Map<String, dynamic> pl, {
    String fallbackCreator = '',
  }) {
    final pid = pl['id']?.toString().trim() ?? '';
    if (pid.isEmpty) return null;
    final owner = pl['owner'] as Map<String, dynamic>?;
    final title = (pl['title']?.toString().trim().isNotEmpty == true)
        ? pl['title'].toString().trim()
        : (pl['public_title']?.toString().trim().isNotEmpty == true
            ? pl['public_title'].toString().trim()
            : '未命名歌单');
    final creator = (owner?['public_name']?.toString().trim().isNotEmpty == true)
        ? owner!['public_name'].toString().trim()
        : (owner?['nickname']?.toString().trim().isNotEmpty == true
            ? owner!['nickname'].toString().trim()
            : fallbackCreator);
    final resCnt = pl['resource_cnt'] as Map<String, dynamic>?;
    final countTracks = (pl['count_tracks'] as num?)?.toInt() ?? 0;
    final trackCount =
        countTracks > 0 ? countTracks : ((resCnt?['track_cnt'] as num?)?.toInt() ?? 0);
    return PlaylistSummary(
      platformId: id,
      playlistId: pid,
      title: title,
      coverUrl: _buildImageUrl(pl['url_cover'] as Map<String, dynamic>?),
      trackCount: trackCount,
      creatorName: creator,
    );
  }

  @override
  Future<List<PlaylistSummary>> getUserPlaylists() async {
    if (_sessionId.isEmpty) throw PlatformException('请先登录汽水音乐账号');
    if ((_account?.userId ?? '').isEmpty) {
      await refreshAccount();
    }
    final userId = _account?.userId ?? '';
    final fallbackCreator = _account?.nickname ?? '';
    final results = <PlaylistSummary>[];
    final seenIds = <String>{};
    Object? lastError;

    void addPlaylist(Map<String, dynamic> raw) {
      final item = _parsePlaylistItem(raw, fallbackCreator: fallbackCreator);
      if (item != null && seenIds.add(item.playlistId)) {
        results.add(item);
      }
    }

    // 1. User playlists (/luna/pc/user/playlist) — includes Liked Music & created playlists.
    if (userId.isNotEmpty) {
      try {
        var cursor = '';
        final seenCursors = <String>{};
        for (var round = 0; round < 10; round++) {
          final resp = await _dio.get<dynamic>(
            '$_baseUrl/luna/pc/user/playlist',
            queryParameters: _pcQuery({
              'user_id': userId,
              'cursor': cursor,
              'count': '50',
            }),
            options: Options(headers: _pcHeaders()),
          );
          final payload = _decodePcPayload(resp.data, '用户歌单');
          final list = payload['playlists'] as List<dynamic>? ?? const [];
          for (final pl in list.whereType<Map<String, dynamic>>()) {
            addPlaylist(pl);
          }
          final hasMore = payload['has_more'] == true;
          final nextCursor = payload['next_cursor']?.toString().trim() ?? '';
          if (!hasMore ||
              nextCursor.isEmpty ||
              nextCursor == cursor ||
              !seenCursors.add(nextCursor)) {
            break;
          }
          cursor = nextCursor;
        }
      } catch (e) {
        lastError = e;
      }
    }

    // 2. Sidebar created playlists (/luna/pc/me/playlist).
    try {
      var cursor = '';
      final seenCursors = <String>{};
      for (var round = 0; round < 10; round++) {
        final resp = await _dio.get<dynamic>(
          '$_baseUrl/luna/pc/me/playlist',
          queryParameters: _pcQuery({
            'cursor': cursor,
            'count': '50',
          }),
          options: Options(headers: _pcHeaders()),
        );
        final payload = _decodePcPayload(resp.data, '我创建的歌单');
        final list = payload['playlists'] as List<dynamic>? ?? const [];
        for (final pl in list.whereType<Map<String, dynamic>>()) {
          addPlaylist(pl);
        }
        final hasMore = payload['has_more'] == true;
        final nextCursor = payload['next_cursor']?.toString().trim() ?? '';
        if (!hasMore ||
            nextCursor.isEmpty ||
            nextCursor == cursor ||
            !seenCursors.add(nextCursor)) {
          break;
        }
        cursor = nextCursor;
      }
    } catch (e) {
      lastError ??= e;
    }

    // 3. Collected / favorited playlists (/luna/pc/user/collection/mixed -> fallback /luna/me/collection/mixed).
    Future<bool> fetchCollectedMixed(String path, Map<String, String> extra) async {
      var cursor = '';
      final seenCursors = <String>{};
      var fetchedAny = false;
      for (var round = 0; round < 10; round++) {
        final resp = await _dio.get<dynamic>(
          '$_baseUrl$path',
          queryParameters: {
            ..._pcQuery({
              ...extra,
              'cursor': cursor,
              'count': '50',
            }),
            'item_types': 'playlist',
          },
          options: Options(headers: _pcHeaders()),
        );
        final payload = _decodePcPayload(resp.data, '收藏歌单');
        final mixed = payload['mixed_collections'] as List<dynamic>? ?? const [];
        for (final item in mixed.whereType<Map<String, dynamic>>()) {
          final pl = item['playlist'];
          if (pl is Map<String, dynamic>) {
            addPlaylist(pl);
            fetchedAny = true;
          }
        }
        final hasMore = payload['has_more'] == true;
        final nextCursor = payload['next_cursor']?.toString().trim() ?? '';
        if (!hasMore ||
            nextCursor.isEmpty ||
            nextCursor == cursor ||
            !seenCursors.add(nextCursor)) {
          break;
        }
        cursor = nextCursor;
      }
      return fetchedAny;
    }

    var collectedOk = false;
    if (userId.isNotEmpty) {
      try {
        collectedOk = await fetchCollectedMixed(
          '/luna/pc/user/collection/mixed',
          {'user_id': userId},
        );
      } catch (e) {
        lastError ??= e;
      }
    }
    if (!collectedOk) {
      try {
        await fetchCollectedMixed('/luna/me/collection/mixed', const {});
      } catch (e) {
        lastError ??= e;
      }
    }

    if (results.isEmpty && lastError != null) {
      if (lastError is PlatformException) throw lastError;
      throw PlatformException('拉取汽水音乐歌单与收藏失败：$lastError');
    }
    return results;
  }

  Track? _parseMediaResource(Map<String, dynamic> item) {
    final resType = item['type']?.toString().trim();
    if (resType != null && resType.isNotEmpty && resType != 'track') {
      return null;
    }
    final entity = (item['entity'] is Map<String, dynamic>)
        ? item['entity'] as Map<String, dynamic>
        : item;
    final wrapper = entity['track_wrapper'];
    final track = (wrapper is Map<String, dynamic> && wrapper['track'] is Map<String, dynamic>)
        ? wrapper['track'] as Map<String, dynamic>
        : ((entity['track'] is Map<String, dynamic>)
            ? entity['track'] as Map<String, dynamic>
            : entity);
    final tid = track['id']?.toString() ?? '';
    if (tid.isEmpty) return null;
    final artists = (track['artists'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map((a) => a['name']?.toString() ?? '')
        .where((s) => s.isNotEmpty)
        .toList();
    final album = track['album'] as Map<String, dynamic>?;
    final isVip = _isTrackVip(track, entity);
    return Track(
      platformId: id,
      songId: tid,
      title: track['name']?.toString() ?? '未知歌曲',
      artists: artists,
      album: album?['name']?.toString() ?? '',
      coverUrl: _buildImageUrl(album?['url_cover'] as Map<String, dynamic>?),
      durationMs: (track['duration'] as num?)?.toInt() ?? 0,
      isVip: isVip,
    );
  }

  @override
  Future<PlaylistPage> getPlaylistPage(
    String playlistId, {
    int page = 1,
    int pageSize = 50,
    String? cursor,
  }) async {
    if (_sessionId.isEmpty) throw PlatformException('请先登录汽水音乐账号');
    final resp = await _dio.get<dynamic>(
      '$_baseUrl/luna/pc/playlist/detail',
      queryParameters: _pcQuery({
        'playlist_id': playlistId,
        'cursor': cursor ?? '',
        'count': pageSize.toString(),
      }),
      options: Options(headers: _pcHeaders()),
    );
    final payload = _decodePcPayload(resp.data, '歌单详情');
    final pl = payload['playlist'] as Map<String, dynamic>?;
    final summary = (pl != null ? _parsePlaylistItem(pl) : null) ??
        PlaylistSummary(
          platformId: id,
          playlistId: playlistId,
          title: '汽水歌单',
          trackCount: 0,
        );
    final resources = payload['media_resources'] as List<dynamic>? ?? const [];
    final tracks = resources
        .whereType<Map<String, dynamic>>()
        .map(_parseMediaResource)
        .whereType<Track>()
        .toList();
    final hasMore = payload['has_more'] == true;
    final nextCursor = payload['next_cursor']?.toString() ?? '';
    return PlaylistPage(
      summary: summary,
      tracks: tracks,
      hasMore: hasMore && nextCursor.isNotEmpty && nextCursor != (cursor ?? ''),
      nextCursor: nextCursor,
    );
  }

  @override
  Future<PlaylistDetail> getPlaylistDetail(String playlistId) async {
    if (_sessionId.isEmpty) throw PlatformException('请先登录汽水音乐账号');
    final tracks = <Track>[];
    var cursor = '';
    var complete = false;
    var skippedResources = false;
    PlaylistSummary? summary;
    while (true) {
      final resp = await _dio.get<dynamic>(
        '$_baseUrl/luna/pc/playlist/detail',
        queryParameters: _pcQuery({
          'playlist_id': playlistId,
          'cursor': cursor,
          'count': '100',
        }),
        options: Options(headers: _pcHeaders()),
      );
      final payload = _decodePcPayload(resp.data, '歌单详情');
      if (summary == null && payload['playlist'] is Map<String, dynamic>) {
        summary = _parsePlaylistItem(payload['playlist'] as Map<String, dynamic>);
      }
      final resources = payload['media_resources'] as List<dynamic>? ?? const [];
      for (final res in resources.whereType<Map<String, dynamic>>()) {
        final t = _parseMediaResource(res);
        if (t != null) { tracks.add(t); } else { skippedResources = true; }
      }
      final hasMore = payload['has_more'] == true;
      final nextCursor = payload['next_cursor']?.toString() ?? '';
      if (payload['has_more'] == false) { complete = true; break; }
      if (!hasMore || nextCursor.isEmpty || nextCursor == cursor) break;
      cursor = nextCursor;
    }
    return PlaylistDetail(
      summary: summary ??
          PlaylistSummary(
            platformId: id,
            playlistId: playlistId,
            title: '汽水歌单 $playlistId',
            trackCount: tracks.length,
          ),
      tracks: tracks,
      isComplete: complete && !skippedResources && summary != null,
    );
  }

  @override
  Future<PlaylistDetail> resolveInput(String input) async {
    final trimmed = input.trim();
    if (trimmed.isEmpty) throw PlatformException('请输入汽水音乐分享链接或歌单 ID');
    if (RegExp(r'^\d+$').hasMatch(trimmed)) {
      return getPlaylistDetail(trimmed);
    }
    final urlMatch = RegExp(r'https?://\S+').firstMatch(trimmed);
    if (urlMatch == null) {
      throw PlatformException('未识别的汽水音乐链接或 ID');
    }
    final resp = await _dio.get<String>(
      urlMatch.group(0)!,
      options: Options(
        followRedirects: true,
        headers: {'User-Agent': _webUa, 'Referer': 'https://qishui.douyin.com/'},
        responseType: ResponseType.plain,
      ),
    );
    final finalUrl = resp.realUri.toString();
    final html = resp.data ?? '';
    final plId = Uri.tryParse(finalUrl)?.queryParameters['playlist_id'] ??
        RegExp(r'"playlist_id":"?(\d+)"?').firstMatch(html)?.group(1);
    if (plId != null && plId.isNotEmpty) {
      return getPlaylistDetail(plId);
    }
    final trackId = Uri.tryParse(finalUrl)?.queryParameters['track_id'] ??
        RegExp(r'"track_id":"?(\d+)"?').firstMatch(html)?.group(1) ??
        RegExp(r'/qishui/song/(\d+)').firstMatch(finalUrl)?.group(1);
    if (trackId == null || trackId.isEmpty) {
      throw PlatformException('未能从汽水音乐分享页解析出歌曲或歌单 ID');
    }
    final trackInfo = await _fetchTrackPayload(trackId);
    final t = _parseMediaResource(trackInfo) ??
        Track(platformId: id, songId: trackId, title: '汽水曲目 $trackId', artists: const []);
    return PlaylistDetail(
      summary: PlaylistSummary(
        platformId: id,
        playlistId: 'track_$trackId',
        title: t.title,
        coverUrl: t.coverUrl,
        trackCount: 1,
        creatorName: t.artistDisplay,
      ),
      tracks: [t],
    );
  }

  Future<Map<String, dynamic>> _fetchTrackPayload(String trackId) async {
    if (_sessionId.isEmpty) throw PlatformException('请先登录汽水音乐账号');
    final bodyStr = jsonEncode({
      'track_id': trackId,
      'media_type': 'track',
      'queue_type': 'favorite_track_playlist',
      'scene_name': 'library',
    });
    final baseQuery = _pcQuery();
    var targetUri = Uri.parse('$_baseUrl/luna/pc/track_v2')
        .replace(queryParameters: baseQuery);
    final reqHeaders = _pcHeaders({
      'Content-Type': 'application/json; charset=utf-8',
      'X-SS-STUB': _md5HexUpper(bodyStr),
    });

    if (_signerUrl.isNotEmpty) {
      targetUri = await _signPcRequest(
        targetUri: targetUri,
        method: 'POST',
        body: bodyStr,
        headers: reqHeaders,
      );
    }

    final resp = await _dio.post<String>(
      targetUri.toString(),
      data: bodyStr,
      options: Options(
        headers: reqHeaders,
        responseType: ResponseType.plain,
      ),
    );
    final raw = resp.data ?? '';
    if (raw.trim().isNotEmpty) {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic> && decoded['track_player'] != null) {
        final formattedLyric = _formatSodaLyricMap(decoded['lyric'] as Map?);
        if (formattedLyric != null && formattedLyric.isNotEmpty) {
          if (_lyricCache.length >= 200) {
            _lyricCache.remove(_lyricCache.keys.first);
          }
          _lyricCache[trackId] = formattedLyric;
        }
        return decoded;
      }
    }
    if (_signerUrl.isNotEmpty) {
      throw PlatformException('签名取流未返回有效音频，请检查签名服务或登录状态');
    }
    // Fallback 1: web track_v2 GET (matches libresoda web_track_v2_url)
    try {
      final webResp = await _dio.get<dynamic>(
        '$_baseUrl/luna/pc/track_v2',
        queryParameters: {
          'track_id': trackId,
          'media_type': 'track',
          'aid': _aid,
          'device_platform': 'web',
          'channel': 'pc_web',
        },
        options: Options(headers: {
          'User-Agent': _webUa,
          if (_authCookieHeader().isNotEmpty) 'Cookie': _authCookieHeader(),
        }),
      );
      final webData = webResp.data is String
          ? (webResp.data.toString().trim().isEmpty
              ? null
              : jsonDecode(webResp.data as String))
          : webResp.data;
      if (webData is Map<String, dynamic> && webData['track_player'] != null) {
        return webData;
      }
    } catch (_) {}

    // Fallback 2: H5 SEO track endpoint (no app signature required)
    try {
      final seoResp = await _dio.get<dynamic>(
        'https://beta-luna.douyin.com/luna/h5/seo_track',
        queryParameters: {
          'track_id': trackId,
          'device_platform': 'web',
        },
        options: Options(headers: {
          'User-Agent': _webUa,
          if (_authCookieHeader().isNotEmpty) 'Cookie': _authCookieHeader(),
        }),
      );
      final seoData = seoResp.data is String
          ? (seoResp.data.toString().trim().isEmpty
              ? null
              : jsonDecode(seoResp.data as String))
          : seoResp.data;
      if (seoData is Map<String, dynamic>) {
        final seoTrack = seoData['seo_track'] as Map<String, dynamic>?;
        final trackPlayer = seoData['track_player'] ?? seoTrack?['track_player'];
        if (trackPlayer != null) {
          return {
            'track_player': trackPlayer,
            'track': seoTrack?['track'],
            if ((seoData['lyric'] ?? seoTrack?['lyric']) != null)
              'lyric': seoData['lyric'] ?? seoTrack?['lyric'],
          };
        }
      }
    } catch (_) {}

    // Fallback 3: luna/media-player
    final mpResp = await _dio.get<dynamic>(
      '$_baseUrl/luna/media-player',
      queryParameters: {
        ..._pcQuery(),
        'device_platform': 'web',
        'media_type': 'track',
        'media_id': trackId,
        'queue_type': 'search_one_track',
      },
      options: Options(headers: _pcHeaders({'User-Agent': _webUa})),
    );
    final mpData = (mpResp.data is String ? jsonDecode(mpResp.data as String) : mpResp.data)
        as Map<String, dynamic>;
    final infos = (mpData['player_infos'] as List<dynamic>?) ??
        (mpData['player_info'] != null ? [mpData['player_info']] : const []);
    if (infos.isEmpty) {
      throw PlatformException('汽水音乐未返回可用音频地址');
    }
    return {'track_player': infos.first};
  }

  void _collectStreamCandidates(
    dynamic node,
    List<Map<String, dynamic>> out, {
    String? inheritedAuth,
  }) {
    if (node is List) {
      for (final item in node) {
        _collectStreamCandidates(item, out, inheritedAuth: inheritedAuth);
      }
      return;
    }
    if (node is! Map) return;
    final map = node.cast<String, dynamic>();
    final meta = map['video_meta'] is Map
        ? (map['video_meta'] as Map).cast<String, dynamic>()
        : const <String, dynamic>{};
    final enc = (map['encrypt_info'] ?? map['EncryptInfo'] ?? map['encryptInfo'])
            is Map
        ? ((map['encrypt_info'] ?? map['EncryptInfo'] ?? map['encryptInfo'])
                as Map)
            .cast<String, dynamic>()
        : const <String, dynamic>{};
    final ownAuth = (map['spade_a'] ??
            map['SpadeA'] ??
            map['spadeA'] ??
            map['play_auth'] ??
            map['PlayAuth'] ??
            enc['spade_a'] ??
            enc['SpadeA'] ??
            enc['spadeA'] ??
            enc['play_auth'] ??
            enc['PlayAuth'] ??
            meta['spade_a'] ??
            meta['play_auth'])
        ?.toString()
        .trim();
    final auth = (ownAuth != null && ownAuth.isNotEmpty) ? ownAuth : inheritedAuth;
    final mainUrl = (map['main_url'] ??
            map['main_play_url'] ??
            map['MainPlayUrl'] ??
            map['MainUrl'] ??
            map['url'] ??
            map['play_url'])
        ?.toString()
        .trim();
    final backupUrl = (map['backup_url_1'] ??
            map['backup_play_url'] ??
            map['BackupPlayUrl'] ??
            map['backup_url'] ??
            map['BackupUrl'])
        ?.toString()
        .trim();
    if ((mainUrl != null && mainUrl.isNotEmpty) ||
        (backupUrl != null && backupUrl.isNotEmpty)) {
      out.add({
        ...meta,
        ...map,
        '_resolved_main': mainUrl ?? '',
        '_resolved_backup': backupUrl ?? '',
        if (auth != null && auth.isNotEmpty) '_resolved_auth': auth,
      });
    }
    for (final v in map.values) {
      if (v is Map || v is List) {
        _collectStreamCandidates(v, out, inheritedAuth: auth);
      }
    }
  }

  @override
  Future<ResolvedMediaStream> resolveTrackStream(
    Track track,
    AudioQuality requestedQuality,
  ) async {
    final payload = await _fetchTrackPayload(track.songId);
    final player = payload['track_player'] as Map<String, dynamic>?;
    final rawVm = player?['video_model'];
    final dynamic vm = rawVm is String
        ? (rawVm.trim().isNotEmpty ? jsonDecode(rawVm) : null)
        : rawVm;

    final candidates = <Map<String, dynamic>>[];
    if (vm != null) {
      _collectStreamCandidates(vm, candidates);
    }

    final trackObj = (payload['track'] ?? payload['track_info']) as Map<String, dynamic>?;
    final audioInfo = trackObj?['audio_info'] as Map<String, dynamic>?;
    if (audioInfo?['play_info_list'] != null) {
      _collectStreamCandidates(audioInfo!['play_info_list'], candidates);
    }

    if (candidates.isEmpty) {
      final urlPlayerInfo = player?['url_player_info']?.toString().trim() ?? '';
      if (urlPlayerInfo.isNotEmpty) {
        try {
          final piResp = await _dio.get<dynamic>(
            urlPlayerInfo,
            options: Options(headers: {
              'User-Agent': _webUa,
              if (_authCookieHeader().isNotEmpty) 'Cookie': _authCookieHeader(),
            }),
          );
          final piData = piResp.data is String
              ? jsonDecode(piResp.data as String)
              : piResp.data;
          _collectStreamCandidates(piData, candidates);
        } catch (_) {}
      }
    }

    if (candidates.isEmpty) {
      throw PlatformException(
        track.isVip || _account?.isVip != true
            ? '没有 VIP 权限：该汽水音乐曲目需要 VIP 权限才能播放或下载'
            : '该汽水音乐曲目暂无可用音频流',
      );
    }

    candidates.sort((a, b) {
      final brA = (a['bitrate'] ?? a['Bitrate'] ?? a['br'] ?? 0) as num;
      final brB = (b['bitrate'] ?? b['Bitrate'] ?? b['br'] ?? 0) as num;
      return brB.toInt().compareTo(brA.toInt());
    });

    Map<String, dynamic> chosen;
    if (requestedQuality.priority >= AudioQuality.lossless.priority) {
      chosen = candidates.first;
    } else if (requestedQuality == AudioQuality.high) {
      chosen = candidates.firstWhere(
        (c) => ((c['bitrate'] ?? c['Bitrate'] ?? c['br'] ?? 0) as num).toInt() <= 360000,
        orElse: () => candidates.first,
      );
    } else {
      chosen = candidates.last;
    }

    final mainUrl = chosen['_resolved_main']?.toString() ?? '';
    final backupUrl = chosen['_resolved_backup']?.toString() ?? '';
    final url = mainUrl.isNotEmpty ? mainUrl : backupUrl;
    if (url.isEmpty) {
      throw PlatformException('音频流下载地址为空');
    }
    final decryptKey = chosen['_resolved_auth']?.toString();
    final codec = (chosen['codec_type'] ?? chosen['format'] ?? chosen['vtype'] ?? '')
        .toString()
        .toLowerCase();
    final def = (chosen['definition'] ?? chosen['quality'] ?? '')
        .toString()
        .toLowerCase();
    final isFlac = codec.contains('flac') || def.contains('lossless');
    final ext = isFlac ? '.flac' : (codec.contains('mp3') ? '.mp3' : '.m4a');

    debugPrint(
      '[Soda] resolved ${track.songId}: ext=$ext quality=${isFlac ? 'lossless' : 'high'} '
      'hasDecryptKey=${decryptKey != null && decryptKey.isNotEmpty} '
      'candidates=${candidates.length}',
    );

    return ResolvedMediaStream(
      url: url,
      backupUrl: (backupUrl.isNotEmpty && backupUrl != url) ? backupUrl : null,
      extension: ext,
      actualQuality: isFlac ? AudioQuality.lossless : AudioQuality.high,
      expectedSize: (chosen['size'] ?? chosen['Size'] as num?) is num
          ? ((chosen['size'] ?? chosen['Size']) as num).toInt()
          : null,
      decryptKey: (decryptKey != null && decryptKey.isNotEmpty) ? decryptKey : null,
    );
  }

  @override
  Future<String?> fetchLyrics(Track track) async {
    final cached = _lyricCache[track.songId];
    if (cached != null && cached.isNotEmpty) return cached;
    try {
      Map<String, dynamic>? payload;
      if (_sessionId.isNotEmpty) {
        payload = await _fetchTrackPayload(track.songId);
      } else {
        final seoResp = await _dio.get<dynamic>(
          'https://beta-luna.douyin.com/luna/h5/seo_track',
          queryParameters: {'track_id': track.songId, 'device_platform': 'web'},
          options: Options(headers: {'User-Agent': _webUa}),
        );
        payload = seoResp.data is String
            ? jsonDecode(seoResp.data as String) as Map<String, dynamic>
            : seoResp.data as Map<String, dynamic>?;
      }
      final lyricMap =
          (payload?['lyric'] ?? (payload?['seo_track'] as Map?)?['lyric'])
              as Map?;
      final parsed = _formatSodaLyricMap(lyricMap);
      if (parsed == null || parsed.isEmpty) return null;
      if (_lyricCache.length >= 200) {
        _lyricCache.remove(_lyricCache.keys.first);
      }
      _lyricCache[track.songId] = parsed;
      return parsed;
    } catch (_) {
      return null;
    }
  }

  String? _formatSodaLyricMap(Map? lyricMap) {
    if (lyricMap == null) return null;
    final rawLyric = lyricMap['content']?.toString() ?? '';
    if (rawLyric.trim().isEmpty) return null;
    var parsed = _parseSodaLyric(rawLyric);

    String? extractTransContent(dynamic value) {
      if (value is String) return value;
      if (value is Map) {
        return (value['content'] ?? value['lyric'] ?? value['text'])
            ?.toString();
      }
      return null;
    }

    final translations = lyricMap['translations'];
    String? transRaw;
    if (translations is Map && translations.isNotEmpty) {
      final preferred = translations['zh'] ??
          translations['zh-Hans'] ??
          translations['cn'] ??
          translations['zh_cn'] ??
          translations.values.first;
      transRaw = extractTransContent(preferred);
    } else if (translations is List && translations.isNotEmpty) {
      for (final item in translations) {
        if (item is Map) {
          final lang = (item['lang'] ?? item['language'] ?? '')
              .toString()
              .toLowerCase();
          if (lang.contains('zh') || lang == 'cn') {
            transRaw = extractTransContent(item);
            if (transRaw != null && transRaw.trim().isNotEmpty) break;
          }
        }
      }
      transRaw ??= extractTransContent(translations.first);
    }

    if (transRaw != null && transRaw.trim().isNotEmpty) {
      parsed = '$parsed\n${_parseSodaLyric(transRaw)}';
    }
    return parsed;
  }

  String _parseSodaLyric(String raw) {
    final buf = StringBuffer();
    final lineReg = RegExp(r'^\[(\d+),(\d+)\](.*)$');
    final tagReg = RegExp(r'<[^>]*>');
    for (final rawLine in raw.split('\n')) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;
      final m = lineReg.firstMatch(line);
      if (m == null) {
        if (line.startsWith('[')) buf.writeln(line);
        continue;
      }
      final startMs = int.tryParse(m.group(1) ?? '') ?? 0;
      final text = (m.group(3) ?? '').replaceAll(tagReg, '').trim();
      final mm = (startMs ~/ 60000).toString().padLeft(2, '0');
      final ss = ((startMs % 60000) ~/ 1000).toString().padLeft(2, '0');
      final cc = ((startMs % 1000) ~/ 10).toString().padLeft(2, '0');
      buf.writeln('[$mm:$ss.$cc]$text');
    }
    final res = buf.toString().trim();
    return res.isEmpty ? raw : res;
  }

  @override
  Future<String> postProcessDownloadedFile(
    String rawFilePath,
    Track track,
    ResolvedMediaStream stream,
  ) async {
    return SodaDecryptor.decryptFileInPlace(rawFilePath, stream.decryptKey);
  }
}
