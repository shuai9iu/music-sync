import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../core/models/audio_quality.dart';
import '../../core/models/platform_account.dart';
import '../../core/models/playlist.dart';
import '../../core/models/track.dart';
import '../../core/platform/music_platform.dart';
import 'netease_cookie_jar.dart';
import 'netease_crypto.dart';
import 'netease_xeapi.dart';

class NeteasePlatform extends MusicPlatformAdapter
    implements
        AuthorizedDownloadSource,
        PlaybackAccessSource,
        StrictSessionVerificationSource,
        BrowserVerificationCookieSource {
  NeteasePlatform({Dio? dio})
    : _dio =
          dio ??
          Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 12),
              receiveTimeout: const Duration(seconds: 25),
              headers: {'User-Agent': _eapiUserAgent},
              validateStatus: (status) => status != null && status < 500,
            ),
          ) {
    if (!kIsWeb && _dio.httpClientAdapter is IOHttpClientAdapter) {
      (_dio.httpClientAdapter as IOHttpClientAdapter).createHttpClient = () {
        final client = HttpClient();
        client.findProxy = (_) => 'DIRECT';
        return client;
      };
    }
  }

  static const String _eapiHost = 'https://interfacepc.music.163.com';
  static const String _eapiUserAgent =
      'NeteaseMusic 9.0.90/5038 (iPhone; iOS 16.2; zh_CN)';
  static const String _weapiUserAgent =
      'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36 Edg/124.0.0.0';
  static const String _androidUserAgent =
      'NeteaseMusic/9.5.61.260802021928(9005061);Dalvik/2.1.0 '
      '(Linux; U; Android 12; HBN-AL00 Build/cd737a2.0)';
  static const String _xeapiKeyUrl =
      'https://interface.music.163.com/api/gorilla/anti/crawler/security/key/get';
  static const String _anonymousUrl =
      'https://interface3.music.163.com/xeapi/register/anonimous';
  static final Uri _weapiOrigin = Uri.parse('https://music.163.com/');
  static const int _identityVersion = 2;

  final Dio _dio;
  final Random _random = Random.secure();
  final NeteaseCookieJar _cookieJar = NeteaseCookieJar();
  NeteaseCookieJar? _loginCookieJar;
  bool _loginGuestAttempted = false;
  String? _loginGuestError;
  DateTime? _loginGuestFailedAt;

  String _deviceId = '';
  String _anonymousDeviceId = '';
  XeapiPublicKey? _xeapiKey;
  PlatformAccount? _account;
  bool _guestBootstrapComplete = false;
  bool _guestBootstrapAttempted = false;
  bool _anonymousTokenVerified = false;
  String? _guestBootstrapError;
  DateTime? _guestBootstrapFailedAt;
  Future<void>? _guestBootstrapFuture;
  final Map<String, ({PlaylistSummary summary, List<int> trackIds})>
  _playlistCache = {};

  @override
  String get id => 'netease';

  @override
  String get displayName => '网易云音乐';

  @override
  String get shortName => '网易云';

  @override
  IconData get icon => Icons.cloud_queue_rounded;

  @override
  Color get accentColor => const Color(0xFFD32F2F);

  @override
  String get loginHint => '支持官方客户端扫码登录、短信/密码登录，或粘贴包含 MUSIC_U=... 的完整 Cookie。';

  @override
  PlatformCapabilities get capabilities => const PlatformCapabilities(
    supportsQrLogin: true,
    supportsCookieLogin: true,
    supportsSmsLogin: true,
    supportsPasswordLogin: true,
    supportsSearch: true,
    supportsUserPlaylists: true,
    supportsPlaylistLink: true,
    supportedQualities: [
      AudioQuality.master,
      AudioQuality.surround,
      AudioQuality.hires,
      AudioQuality.lossless,
      AudioQuality.high,
      AudioQuality.standard,
    ],
  );

  @override
  PlatformAccount? get currentAccount => _account;

  String _ensureDeviceId() {
    if (_deviceId.isNotEmpty) return _deviceId;
    const chars = '0123456789ABCDEF';
    _deviceId = List.generate(
      32,
      (_) => chars[_random.nextInt(chars.length)],
    ).join();
    return _deviceId;
  }

  @override
  Map<String, String> browserVerificationCookies() => _cookieJar.toValueMap();

  @override
  Future<void> restoreSession(Map<String, dynamic>? saved) async {
    _cookieJar.clear();
    _clearLoginAttempt();
    _loginGuestError = null;
    _loginGuestFailedAt = null;
    _account = null;
    _deviceId = '';
    _anonymousDeviceId = '';
    _xeapiKey = null;
    _guestBootstrapComplete = false;
    _guestBootstrapAttempted = false;
    _anonymousTokenVerified = false;
    _guestBootstrapError = null;
    _guestBootstrapFailedAt = null;
    _guestBootstrapFuture = null;

    if (saved == null) {
      _ensureDeviceId();
      _ensureIdentitySeeds();
      return;
    }

    _deviceId = (saved['deviceId'] as String?) ?? '';
    _ensureDeviceId();

    final rawJar = saved['cookieJar'];
    if (rawJar != null) {
      _cookieJar.restoreJson(rawJar);
    }
    final rawCookies = saved['cookies'];
    if (rawCookies is Map) {
      final legacy = rawCookies.map(
        (key, value) => MapEntry(key.toString(), value?.toString() ?? ''),
      );
      for (final entry in legacy.entries) {
        if (!_cookieJar.hasName(entry.key) && entry.value.isNotEmpty) {
          final temporary = NeteaseCookieJar()
            ..importLegacy({entry.key: entry.value});
          for (final cookie in temporary.all) {
            _cookieJar.put(cookie);
          }
        }
      }
    }

    _anonymousDeviceId = saved['anonymousDeviceId']?.toString() ?? '';
    final musicA = _cookieJar.valueFor(
      'MUSIC_A',
      Uri.parse('https://music.163.com/'),
    );
    if (musicA == null) {
      _cookieJar.removeByName('MUSIC_A');
      _anonymousDeviceId = '';
    } else if (musicA.isNotEmpty) {
      if (_anonymousDeviceId.isEmpty) {
        _anonymousDeviceId = _deviceId;
      } else if (_anonymousDeviceId != _deviceId) {
        // The anonymous token is bound to a device. Never reuse it after a
        // device identity change or across imported sessions.
        _cookieJar.removeByName('MUSIC_A');
        _anonymousDeviceId = '';
      }
    }

    final rawXeapiKey = saved['xeapiKey'];
    _xeapiKey = XeapiPublicKey.fromJson(rawXeapiKey);
    _anonymousTokenVerified = saved['anonymousTokenVerified'] == true;
    _guestBootstrapComplete =
        _anonymousTokenVerified &&
        saved['anonymousDeviceId']?.toString() == _deviceId &&
        (_cookieJar.valueFor('MUSIC_A', _weapiOrigin) ?? '').isNotEmpty;
    _guestBootstrapAttempted = _guestBootstrapComplete;

    final rawAccount = saved['account'];
    if (rawAccount is Map) {
      _account = PlatformAccount.fromJson(
        rawAccount.map((key, value) => MapEntry(key.toString(), value)),
      );
    }
    _ensureIdentitySeeds();
  }

  @override
  Map<String, dynamic>? exportSession() {
    _ensureIdentitySeeds();
    return {
      'identityVersion': _identityVersion,
      'deviceId': _ensureDeviceId(),
      'anonymousDeviceId': _anonymousDeviceId,
      'cookies': _cookieJar.toValueMap(),
      'cookieJar': _cookieJar.toJson(),
      'xeapiKey': _xeapiKey?.toJson(),
      'guestBootstrapComplete': _guestBootstrapComplete,
      'anonymousTokenVerified': _anonymousTokenVerified,
      'account': _account?.toJson(),
    };
  }

  NeteaseCookieJar _beginLoginAttempt() {
    _ensureIdentitySeeds();
    final jar = NeteaseCookieJar();
    const carryNames = {
      '__csrf',
      'NMTID',
      '_ntes_nuid',
      '_ntes_nnid',
      'WNMCID',
      '__remember_me',
      'WEVNSM',
      'ntes_kaola_ad',
      'MUSIC_A',
    };
    for (final cookie in _cookieJar.all) {
      if (carryNames.contains(cookie.name)) {
        jar.put(cookie);
      }
    }
    final failedAt = _loginGuestFailedAt;
    final inCooldown =
        failedAt != null &&
        DateTime.now().difference(failedAt) < const Duration(minutes: 5);
    _loginCookieJar = jar;
    _loginGuestAttempted = inCooldown && _loginGuestError != null;
    if (!_loginGuestAttempted) {
      _loginGuestError = null;
      _loginGuestFailedAt = null;
    }
    return jar;
  }

  NeteaseCookieJar _ensureLoginAttempt() =>
      _loginCookieJar ?? _beginLoginAttempt();

  void _clearLoginAttempt([NeteaseCookieJar? jar]) {
    if (jar != null && !identical(_loginCookieJar, jar)) return;
    _loginCookieJar = null;
    _loginGuestAttempted = false;
    // Keep _loginGuestError/_loginGuestFailedAt as a short cross-attempt
    // cooldown so rapidly refreshing QR codes cannot hammer guest registration.
  }

  Future<void> _tryLoginGuestIdentity(
    NeteaseCookieJar jar, {
    bool force = false,
    bool required = false,
  }) async {
    _ensureIdentitySeeds(jar);
    if (_hasAccountCookieIn(jar)) return;
    final existing = _cookieValueIn(jar, 'MUSIC_A', _weapiOrigin);
    if (existing.isNotEmpty &&
        _anonymousDeviceId == _deviceId &&
        _anonymousTokenVerified) {
      _guestBootstrapComplete = true;
      return;
    }
    if (_loginGuestAttempted && !force) {
      if (required && _loginGuestError != null) {
        throw PlatformException(
          '网易云游客身份尚未建立：$_loginGuestError',
          code: 'GUEST_BOOTSTRAP_FAILED',
        );
      }
      return;
    }
    _loginGuestAttempted = true;
    _loginGuestError = null;
    NeteaseCookie? previousToken;
    for (final cookie in jar.all) {
      if (cookie.name == 'MUSIC_A') previousToken = cookie;
    }
    if (previousToken != null) jar.removeByName('MUSIC_A');
    try {
      await _bootstrapGuestIdentity(jar: jar);
    } catch (error) {
      if (previousToken != null) jar.put(previousToken);
      _loginGuestError = error.toString();
      _loginGuestFailedAt = DateTime.now();
      if (required) rethrow;
    }
  }

  void _commitLoginJar(NeteaseCookieJar jar) {
    _cookieJar.clear();
    for (final cookie in jar.all) {
      _cookieJar.put(cookie);
    }
    _clearLoginAttempt(jar);
    _loginGuestError = null;
    _loginGuestFailedAt = null;
    _guestBootstrapComplete = true;
    _guestBootstrapAttempted = true;
    _guestBootstrapError = null;
    _guestBootstrapFailedAt = null;
  }

  void _ensureIdentitySeeds([NeteaseCookieJar? jar]) {
    final target = jar ?? _cookieJar;
    final deviceId = _ensureDeviceId();
    final now = DateTime.now().toUtc();
    final expires = now.add(const Duration(days: 365));
    void seed(String name, String value) {
      if (target.hasName(name)) return;
      target.put(
        NeteaseCookie(
          name: name,
          value: value,
          domain: '.music.163.com',
          path: '/',
          hostOnly: false,
          secure: true,
          httpOnly: true,
          expiresAt: expires,
        ),
      );
    }

    seed('__csrf', _randomHex(32));
    seed('NMTID', _randomHex(32));
    seed('_ntes_nuid', _randomHex(32));
    seed('_ntes_nnid', '${_randomHex(32)},${now.millisecondsSinceEpoch}');
    seed(
      'WNMCID',
      '${_randomAlphaNumeric(6)}.${now.millisecondsSinceEpoch ~/ 1000}.01.0',
    );
    seed('__remember_me', 'true');
    seed('WEVNSM', '1.0.0');
    seed('ntes_kaola_ad', '1');
    if (identical(target, _cookieJar)) {
      if (!_cookieJar.hasName('MUSIC_A')) {
        _anonymousDeviceId = '';
        _guestBootstrapComplete = false;
      } else if (_anonymousDeviceId.isEmpty) {
        _anonymousDeviceId = deviceId;
      }
    }
  }

  String _randomHex(int length) {
    const chars = '0123456789abcdef';
    return List.generate(
      length,
      (_) => chars[_random.nextInt(chars.length)],
    ).join();
  }

  String _randomAlphaNumeric(int length) {
    const chars = 'abcdefghijklmnopqrstuvwxyz0123456789';
    return List.generate(
      length,
      (_) => chars[_random.nextInt(chars.length)],
    ).join();
  }

  String _cookieValueIn(NeteaseCookieJar jar, String name, Uri uri) {
    final value = jar.valueFor(name, uri);
    if (value == null) {
      throw PlatformException(
        '网易云身份 Cookie「$name」出现冲突，为避免串号已停止请求',
        code: 'COOKIE_CONFLICT',
      );
    }
    return value;
  }

  String _cookieValue(String name, Uri uri) =>
      _cookieValueIn(_cookieJar, name, uri);

  bool _hasAccountCookieIn(NeteaseCookieJar jar) =>
      _cookieValueIn(jar, 'MUSIC_U', _weapiOrigin).isNotEmpty;

  bool get _hasAccountCookie => _hasAccountCookieIn(_cookieJar);

  Future<void> _tryGuestIdentity({
    bool force = false,
    bool required = false,
  }) async {
    _ensureIdentitySeeds();
    if (_hasAccountCookie) return;
    final failedAt = _guestBootstrapFailedAt;
    if (!force &&
        _guestBootstrapAttempted &&
        _guestBootstrapError != null &&
        failedAt != null &&
        DateTime.now().difference(failedAt) >= const Duration(minutes: 5)) {
      force = true;
    }
    final existing = _cookieValue('MUSIC_A', _weapiOrigin);
    if (existing.isNotEmpty && _anonymousDeviceId == _deviceId) {
      _guestBootstrapComplete = true;
      return;
    }
    if (_guestBootstrapAttempted && !force) {
      if (required && _guestBootstrapError != null) {
        throw PlatformException(
          '网易云游客身份尚未建立：$_guestBootstrapError',
          code: 'GUEST_BOOTSTRAP_FAILED',
        );
      }
      return;
    }

    final active = _guestBootstrapFuture;
    if (active != null) {
      try {
        await active;
      } catch (error) {
        if (required) rethrow;
      }
      return;
    }

    _guestBootstrapAttempted = true;
    _guestBootstrapError = null;
    final future = _bootstrapGuestIdentity();
    _guestBootstrapFuture = future;
    try {
      await future;
    } catch (error) {
      _guestBootstrapError = error.toString();
      _guestBootstrapFailedAt = DateTime.now();
      if (required) rethrow;
    } finally {
      if (identical(_guestBootstrapFuture, future)) {
        _guestBootstrapFuture = null;
      }
    }
  }

  Future<void> _bootstrapGuestIdentity({NeteaseCookieJar? jar}) async {
    final target = jar ?? _cookieJar;
    var key = _xeapiKey;
    if (key == null || !key.isValid) {
      key = await _registerXeapiKey();
      _xeapiKey = key;
    }

    var response = await _postXeapiAnonymous(key, jar: target);
    var decoded = _decodeResponseObject(response);
    if (_responseCode(decoded) == 50000005) {
      key = await _registerXeapiKey(forceRefresh: true);
      _xeapiKey = key;
      response = await _postXeapiAnonymous(key, jar: target);
      decoded = _decodeResponseObject(response);
    }
    _throwOnBusinessFailure(decoded, action: '建立网易云游客身份');

    final token = _anonymousTokenFromHeaders(
      response.headers,
      response.requestOptions.uri,
    );
    if (token == null || token.isEmpty) {
      throw PlatformException(
        '网易云没有返回有效的游客身份 MUSIC_A，已停止继续登录以免触发风控',
        code: 'ANONYMOUS_TOKEN_MISSING',
      );
    }

    _applyResponseCookies(
      response.headers,
      response.requestOptions.uri,
      jar: target,
      skipMusicA: true,
    );
    final anonymous = NeteaseCookie(
      name: 'MUSIC_A',
      value: token,
      domain: '.music.163.com',
      path: '/',
      hostOnly: false,
      secure: true,
      httpOnly: true,
      expiresAt: DateTime.now().toUtc().add(const Duration(days: 365)),
    );
    target.put(anonymous);
    if (!identical(target, _cookieJar)) {
      _cookieJar.put(anonymous);
    }
    _anonymousDeviceId = _deviceId;
    _anonymousTokenVerified = true;
    _guestBootstrapComplete = true;
    _guestBootstrapAttempted = true;
    _guestBootstrapError = null;
    _guestBootstrapFailedAt = null;
  }

  Future<XeapiPublicKey> _registerXeapiKey({bool forceRefresh = false}) async {
    final existing = _xeapiKey;
    if (!forceRefresh && existing != null && existing.isValid) return existing;

    final nonce = List.generate(
      16,
      (_) => _random.nextInt(10).toString(),
    ).join();
    final timestamp = DateTime.now().millisecondsSinceEpoch.toString();
    final fields = <MapEntry<String, String>>[
      const MapEntry('appVersion', '9.5.61'),
      MapEntry('currentKeyVersion', existing?.version ?? ''),
      MapEntry('deviceId', _deviceId),
      MapEntry('nonce', nonce),
      const MapEntry('os', 'android'),
      const MapEntry('requestType', 'active'),
      MapEntry('signature', NeteaseXeapi.signature(timestamp, nonce)),
      const MapEntry('t1', ''),
      const MapEntry('t2', ''),
      MapEntry('timestamp', timestamp),
      const MapEntry('uid', ''),
    ];
    final response = await _post(
      Uri.parse(_xeapiKeyUrl),
      data: NeteaseXeapi.encodeForm(fields),
      headers: {
        'User-Agent': _androidUserAgent,
        'Cookie': 'deviceId=${_encodeUriComponent(_deviceId)}',
      },
    );
    final decoded = _decodeResponseObject(response);
    _throwOnBusinessFailure(decoded, action: '获取网易云协议密钥');
    final data = _asStringMap(decoded['data']);
    final encrypted = data?['encryptedData']?.toString() ?? '';
    final responseSignature = data?['signature']?.toString() ?? '';
    final responseTimestamp = data?['timestamp'];
    final timestampText = responseTimestamp is num
        ? responseTimestamp.toInt().toString()
        : responseTimestamp?.toString() ?? '';
    final expectedSignature = NeteaseXeapi.signature(timestampText, nonce);
    if (timestampText.isEmpty ||
        responseSignature.isEmpty ||
        responseSignature != expectedSignature) {
      throw PlatformException(
        '网易云协议密钥响应签名校验失败，已拒绝使用',
        code: 'XEAPI_SIGNATURE_INVALID',
      );
    }
    final key = NeteaseXeapi.decryptServerKey(encrypted);
    if (key == null) {
      throw PlatformException('网易云协议密钥内容损坏或版本不兼容', code: 'XEAPI_KEY_INVALID');
    }
    return key;
  }

  Future<Response<dynamic>> _postXeapiAnonymous(
    XeapiPublicKey key, {
    NeteaseCookieJar? jar,
  }) async {
    final target = jar ?? _cookieJar;
    final fields = NeteaseXeapi.encodeRequest({
      'username': NeteaseXeapi.anonymousUsername(_deviceId),
    }, key);
    final body = NeteaseXeapi.encodeForm(fields.entries.toList());
    final buildver = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cookie = _xeapiCookieHeader(buildver, jar: target);
    final musicU = _cookieValueIn(target, 'MUSIC_U', _weapiOrigin);
    return _post(
      Uri.parse(_anonymousUrl),
      data: body,
      headers: {
        'User-Agent': _androidUserAgent,
        'X-Client-Enc-State': 'ENCRYPTED',
        'x-aeapi': 'true',
        'x-deviceid': _deviceId,
        'x-os': 'android',
        'x-osver': '16',
        'x-appver': '9.1.65',
        'x-sdeviceid': _deviceId,
        'x-buildver': buildver.toString(),
        if (musicU.isNotEmpty) 'x-music-u': musicU,
        if (cookie.isNotEmpty) 'Cookie': cookie,
      },
    );
  }

  String _xeapiCookieHeader(int buildver, {NeteaseCookieJar? jar}) {
    final target = jar ?? _cookieJar;
    final cookies = <MapEntry<String, String>>[];
    final musicU = _cookieValueIn(target, 'MUSIC_U', _weapiOrigin);
    final musicA = _cookieValueIn(target, 'MUSIC_A', _weapiOrigin);
    final csrf = _cookieValueIn(target, '__csrf', _weapiOrigin);
    final nmtid = _cookieValueIn(target, 'NMTID', _weapiOrigin);
    if (musicU.isNotEmpty) {
      cookies.add(MapEntry('MUSIC_U', musicU));
    } else if (musicA.isNotEmpty) {
      cookies.add(MapEntry('MUSIC_A', musicA));
    }
    if (csrf.isNotEmpty) cookies.add(MapEntry('__csrf', csrf));
    if (nmtid.isNotEmpty) cookies.add(MapEntry('NMTID', nmtid));
    cookies.addAll([
      const MapEntry('os', 'android'),
      const MapEntry('osver', '16'),
      const MapEntry('appver', '9.1.65'),
      MapEntry('buildver', buildver.toString()),
      const MapEntry('channel', 'netease'),
      MapEntry('deviceId', _deviceId),
      MapEntry('sDeviceId', _deviceId),
    ]);
    return cookies
        .map((entry) => '${entry.key}=${_encodeUriComponent(entry.value)}')
        .join('; ');
  }

  Future<Response<dynamic>> _post(
    Uri uri, {
    required Object data,
    required Map<String, dynamic> headers,
  }) async {
    try {
      final response = await _dio.post<dynamic>(
        uri.toString(),
        data: data,
        options: Options(
          contentType: Headers.formUrlEncodedContentType,
          headers: headers,
          responseType: ResponseType.bytes,
        ),
      );
      _throwOnHttpFailure(response);
      return response;
    } on DioException catch (error) {
      final response = error.response;
      if (response?.statusCode == 429) {
        throw PlatformException('网易云操作过于频繁，请稍后再试', code: '429');
      }
      if (response?.statusCode == 403) {
        throw VerificationRequiredException('网易云要求完成安全验证，请稍后重试', code: '403');
      }
      throw PlatformException(
        '网易云网络请求失败：${error.message ?? error.type.name}',
        code: error.type.name,
      );
    }
  }

  void _throwOnHttpFailure(Response<dynamic> response) {
    final status = response.statusCode ?? 0;
    if (status >= 200 && status < 300) return;
    final retryAfter = response.headers.value('retry-after');
    final suffix = retryAfter?.isNotEmpty == true
        ? '，建议等待 $retryAfter 秒'
        : '，请稍后再试';
    if (status == 429) {
      throw PlatformException('网易云操作过于频繁$suffix', code: '429');
    }
    if (status == 403) {
      throw VerificationRequiredException('网易云要求完成安全验证$suffix', code: '403');
    }
    throw PlatformException(
      '网易云请求失败（HTTP $status）$suffix',
      code: status > 0 ? status.toString() : null,
    );
  }

  Future<void> _resetAndRetryGuest() async {
    _cookieJar.removeByName('MUSIC_A');
    _anonymousDeviceId = '';
    _guestBootstrapComplete = false;
    _guestBootstrapAttempted = false;
    _guestBootstrapError = null;
    _guestBootstrapFailedAt = null;
    await _tryGuestIdentity(force: true, required: true);
  }

  Future<Map<String, dynamic>> _withGuestRetry(
    Future<Map<String, dynamic>> Function() request,
  ) async {
    var response = await request();
    if (_responseCode(response) != 50000005) return response;
    try {
      await _resetAndRetryGuest();
    } catch (_) {
      return response;
    }
    response = await request();
    return response;
  }

  Future<Map<String, dynamic>> _withLoginGuestRetry(
    NeteaseCookieJar jar,
    Future<Map<String, dynamic>> Function() request,
  ) async {
    var response = await request();
    if (_responseCode(response) != 50000005) return response;
    jar.removeByName('MUSIC_A');
    _loginGuestAttempted = false;
    _loginGuestError = null;
    try {
      await _tryLoginGuestIdentity(jar, force: true, required: true);
    } catch (_) {
      return response;
    }
    return request();
  }

  Future<Map<String, dynamic>> _loginEapiRaw(
    String path,
    Map<String, dynamic> params,
  ) async {
    final jar = _ensureLoginAttempt();
    await _tryLoginGuestIdentity(jar);
    return _withLoginGuestRetry(jar, () => _eapiSend(path, params, jar: jar));
  }

  Future<Map<String, dynamic>> _loginWeapi(
    String path,
    Map<String, dynamic> params,
  ) async {
    final jar = _ensureLoginAttempt();
    await _tryLoginGuestIdentity(jar);
    return _withLoginGuestRetry(jar, () => _weapiSend(path, params, jar: jar));
  }

  Future<Map<String, dynamic>> _eapiRaw(
    String path,
    Map<String, dynamic> params, {
    bool requireGuest = false,
  }) async {
    await _tryGuestIdentity(
      force: requireGuest && !_guestBootstrapAttempted,
      required: false,
    );
    return _withGuestRetry(() => _eapiSend(path, params));
  }

  Future<Map<String, dynamic>> _eapiSend(
    String path,
    Map<String, dynamic> params, {
    NeteaseCookieJar? jar,
  }) async {
    final target = jar ?? _cookieJar;
    final uri = Uri.parse('$_eapiHost/eapi$path');
    final headerMap = _clientHeader(uri, jar: target);
    final body = <String, dynamic>{
      ...params,
      'e_r': false,
      'header': headerMap,
    };
    final encryptedParams = NeteaseCrypto.eapiParams(
      '/api$path',
      jsonEncode(body),
    );
    final isLoginAttempt = jar != null && identical(jar, _loginCookieJar);
    final cookieHeader = isLoginAttempt
        ? _profileCookieHeader(headerMap)
        : target.headerFor(uri);
    if (cookieHeader == null) {
      throw PlatformException(
        '网易云身份 Cookie 存在冲突，为避免串号已停止请求',
        code: 'COOKIE_CONFLICT',
      );
    }
    final response = await _post(
      uri,
      data: 'params=$encryptedParams',
      headers: {
        'User-Agent': _eapiUserAgent,
        if (cookieHeader.isNotEmpty) 'Cookie': cookieHeader,
      },
    );
    _applyResponseCookies(response.headers, uri, jar: target);
    return _decodeResponseObject(response);
  }

  Future<Map<String, dynamic>> _weapiSend(
    String path,
    Map<String, dynamic> params, {
    NeteaseCookieJar? jar,
  }) async {
    final target = jar ?? _cookieJar;
    final uri = Uri.parse('https://music.163.com/weapi$path');
    final csrf = _cookieValueIn(target, '__csrf', uri);
    final payload = <String, dynamic>{
      ...params,
      'e_r': false,
      if (csrf.isNotEmpty) 'csrf_token': csrf,
    };
    final enc = NeteaseCrypto.weapiParams(jsonEncode(payload));
    final cookieHeader = target.headerFor(uri);
    if (cookieHeader == null) {
      throw PlatformException(
        '网易云身份 Cookie 存在冲突，为避免串号已停止请求',
        code: 'COOKIE_CONFLICT',
      );
    }
    final response = await _post(
      uri,
      data: {'params': enc.params, 'encSecKey': enc.encSecKey},
      headers: {
        'User-Agent': _weapiUserAgent,
        'Referer': 'https://music.163.com',
        if (cookieHeader.isNotEmpty) 'Cookie': cookieHeader,
      },
    );
    _applyResponseCookies(response.headers, uri, jar: target);
    return _decodeResponseObject(response);
  }

  Map<String, String> _clientHeader(Uri uri, {NeteaseCookieJar? jar}) {
    final target = jar ?? _cookieJar;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final requestSuffix = _random.nextInt(1000).toString().padLeft(4, '0');
    final header = <String, String>{
      'osver': 'Microsoft-Windows-10-Professional-build-19045-64bit',
      'deviceId': _ensureDeviceId(),
      'os': 'pc',
      'appver': '3.1.17.204416',
      'versioncode': '140',
      'mobilename': '',
      'buildver': '${nowMs ~/ 1000}',
      'resolution': '1920x1080',
      '__csrf': _cookieValueIn(target, '__csrf', uri),
      'channel': 'netease',
      'requestId': '${nowMs}_$requestSuffix',
    };
    final musicU = _cookieValueIn(target, 'MUSIC_U', uri);
    final musicA = _cookieValueIn(target, 'MUSIC_A', uri);
    final nmtid = _cookieValueIn(target, 'NMTID', uri);
    if (musicU.isNotEmpty) header['MUSIC_U'] = musicU;
    if (musicA.isNotEmpty) header['MUSIC_A'] = musicA;
    if (nmtid.isNotEmpty) header['NMTID'] = nmtid;
    return header;
  }

  String _profileCookieHeader(Map<String, String> header) => header.entries
      .map(
        (entry) =>
            '${_encodeUriComponent(entry.key)}=${_encodeUriComponent(entry.value)}',
      )
      .join('; ');

  String _encodeUriComponent(String value) {
    final bytes = utf8.encode(value);
    const hex = '0123456789ABCDEF';
    final result = StringBuffer();
    for (final byte in bytes) {
      final safe =
          (byte >= 0x61 && byte <= 0x7a) ||
          (byte >= 0x41 && byte <= 0x5a) ||
          (byte >= 0x30 && byte <= 0x39) ||
          const {
            0x2d,
            0x5f,
            0x2e,
            0x21,
            0x7e,
            0x2a,
            0x27,
            0x28,
            0x29,
          }.contains(byte);
      if (safe) {
        result.writeCharCode(byte);
      } else {
        result
          ..write('%')
          ..write(hex[byte >> 4])
          ..write(hex[byte & 0x0f]);
      }
    }
    return result.toString();
  }

  Future<Map<String, dynamic>> _eapi(
    String path,
    Map<String, dynamic> params, {
    bool requireGuest = false,
  }) async {
    final response = await _eapiRaw(path, params, requireGuest: requireGuest);
    _throwOnBusinessFailure(response, action: '网易云请求');
    return response;
  }

  @override
  @override
  Future<PlatformAccount?> verifyRestoredSession() async {
    if (!_hasAccountCookie) return null;
    try {
      return await _verifyAccountStrict();
    } on PlatformException catch (error) {
      if (const {
        '301',
        '302',
        '401',
        '403',
        'ACCOUNT_IDENTITY_MISSING',
        'COOKIE_CONFLICT',
        'LOGIN_REQUIRED',
        'MUSIC_U_MISSING',
      }.contains(error.code)) {
        _account = null;
        return null;
      }
      rethrow;
    }
  }

  @override
  Future<PlatformAccount?> refreshAccount() async {
    if (!_hasAccountCookie) {
      _account = null;
      return null;
    }
    try {
      return await _verifyAccountStrict();
    } on VerificationRequiredException {
      rethrow;
    } on PlatformException catch (error) {
      if (const {
        '301',
        '302',
        '401',
        '403',
        'ACCOUNT_IDENTITY_MISSING',
        'COOKIE_CONFLICT',
        'LOGIN_REQUIRED',
        'MUSIC_U_MISSING',
      }.contains(error.code)) {
        _account = null;
        return null;
      }
      if (const {
        'connectionTimeout',
        'sendTimeout',
        'receiveTimeout',
        'connectionError',
        'unknown',
      }.contains(error.code)) {
        return _account;
      }
      rethrow;
    }
  }

  Future<PlatformAccount> _verifyAccountStrict({NeteaseCookieJar? jar}) async {
    final target = jar ?? _cookieJar;
    if (!_hasAccountCookieIn(target)) {
      throw PlatformException('请先登录网易云音乐账号', code: 'LOGIN_REQUIRED');
    }
    final response = await _weapiSend(
      '/w/nuser/account/get',
      const {},
      jar: target,
    );
    _throwOnBusinessFailure(response, action: '读取网易云账号');
    final profile = _asStringMap(response['profile']);
    if (profile == null || profile['userId'] == null) {
      throw PlatformException(
        '网易云已接受请求，但没有返回有效账号身份',
        code: 'ACCOUNT_IDENTITY_MISSING',
      );
    }
    final account = _asStringMap(response['account']);
    final vipType =
        (account?['vipType'] as num?)?.toInt() ??
        (profile['vipType'] as num?)?.toInt() ??
        0;
    _account = PlatformAccount(
      platformId: id,
      userId: profile['userId'].toString(),
      nickname: profile['nickname']?.toString() ?? '网易云用户',
      avatarUrl: profile['avatarUrl']?.toString(),
      isVip: vipType > 0,
      vipLabel: vipType > 0 ? '黑胶 VIP' : '普通账号',
      loggedInAt: DateTime.now(),
    );
    return _account!;
  }

  @override
  Future<QrLoginSession> startQrLogin() async {
    final jar = _beginLoginAttempt();
    try {
      await _tryLoginGuestIdentity(jar);
      final response = await _withLoginGuestRetry(
        jar,
        () => _eapiSend('/login/qrcode/unikey', const {'type': 3}, jar: jar),
      );
      _throwOnBusinessFailure(response, action: '获取网易云二维码');
      final key = response['unikey']?.toString() ?? '';
      if (!_isValidQrKey(key)) {
        throw PlatformException(
          '获取网易云二维码 key 失败',
          code: response['code']?.toString(),
        );
      }
      final warning = _loginGuestError ?? _guestBootstrapError;
      return QrLoginSession(
        key: key,
        qrContent: Uri.https('music.163.com', '/login', {
          'codekey': key,
        }).toString(),
        warning: warning == null
            ? null
            : '游客身份初始化失败，登录可能触发网易云风控。'
                  ' 可在五分钟后重试或使用网页登录。\n$warning',
      );
    } catch (_) {
      _clearLoginAttempt(jar);
      rethrow;
    }
  }

  bool _isValidQrKey(String key) {
    if (key.isEmpty || key.length > 512) return false;
    return key.codeUnits.every((code) => code >= 0x21 && code <= 0x7e);
  }

  @override
  Future<QrPollResult> pollQrLogin(QrLoginSession session) async {
    final jar = _loginCookieJar ?? _beginLoginAttempt();
    await _tryLoginGuestIdentity(jar);
    final response = await _withLoginGuestRetry(
      jar,
      () => _eapiSend('/login/qrcode/client/login', {
        'key': session.key,
        'type': 3,
      }, jar: jar),
    );
    final code = _responseCode(response);
    switch (code) {
      case 800:
        _clearLoginAttempt(jar);
        return const QrPollResult(
          status: QrLoginStatus.expired,
          message: '二维码已过期',
          code: 800,
        );
      case 801:
        return const QrPollResult(
          status: QrLoginStatus.waiting,
          message: '等待扫码',
          code: 801,
        );
      case 802:
        return QrPollResult(
          status: QrLoginStatus.scanned,
          scannedNickname: response['nickname']?.toString(),
          message: '已扫码，请在手机上确认登录',
          code: 802,
        );
      case 803:
        _importResponseBodyCookie(response, jar: jar);
        if (!_hasAccountCookieIn(jar)) {
          final redirect =
              (response['redirectUrl'] ?? response['redirect_url'])
                  ?.toString()
                  .trim() ??
              '';
          if (redirect.isNotEmpty) {
            try {
              await _harvestQrRedirectCookies(redirect, jar);
            } catch (_) {}
          }
        }
        try {
          await _verifyAccountStrict(jar: jar);
          _commitLoginJar(jar);
        } catch (error) {
          _clearLoginAttempt(jar);
          return QrPollResult(
            status: QrLoginStatus.failed,
            message: '扫码已确认，但账号身份校验失败：$error',
            code: code,
          );
        }
        return const QrPollResult(
          status: QrLoginStatus.confirmed,
          message: '登录成功',
          code: 803,
        );
      default:
        final verifyUrl = _extractVerifyUrl(response);
        if (verifyUrl != null) {
          return QrPollResult(
            status: QrLoginStatus.verificationRequired,
            message: _friendlyRiskMessage(response),
            verificationUrl: verifyUrl,
            code: code,
          );
        }
        _clearLoginAttempt(jar);
        return QrPollResult(
          status: QrLoginStatus.failed,
          message: _friendlyRiskMessage(response),
          code: code,
        );
    }
  }

  Future<void> _harvestQrRedirectCookies(
    String startUrl,
    NeteaseCookieJar jar,
  ) async {
    var current = Uri.tryParse(startUrl);
    for (var hop = 0; hop < 5 && current != null; hop++) {
      final host = current.host.toLowerCase();
      if ((current.scheme != 'https' && current.scheme != 'http') ||
          (host != '163.com' && !host.endsWith('.163.com'))) {
        return;
      }
      final cookie = jar.headerFor(current);
      final response = await _dio.get<dynamic>(
        current.toString(),
        options: Options(
          followRedirects: false,
          validateStatus: (_) => true,
          headers: {
            'Accept': 'application/json, text/javascript',
            'User-Agent': _weapiUserAgent,
            if (cookie != null && cookie.isNotEmpty) 'Cookie': cookie,
          },
        ),
      );
      _applyResponseCookies(response.headers, current, jar: jar);
      if (_hasAccountCookieIn(jar)) return;
      final location = response.headers.value('location')?.trim() ?? '';
      if (location.isEmpty) return;
      current = current.resolve(location);
    }
  }

  void _importResponseBodyCookie(
    Map<String, dynamic> response, {
    NeteaseCookieJar? jar,
  }) {
    final cookie = response['cookie']?.toString().trim() ?? '';
    if (cookie.isEmpty) return;
    (jar ?? _cookieJar).importCookieText(cookie, origin: _weapiOrigin);
  }

  Future<PlatformAccount> _finishDirectLogin(
    Map<String, dynamic> response, {
    required NeteaseCookieJar jar,
    required String actionLabel,
  }) async {
    try {
      _throwOnBusinessFailure(response, action: actionLabel);
      _importResponseBodyCookie(response, jar: jar);
      if (!_hasAccountCookieIn(jar)) {
        throw PlatformException(
          '$actionLabel成功，但响应没有提供 MUSIC_U，未替换当前登录身份',
          code: 'MUSIC_U_MISSING',
        );
      }
      final account = await _verifyAccountStrict(jar: jar);
      _commitLoginJar(jar);
      return account;
    } catch (_) {
      _clearLoginAttempt(jar);
      rethrow;
    }
  }

  @override
  Future<void> sendSmsCode(String phone) async {
    final mobile = phone.trim();
    if (!RegExp(r'^1\d{10}$').hasMatch(mobile)) {
      throw PlatformException('请输入正确的 11 位手机号码');
    }
    final response = await _loginWeapi('/sms/captcha/sent', {
      'ctcode': '86',
      'secrete': 'music_middleuser_pclogin',
      'cellphone': mobile,
    });
    _throwOnBusinessFailure(response, action: '发送网易云验证码');
  }

  @override
  Future<PlatformAccount> loginWithSmsCode(String phone, String code) async {
    final mobile = phone.trim();
    final captcha = code.trim();
    if (mobile.isEmpty || captcha.isEmpty) {
      throw PlatformException('手机号和验证码不能为空');
    }
    final jar = _ensureLoginAttempt();
    try {
      final response = await _loginWeapi('/w/login/cellphone', {
        'type': '1',
        'https': 'true',
        'phone': mobile,
        'countrycode': '86',
        'remember': 'true',
        'secureCaptcha': '',
        'captcha': captcha,
      });
      return await _finishDirectLogin(
        response,
        jar: jar,
        actionLabel: '网易云验证码登录',
      );
    } catch (_) {
      _clearLoginAttempt(jar);
      rethrow;
    }
  }

  @override
  Future<PlatformAccount> loginWithPassword(
    String account,
    String password,
  ) async {
    final user = account.trim();
    if (user.isEmpty || password.isEmpty) {
      throw PlatformException('账号和密码不能为空');
    }
    final pwdMd5 = NeteaseCrypto.md5Hex(password);
    final jar = _ensureLoginAttempt();
    try {
      final Map<String, dynamic> response;
      if (user.contains('@')) {
        response = await _loginEapiRaw('/w/login', {
          'type': '0',
          'https': 'true',
          'username': user,
          'password': pwdMd5,
          'rememberLogin': 'true',
        });
      } else {
        response = await _loginWeapi('/w/login/cellphone', {
          'type': '1',
          'https': 'true',
          'phone': user,
          'countrycode': '86',
          'remember': 'true',
          'secureCaptcha': '',
          'password': pwdMd5,
        });
      }
      return await _finishDirectLogin(
        response,
        jar: jar,
        actionLabel: '网易云密码登录',
      );
    } catch (_) {
      _clearLoginAttempt(jar);
      rethrow;
    }
  }

  @override
  Future<PlatformAccount> loginWithCookie(String cookieInput) async {
    final trimmed = cookieInput.trim();
    if (trimmed.isEmpty) {
      throw PlatformException('Cookie 不能为空');
    }
    final previous = exportSession();
    try {
      if (!trimmed.contains('=')) {
        _cookieJar.put(
          NeteaseCookie(
            name: 'MUSIC_U',
            value: trimmed,
            domain: '.music.163.com',
            path: '/',
            hostOnly: false,
            secure: true,
            httpOnly: true,
            expiresAt: DateTime.now().toUtc().add(const Duration(days: 365)),
          ),
        );
      } else {
        _cookieJar.importCookieText(trimmed, origin: _weapiOrigin);
      }
      _ensureIdentitySeeds();
      if (!_hasAccountCookie) {
        throw PlatformException(
          'Cookie 中没有可用的 MUSIC_U，请导出或粘贴完整会话',
          code: 'MUSIC_U_MISSING',
        );
      }
      _guestBootstrapComplete = true;
      final account = await _verifyAccountStrict();
      _clearLoginAttempt();
      return account;
    } catch (_) {
      await restoreSession(previous);
      rethrow;
    }
  }

  @override
  Future<void> logout() async {
    try {
      await _eapiRaw('/logout', {});
    } catch (_) {}
    _cookieJar.removeByName('MUSIC_U');
    _clearLoginAttempt();
    _account = null;
    _guestBootstrapComplete =
        (_cookieJar.valueFor('MUSIC_A', _weapiOrigin) ?? '').isNotEmpty;
    _guestBootstrapAttempted = _guestBootstrapComplete;
  }

  Map<String, dynamic> _decodeResponseObject(Response<dynamic> response) {
    final data = response.data;
    if (data is Map) {
      return data.map((key, value) => MapEntry(key.toString(), value));
    }
    final bytes = _toBytes(data);
    if (bytes.isEmpty) {
      throw PlatformException('网易云接口返回空响应');
    }
    final contentType = response.headers.value(Headers.contentTypeHeader) ?? '';
    Map<String, dynamic>? direct;
    try {
      direct = _tryJsonMap(bytes);
    } catch (_) {}
    if (direct != null) return direct;

    Uint8List decrypted;
    try {
      decrypted = NeteaseCrypto.aes128EcbDecrypt(Uint8List.fromList(bytes));
    } catch (_) {
      if (contentType.contains('text/html') || _looksLikeHtml(bytes)) {
        throw VerificationRequiredException(
          '网易云返回了安全验证页面，请完成验证后再试',
          code: '-460',
        );
      }
      throw PlatformException(
        '网易云接口返回内容无法识别或解密',
        code: 'RESPONSE_DECODE_FAILED',
      );
    }
    final expanded =
        decrypted.length >= 2 && decrypted[0] == 0x1f && decrypted[1] == 0x8b
        ? Uint8List.fromList(gzip.decode(decrypted))
        : decrypted;
    final decoded = _tryJsonMap(expanded);
    if (decoded == null) {
      throw PlatformException(
        '网易云接口解密后的内容不是有效 JSON',
        code: 'RESPONSE_JSON_INVALID',
      );
    }
    return decoded;
  }

  Map<String, dynamic>? _tryJsonMap(List<int> bytes) {
    try {
      final decoded = jsonDecode(utf8.decode(bytes));
      return _asStringMap(decoded);
    } catch (_) {
      return null;
    }
  }

  bool _looksLikeHtml(List<int> bytes) {
    try {
      final text = utf8.decode(bytes, allowMalformed: true).trimLeft();
      return text.startsWith('<') || text.toLowerCase().contains('<html');
    } catch (_) {
      return false;
    }
  }

  Uint8List _toBytes(Object? data) {
    if (data is Uint8List) return data;
    if (data is List<int>) return Uint8List.fromList(data);
    if (data is String) return Uint8List.fromList(utf8.encode(data));
    return Uint8List(0);
  }

  int _responseCode(Map<String, dynamic> response) {
    final raw = response['code'] ?? response['status'];
    if (raw is num) return raw.toInt();
    return int.tryParse(raw?.toString() ?? '') ?? -1;
  }

  String _responseMessage(Map<String, dynamic> response) =>
      (response['message'] ??
              response['msg'] ??
              response['errorMessage'] ??
              response['error'] ??
              '')
          .toString();

  String? _extractVerifyUrl(Map<String, dynamic> response) {
    for (final key in const ['redirectUrl', 'verifyUrl', 'url']) {
      final value = response[key]?.toString().trim() ?? '';
      final uri = Uri.tryParse(value);
      if (uri == null ||
          (uri.scheme != 'https' && uri.scheme != 'http') ||
          uri.userInfo.isNotEmpty) {
        continue;
      }
      final host = uri.host.toLowerCase();
      // Some risk responses point at qa-yyy.igame.163.com, which returns a bare
      // nginx 403 even when opened directly. Use the official web login flow for
      // those challenges instead of presenting a dead verification window.
      if (host == 'music.163.com' || host.endsWith('.music.163.com')) {
        return value;
      }
    }
    return null;
  }

  String _friendlyRiskMessage(Map<String, dynamic> response) {
    final code = _responseCode(response);
    final server = _responseMessage(response);
    final detail = server.isEmpty ? '' : '：$server';
    switch (code) {
      case -460:
      case 250:
        return '网易云要求完成安全验证$detail';
      case 8821:
        return '当前登录环境触发网易云安全风控。请等待几分钟后重新扫码，不要连续刷新二维码$detail';
      case 10004:
        return '网易云安全验证未通过。请完成验证或等待一段时间后再试$detail';
      case 50000005:
        return '网易云游客身份失效，重新建立后仍被服务器拒绝$detail';
      case -447:
      case 429:
        return '网易云请求过于频繁，请稍后再试$detail';
      default:
        return server.isEmpty ? '网易云请求失败（$code）' : '$server（$code）';
    }
  }

  void _throwOnBusinessFailure(
    Map<String, dynamic> response, {
    required String action,
  }) {
    final code = _responseCode(response);
    if (code == 200) return;
    final verifyUrl = _extractVerifyUrl(response);
    if (verifyUrl != null || const {-460, 250, 10004}.contains(code)) {
      throw VerificationRequiredException(
        '${_friendlyRiskMessage(response)}',
        verifyUrl: verifyUrl,
        code: code.toString(),
      );
    }
    throw PlatformException(
      '$action失败：${_friendlyRiskMessage(response)}',
      code: code.toString(),
    );
  }

  void _applyResponseCookies(
    Headers headers,
    Uri origin, {
    NeteaseCookieJar? jar,
    bool skipMusicA = false,
  }) {
    final target = jar ?? _cookieJar;
    for (final entry in headers.map.entries) {
      if (entry.key.toLowerCase() != 'set-cookie') continue;
      for (final raw in entry.value) {
        if (skipMusicA && _setCookieName(raw) == 'MUSIC_A') continue;
        target.applySetCookie(raw, origin);
      }
    }
  }

  String _setCookieName(String raw) {
    final first = raw.split(';').first;
    final eq = first.indexOf('=');
    return eq > 0 ? first.substring(0, eq).trim() : '';
  }

  String? _anonymousTokenFromHeaders(Headers headers, Uri origin) {
    final parsed = NeteaseCookieJar();
    for (final entry in headers.map.entries) {
      if (entry.key.toLowerCase() != 'set-cookie') continue;
      for (final raw in entry.value) {
        parsed.applySetCookie(raw, origin);
      }
    }
    final values = parsed.all
        .where((cookie) => cookie.name == 'MUSIC_A')
        .map((cookie) => cookie.value)
        .toSet();
    if (values.length != 1) return null;
    final token = values.single;
    if (token.isEmpty ||
        token.codeUnits.any(
          (code) => code < 0x21 || code > 0x7e || code == 0x3b || code == 0x2c,
        )) {
      return null;
    }
    return token;
  }

  Map<String, dynamic>? _asStringMap(Object? raw) {
    if (raw is! Map) return null;
    return raw.map((key, value) => MapEntry(key.toString(), value));
  }

  Track _parseTrack(
    Map<String, dynamic> song, {
    Map<String, dynamic>? privilege,
  }) {
    final ar =
        (song['ar'] as List<dynamic>? ??
                song['artists'] as List<dynamic>? ??
                const [])
            .whereType<Map<String, dynamic>>()
            .map((a) => a['name']?.toString() ?? '')
            .where((s) => s.isNotEmpty)
            .toList();
    final al = (song['al'] ?? song['album']) as Map<String, dynamic>?;
    final pl = privilege ?? song['privilege'] as Map<String, dynamic>?;
    final maxBr = (pl?['maxBrLevel']?.toString() ?? '').toLowerCase();
    String? hint;
    if (maxBr == 'jymaster') {
      hint = '母带';
    } else if (maxBr == 'sky') {
      hint = '环绕声';
    } else if (maxBr == 'hires') {
      hint = 'Hi-Res';
    } else if (maxBr == 'lossless' || song['sq'] != null) {
      hint = 'FLAC';
    } else if (song['h'] != null) {
      hint = '320k';
    }

    final fee =
        (pl?['fee'] as num?)?.toInt() ?? (song['fee'] as num?)?.toInt() ?? 0;

    return Track(
      platformId: id,
      songId: song['id'].toString(),
      title: song['name']?.toString() ?? '未知歌曲',
      artists: ar,
      album: al?['name']?.toString() ?? '',
      coverUrl: al?['picUrl']?.toString(),
      durationMs:
          (song['dt'] as num?)?.toInt() ??
          (song['duration'] as num?)?.toInt() ??
          0,
      maxQualityHint: hint,
      extra: {
        if (song['no'] case final int number when number > 0 && number <= 65535)
          'trackNumber': number,
        if (song['publishTime'] case final int time
            when time > 0 && time < 253402300800000)
          'year': DateTime.fromMillisecondsSinceEpoch(time, isUtc: true).year,
      },
      isVip: fee == 1,
    );
  }

  @override
  Future<List<Track>> searchTracks(
    String keyword, {
    int page = 1,
    int pageSize = 30,
  }) async {
    final offset = (page - 1) * pageSize;
    final res = await _eapi('/cloudsearch/pc', {
      's': keyword.trim(),
      'type': 1,
      'limit': pageSize,
      'offset': offset,
      'total': true,
    });
    final result = res['result'] as Map<String, dynamic>?;
    final songs = result?['songs'] as List<dynamic>? ?? const [];
    return songs
        .whereType<Map<String, dynamic>>()
        .map((s) => _parseTrack(s))
        .toList();
  }

  @override
  Future<List<PlaylistSummary>> getUserPlaylists() async {
    final acc = _account ?? await refreshAccount();
    if (acc == null) {
      throw PlatformException('请先登录网易云音乐账号');
    }
    final all = <PlaylistSummary>[];
    var offset = 0;
    while (true) {
      final res = await _eapi('/user/playlist', {
        'uid': int.tryParse(acc.userId) ?? acc.userId,
        'limit': 100,
        'offset': offset,
        'includeVideo': true,
      });
      final list = res['playlist'] as List<dynamic>? ?? const [];
      for (final item in list.whereType<Map<String, dynamic>>()) {
        final creator = item['creator'] as Map<String, dynamic>?;
        all.add(
          PlaylistSummary(
            platformId: id,
            playlistId: item['id'].toString(),
            title: item['name']?.toString() ?? '未命名歌单',
            coverUrl: item['coverImgUrl']?.toString(),
            trackCount: (item['trackCount'] as num?)?.toInt() ?? 0,
            creatorName: creator?['nickname']?.toString() ?? '',
            description: item['description']?.toString() ?? '',
          ),
        );
      }
      final more = res['more'] as bool? ?? false;
      if (!more || list.isEmpty) break;
      offset += list.length;
    }
    return all;
  }

  Future<List<Track>> _fetchTracksByIds(List<int> ids) async {
    if (ids.isEmpty) return [];
    final byId = <int, Track>{};
    const batchSize = 300;
    for (var i = 0; i < ids.length; i += batchSize) {
      final batch = ids.sublist(i, min(i + batchSize, ids.length));
      final c = jsonEncode(batch.map((id) => {'id': id}).toList());
      final res = await _eapi('/v3/song/detail', {'c': c});
      final privMap = <int, Map<String, dynamic>>{};
      for (final p
          in (res['privileges'] as List<dynamic>? ?? const [])
              .whereType<Map<String, dynamic>>()) {
        final pid = (p['id'] as num?)?.toInt();
        if (pid != null) privMap[pid] = p;
      }
      for (final s
          in (res['songs'] as List<dynamic>? ?? const [])
              .whereType<Map<String, dynamic>>()) {
        final sid = (s['id'] as num?)?.toInt();
        if (sid != null) {
          byId[sid] = _parseTrack(s, privilege: privMap[sid]);
        }
      }
    }
    return ids.map((id) => byId[id]).whereType<Track>().toList();
  }

  @override
  Future<PlaylistPage> getPlaylistPage(
    String playlistId, {
    int page = 1,
    int pageSize = 50,
    String? cursor,
  }) async {
    final pid = int.tryParse(playlistId.trim());
    if (pid == null) {
      throw PlatformException('无效的网易云歌单 ID: $playlistId');
    }

    var cached = _playlistCache[playlistId];
    if (cached == null || page == 1) {
      final res = await _eapi('/v6/playlist/detail', {
        'id': pid,
        'n': 100000,
        's': 8,
      });
      final pl = res['playlist'] as Map<String, dynamic>?;
      if (pl == null) {
        throw PlatformException('歌单不存在或无权访问');
      }
      final creator = pl['creator'] as Map<String, dynamic>?;
      final summary = PlaylistSummary(
        platformId: id,
        playlistId: pl['id'].toString(),
        title: pl['name']?.toString() ?? '未命名歌单',
        coverUrl: pl['coverImgUrl']?.toString(),
        trackCount: (pl['trackCount'] as num?)?.toInt() ?? 0,
        creatorName: creator?['nickname']?.toString() ?? '',
        description: pl['description']?.toString() ?? '',
      );
      final trackIds = (pl['trackIds'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map((t) => (t['id'] as num?)?.toInt())
          .whereType<int>()
          .toList();
      cached = (summary: summary, trackIds: trackIds);
      _playlistCache[playlistId] = cached;
    }

    final start = (page - 1) * pageSize;
    if (start >= cached.trackIds.length) {
      return PlaylistPage(
        summary: cached.summary,
        tracks: const [],
        hasMore: false,
      );
    }
    final end = min(start + pageSize, cached.trackIds.length);
    final slice = cached.trackIds.sublist(start, end);
    final tracks = await _fetchTracksByIds(slice);
    return PlaylistPage(
      summary: cached.summary,
      tracks: tracks,
      hasMore: end < cached.trackIds.length,
    );
  }

  @override
  Future<String?> fetchLyrics(Track track) async {
    final songId = int.tryParse(track.songId);
    if (songId == null) return null;
    try {
      final res = await _eapi('/song/lyric/v1', {
        'id': songId,
        'cp': false,
        'tv': -1,
        'lv': -1,
        'rv': -1,
        'kv': -1,
        'yv': -1,
        'ytv': -1,
        'yrv': -1,
      });
      final lrc =
          ((res['lrc'] as Map<String, dynamic>?)?['lyric']?.toString() ?? '')
              .trim();
      if (lrc.isEmpty) return null;
      final tlyric =
          ((res['tlyric'] as Map<String, dynamic>?)?['lyric']?.toString() ?? '')
              .trim();
      return tlyric.isNotEmpty ? '$lrc\n$tlyric' : lrc;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<PlaylistDetail> getPlaylistDetail(String playlistId) async {
    final pid = int.tryParse(playlistId.trim());
    if (pid == null) {
      throw PlatformException('无效的网易云歌单 ID: $playlistId');
    }
    final res = await _eapi('/v6/playlist/detail', {
      'id': pid,
      'n': 100000,
      's': 8,
    });
    final pl = res['playlist'] as Map<String, dynamic>?;
    if (pl == null) {
      throw PlatformException('歌单不存在或无权访问');
    }
    final creator = pl['creator'] as Map<String, dynamic>?;
    final summary = PlaylistSummary(
      platformId: id,
      playlistId: pl['id'].toString(),
      title: pl['name']?.toString() ?? '未命名歌单',
      coverUrl: pl['coverImgUrl']?.toString(),
      trackCount: (pl['trackCount'] as num?)?.toInt() ?? 0,
      creatorName: creator?['nickname']?.toString() ?? '',
      description: pl['description']?.toString() ?? '',
    );
    final trackIds = (pl['trackIds'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map((t) => (t['id'] as num?)?.toInt())
        .whereType<int>()
        .toList();
    final tracks = await _fetchTracksByIds(trackIds);
    return PlaylistDetail(
      summary: summary,
      tracks: tracks,
      isComplete:
          pl['trackCount'] is num && tracks.length == summary.trackCount,
    );
  }

  Future<PlaylistDetail> _getAlbumDetail(int albumId) async {
    final res = await _eapi('/v1/album/$albumId', {});
    final album = res['album'] as Map<String, dynamic>?;
    if (album == null) {
      throw PlatformException('专辑不存在');
    }
    final songs = (res['songs'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map((s) => _parseTrack(s))
        .toList();
    final artist = album['artist'] as Map<String, dynamic>?;
    return PlaylistDetail(
      summary: PlaylistSummary(
        platformId: id,
        playlistId: 'album_$albumId',
        title: album['name']?.toString() ?? '未知专辑',
        coverUrl: album['picUrl']?.toString(),
        trackCount: songs.length,
        creatorName: artist?['name']?.toString() ?? '',
      ),
      tracks: songs,
    );
  }

  @override
  Future<PlaylistDetail> resolveInput(String input) async {
    var text = input.trim();
    if (text.isEmpty) {
      throw PlatformException('请输入网易云歌单链接或 ID');
    }

    // Resolve short URLs like 163cn.tv
    final shortMatch = RegExp(r'https?://163cn\.tv/\S+').firstMatch(text);
    if (shortMatch != null) {
      final resp = await _dio.get<dynamic>(
        shortMatch.group(0)!,
        options: Options(followRedirects: true, validateStatus: (_) => true),
      );
      text = resp.realUri.toString();
    }

    final playlistMatch = RegExp(r'(?:playlist\?id=|playlist/)(\d+)')
        .firstMatch(text);
    if (playlistMatch != null) {
      return getPlaylistDetail(playlistMatch.group(1)!);
    }
    final albumMatch = RegExp(r'(?:album\?id=|album/)(\d+)').firstMatch(text);
    if (albumMatch != null) {
      return _getAlbumDetail(int.parse(albumMatch.group(1)!));
    }
    final songMatch = RegExp(r'(?:song\?id=|song/)(\d+)').firstMatch(text);
    if (songMatch != null) {
      final tracks = await _fetchTracksByIds([int.parse(songMatch.group(1)!)]);
      if (tracks.isEmpty) throw PlatformException('歌曲不存在');
      final t = tracks.first;
      return PlaylistDetail(
        summary: PlaylistSummary(
          platformId: id,
          playlistId: 'song_${t.songId}',
          title: t.title,
          coverUrl: t.coverUrl,
          trackCount: 1,
          creatorName: t.artistDisplay,
        ),
        tracks: tracks,
      );
    }

    final bareId = RegExp(r'^\d+$').firstMatch(text);
    if (bareId != null) {
      return getPlaylistDetail(text);
    }

    throw PlatformException('无法识别的网易云链接或 ID');
  }

  String _mapLevel(AudioQuality q) {
    switch (q) {
      case AudioQuality.master:
        return 'jymaster';
      case AudioQuality.surround:
        return 'sky';
      case AudioQuality.hires:
        return 'hires';
      case AudioQuality.lossless:
        return 'lossless';
      case AudioQuality.high:
        return 'exhigh';
      case AudioQuality.standard:
        return 'standard';
    }
  }

  AudioQuality _parseLevel(String level, AudioQuality fallback) {
    switch (level.toLowerCase()) {
      case 'jymaster':
        return AudioQuality.master;
      case 'sky':
        return AudioQuality.surround;
      case 'hires':
        return AudioQuality.hires;
      case 'lossless':
        return AudioQuality.lossless;
      case 'exhigh':
        return AudioQuality.high;
      case 'standard':
        return AudioQuality.standard;
      default:
        return fallback;
    }
  }

  @override
  bool get canResolveDownloads => true;

  Future<Map<String, dynamic>?> _downloadMediaItem(
    int songId,
    AudioQuality quality,
  ) async {
    final result = await _eapi('/song/enhance/download/url/v1', {
      'id': songId,
      'level': _mapLevel(quality),
      'encodeType': 'flac',
      if (quality == AudioQuality.surround) 'immerseType': 'c51',
    });
    final data = result['data'];
    return data is Map<String, dynamic> ? data : null;
  }

  @override
  Future<ResolvedMediaStream> resolveDownloadStream(
    Track track,
    AudioQuality requested,
  ) async {
    final songId = int.tryParse(track.songId);
    if (songId == null) throw PlatformException('无效网易云歌曲 ID');
    for (final quality in requested.fallbackChain()) {
      final item = await _downloadMediaItem(songId, quality);
      final url = item?['url']?.toString().trim();
      if (url == null || url.isEmpty || item?['freeTrialInfo'] != null)
        continue;
      if (item?['code'] case final int code when code != 200) continue;
      final type = (item?['type']?.toString() ?? 'mp3').toLowerCase();
      return ResolvedMediaStream(
        url: url,
        extension: type.startsWith('.') ? type : '.$type',
        actualQuality: _parseLevel(
          item?['level']?.toString() ?? _mapLevel(quality),
          quality,
        ),
        expectedSize: (item?['size'] as num?)?.toInt(),
        headers: const {'User-Agent': _eapiUserAgent},
      );
    }
    throw DownloadSourceUnavailable('网易云当前账号未获得该歌曲的完整下载地址');
  }

  @override
  Future<ResolvedMediaStream> refreshPlaybackSource(Track track) =>
      _resolvePlayback(track, AudioQuality.standard, playbackOnly: true);

  @override
  Future<ResolvedMediaStream> resolveTrackStream(
    Track track,
    AudioQuality requestedQuality,
  ) => _resolvePlayback(track, requestedQuality);

  Future<ResolvedMediaStream> _resolvePlayback(
    Track track,
    AudioQuality requestedQuality, {
    bool playbackOnly = false,
  }) async {
    final songId = int.tryParse(track.songId);
    if (songId == null) {
      throw PlatformException('无效歌曲 ID: ${track.songId}');
    }

    var sawTrial = false;
    ResolvedMediaStream? excerpt;
    for (final q in requestedQuality.fallbackChain()) {
      final level = _mapLevel(q);
      final params = <String, dynamic>{
        'ids': '[$songId]',
        'level': level,
        'encodeType': 'flac',
        if (q == AudioQuality.surround) 'immerseType': 'c51',
      };
      final playerRes = await _eapi('/song/enhance/player/url/v1', params);
      final dataList = playerRes['data'] as List<dynamic>? ?? const [];
      Map<String, dynamic>? item = dataList.isNotEmpty
          ? dataList.first as Map<String, dynamic>?
          : null;

      var url = item?['url']?.toString() ?? '';
      var isTrial = item?['freeTrialInfo'] != null;

      // Official desktop client fallback to download/url/v1 when player returns empty or trial
      if (!playbackOnly && (url.isEmpty || isTrial)) {
        try {
          final dlData = await _downloadMediaItem(songId, q);
          final dlUrl = dlData?['url']?.toString() ?? '';
          if (dlUrl.isNotEmpty && dlData?['freeTrialInfo'] == null) {
            item = dlData;
            url = dlUrl;
            isTrial = false;
          }
        } catch (_) {}
      }

      if (isTrial) sawTrial = true;
      if (url.isNotEmpty) {
        final rawType = (item?['type']?.toString() ?? 'mp3').toLowerCase();
        final ext = rawType.startsWith('.') ? rawType : '.$rawType';
        final actualLevel = item?['level']?.toString() ?? level;
        final trial = item?['freeTrialInfo'];
        final start = trial is Map ? trial['start'] : null;
        final end = trial is Map ? trial['end'] : null;
        final limit =
            start is num &&
                end is num &&
                start >= 0 &&
                end > start &&
                start.isFinite &&
                end.isFinite &&
                end - start <= 600
            ? Duration(milliseconds: ((end - start) * 1000).round())
            : null;
        final stream = ResolvedMediaStream(
          url: url,
          extension: ext,
          actualQuality: _parseLevel(actualLevel, q),
          headers: const {'User-Agent': _eapiUserAgent},
          expectedSize: (item?['size'] as num?)?.toInt(),
          isTrial: isTrial,
          previewDurationLimit: limit,
        );
        if (!isTrial) return stream;
        if (limit != null) excerpt ??= stream;
      }
    }
    if (excerpt != null) return excerpt;

    if (sawTrial || track.isVip) {
      throw PlatformException(
        isLoggedIn
            ? '没有 VIP 权限：该歌曲为网易云 VIP 专享，无法获取完整音频'
            : '需要 VIP 登录：该歌曲为网易云 VIP 专享，请先在平台账号中登录 VIP 账号',
      );
    }
    throw PlatformException('该歌曲暂无可用音源（可能暂无版权或已下架）');
  }
}
