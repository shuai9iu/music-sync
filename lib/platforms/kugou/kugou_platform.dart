import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:pointycastle/export.dart' as pc;

import '../../core/models/audio_quality.dart';
import '../../core/models/platform_account.dart';
import '../../core/models/playlist.dart';
import '../../core/models/track.dart';
import '../../core/platform/music_platform.dart';

class KugouPlatform extends MusicPlatformAdapter {
  KugouPlatform({Dio? dio})
      : _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 12),
              receiveTimeout: const Duration(seconds: 25),
              validateStatus: (s) => s != null && s < 500,
            )) {
    if (!kIsWeb && _dio.httpClientAdapter is IOHttpClientAdapter) {
      (_dio.httpClientAdapter as IOHttpClientAdapter).createHttpClient = () {
        final client = HttpClient();
        // Domestic music endpoints fail TLS tunneling through local HTTP proxies.
        client.findProxy = (_) => 'DIRECT';
        return client;
      };
    }
  }

  static const int _appid = 3116;
  static const int _clientver = 11440;
  static const int _srcappid = 2919;
  static const String _androidSalt = 'LnT6xpN3khm36zse0QzvmgTZ3waWdRSA';
  static const String _webSalt = 'NVPh5oo715z5DIWAeQlhMDsWXXQV4hwt';
  static const String _keySalt = '185672dd44712f60bb1736df5a377e82';
  static const String _liteT2Key = 'fd14b35e3f81af3817a20ae7adae7020';
  static const String _liteT2Iv = '17a20ae7adae7020';
  static const String _liteT1Key = '5e4ef500e9597fe004bd09a46d8add98';
  static const String _liteT1Iv = '04bd09a46d8add98';
  static const String _liteRsaModHex =
      'c40a2d0da76511f3bb1cc2bbd3afbd8bea83b4d6b05b6c13eb8920c53f1af767'
      '9b32ba0d0edb843240ef1b836efed3ee240734c14c1399fd6594d16af22f5252'
      '5d14d72e0155c6dcc8638d4f7bb94f3a0b1f4c29f991972f2a160a25eb0a9e72'
      '4336be7f69bbd319ffab1c6dd8470b021dc434f3faba89f4a2a01b33bdbdd08b';

  final Dio _dio;
  final Random _random = Random();
  final Map<String, String> _cookies = {};

  String _guid = '';
  String _mid = '';
  String _dfid = '';
  PlatformAccount? _account;

  @override
  String get id => 'kugou';

  @override
  String get displayName => '酷狗音乐';

  @override
  String get shortName => '酷狗';

  @override
  IconData get icon => Icons.graphic_eq_rounded;

  @override
  Color get accentColor => const Color(0xFF1976D2);

  @override
  String get loginHint => '支持酷狗音乐 App 扫码登录，或粘贴账号 Cookie / Token。';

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
          AudioQuality.lossless,
          AudioQuality.high,
          AudioQuality.standard,
        ],
      );

  @override
  PlatformAccount? get currentAccount => _account;

  void _ensureDeviceIds() {
    if (_guid.isEmpty) {
      String seg(int len) => List.generate(
            len,
            (_) => _random.nextInt(16).toRadixString(16),
          ).join();
      _guid = '${seg(8)}-${seg(4)}-4${seg(3)}-8${seg(3)}-${seg(12)}';
    }
    if (_mid.isEmpty) {
      final digest = md5.convert(utf8.encode(_guid)).toString();
      _mid = BigInt.parse(digest, radix: 16).toString();
    }
    if (_dfid.isEmpty) {
      const chars = '1234567890ABCDEFGHIJKLMNOPQRSTUVWXYZ';
      _dfid = List.generate(24, (_) => chars[_random.nextInt(chars.length)]).join();
    }
  }

  String _md5Hex(String input) => md5.convert(utf8.encode(input)).toString();

  String _signWeb(Map<String, dynamic> params, [String data = '']) {
    final keys = params.keys.toList()..sort();
    final joined = keys.map((k) => '$k=${params[k]}').join();
    return _md5Hex('$_webSalt$joined$data$_webSalt');
  }

  String _signAndroid(Map<String, dynamic> params, [String data = '']) {
    final keys = params.keys.toList()..sort();
    final joined = keys.map((k) {
      final v = params[k];
      final str = v is Map || v is List ? jsonEncode(v) : '$v';
      return '$k=$str';
    }).join();
    return _md5Hex('$_androidSalt$joined$data$_androidSalt');
  }

  String _signKey(String hash) {
    final uid = _cookies['userid'] ?? '0';
    return _md5Hex('$hash$_keySalt$_appid$_mid$uid');
  }

  @override
  Future<void> restoreSession(Map<String, dynamic>? saved) async {
    _cookies.clear();
    _account = null;
    if (saved != null) {
      _guid = (saved['guid'] as String?) ?? '';
      _mid = (saved['mid'] as String?) ?? '';
      _dfid = (saved['dfid'] as String?) ?? '';
      final rawCookies = saved['cookies'] as Map<String, dynamic>?;
      if (rawCookies != null) {
        for (final e in rawCookies.entries) {
          if (e.value != null && e.value.toString().isNotEmpty) {
            _cookies[e.key] = e.value.toString();
          }
        }
      }
      if (saved['account'] is Map<String, dynamic>) {
        _account = PlatformAccount.fromJson(saved['account'] as Map<String, dynamic>);
      }
    }
    _ensureDeviceIds();
  }

  @override
  Map<String, dynamic>? exportSession() {
    _ensureDeviceIds();
    return {
      'guid': _guid,
      'mid': _mid,
      'dfid': _dfid,
      'cookies': _cookies,
      'account': _account?.toJson(),
    };
  }

  Future<Map<String, dynamic>> _request({
    String baseUrl = 'https://gateway.kugou.com',
    required String path,
    String method = 'GET',
    Map<String, dynamic>? params,
    Map<String, dynamic>? data,
    Map<String, String>? extraHeaders,
    bool useWebSign = false,
    bool encryptKey = false,
    bool includeDefaults = true,
  }) async {
    _ensureDeviceIds();
    final clienttime = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final token = _cookies['token'] ?? '';
    final userid = _cookies['userid'] ?? '';

    final mergedParams = <String, dynamic>{
      if (includeDefaults) ...{
        'dfid': _dfid,
        'mid': _mid,
        'uuid': '-',
        'appid': _appid,
        'clientver': _clientver,
        'clienttime': clienttime,
        if (token.isNotEmpty) 'token': token,
        if (userid.isNotEmpty && userid != '0') 'userid': userid,
      },
      ...?params,
    };

    if (encryptKey && mergedParams['hash'] != null) {
      mergedParams['key'] = _signKey(mergedParams['hash'].toString());
    }

    final bodyStr = data != null ? jsonEncode(data) : '';
    mergedParams['signature'] = useWebSign
        ? _signWeb(mergedParams, bodyStr)
        : _signAndroid(mergedParams, bodyStr);

    final headers = <String, dynamic>{
      'dfid': _dfid,
      'clienttime': clienttime.toString(),
      'mid': _mid,
      'kg-rc': '1',
      'kg-thash': '5d816a0',
      'kg-rec': '1',
      'kg-rf': 'B9EDA08A64250DEFFBCADDEE00F8F25F',
      'User-Agent': 'Android15-1070-11083-46-0-DiscoveryDRMV2-wifi',
      ...?extraHeaders,
    };

    final resp = await _dio.request<dynamic>(
      '$baseUrl$path',
      queryParameters: mergedParams,
      data: data != null ? bodyStr : null,
      options: Options(
        method: method,
        headers: headers,
        contentType: data != null ? 'application/json' : null,
        responseType: ResponseType.plain,
      ),
    );
    final raw = resp.data?.toString() ?? '';
    if (raw.isEmpty) {
      throw PlatformException('酷狗服务返回空响应');
    }
    final decoded = jsonDecode(raw);
    if (decoded is Map<String, dynamic>) return decoded;
    return {'status': 0, 'data': decoded};
  }

  String _safeDecodeUri(String raw) {
    var s = raw.replaceAllMapped(
      RegExp(r'%u([0-9a-fA-F]{4})'),
      (m) => String.fromCharCode(int.parse(m.group(1)!, radix: 16)),
    );
    try {
      s = Uri.decodeFull(s);
    } catch (_) {}
    return s;
  }

  @override
  Future<PlatformAccount?> refreshAccount() async {
    if ((_cookies['token'] ?? '').isEmpty && (_cookies['t'] ?? '').isNotEmpty) {
      _cookies['token'] = _cookies['t']!;
    }
    if ((_cookies['userid'] ?? '').isEmpty) {
      final kid = _cookies['KugooID'] ?? _cookies['KugouID'] ?? '';
      if (kid.isNotEmpty) _cookies['userid'] = kid;
    }
    if ((_cookies['nickname'] ?? '').isEmpty &&
        (_cookies['NickName'] ?? '').isNotEmpty) {
      _cookies['nickname'] = _cookies['NickName']!;
    }
    if ((_cookies['token'] ?? '').isEmpty) {
      _account = null;
      return null;
    }
    try {
      final res = await _request(
        baseUrl: 'https://kugouvip.kugou.com',
        path: '/v1/get_union_vip',
        params: {'busi_type': 'concept'},
      ).timeout(const Duration(seconds: 4));
      final data = res['data'] as Map<String, dynamic>? ?? const {};
      final isVip = (data['is_vip'] as num?)?.toInt() == 1 ||
          (_cookies['vip_type'] ?? '0') != '0';
      _account = PlatformAccount(
        platformId: id,
        userId: _cookies['userid'] ?? 'kugou',
        nickname: _cookies['nickname']?.isNotEmpty == true
            ? _safeDecodeUri(_cookies['nickname']!)
            : '酷狗用户 ${_cookies['userid'] ?? ''}',
        isVip: isVip,
        vipLabel: isVip ? '酷狗 VIP' : '普通账号',
        loggedInAt: DateTime.now(),
      );
      return _account;
    } catch (_) {
      final uid = _cookies['userid'] ?? '';
      if (uid.isNotEmpty) {
        final isVip = (_cookies['vip_type'] ?? '0') != '0';
        _account = PlatformAccount(
          platformId: id,
          userId: uid,
          nickname: _cookies['nickname']?.isNotEmpty == true
              ? _safeDecodeUri(_cookies['nickname']!)
              : '酷狗用户 $uid',
          isVip: isVip,
          vipLabel: isVip ? '酷狗 VIP' : '网页登录',
          loggedInAt: DateTime.now(),
        );
      }
      return _account;
    }
  }

  @override
  Future<QrLoginSession> startQrLogin() async {
    final res = await _request(
      baseUrl: 'https://login-user.kugou.com',
      path: '/v2/qrcode',
      useWebSign: true,
      params: {
        'appid': 1001,
        'type': 1,
        'plat': 4,
        'qrcode_txt': 'https://h5.kugou.com/apps/loginQRCode/html/index.html?appid=$_appid&',
        'srcappid': _srcappid,
      },
    );
    final data = res['data'] as Map<String, dynamic>? ?? const {};
    final qrcode = data['qrcode']?.toString() ?? '';
    final imgUrl = data['qrcode_img']?.toString() ?? '';
    if (qrcode.isEmpty) {
      throw PlatformException('获取酷狗登录二维码失败');
    }
    final qrContent =
        'https://h5.kugou.com/apps/loginQRCode/html/index.html?appid=$_appid&qrcode=$qrcode';
    return QrLoginSession(
      key: qrcode,
      qrContent: imgUrl.startsWith('http') ? qrContent : qrContent,
    );
  }

  @override
  Future<QrPollResult> pollQrLogin(QrLoginSession session) async {
    final res = await _request(
      baseUrl: 'https://login-user.kugou.com',
      path: '/v2/get_userinfo_qrcode',
      useWebSign: true,
      params: {
        'plat': 4,
        'appid': _appid,
        'srcappid': _srcappid,
        'qrcode': session.key,
      },
    );
    final data = res['data'] as Map<String, dynamic>? ?? const {};
    final status = (data['status'] as num?)?.toInt() ?? 0;
    if (status == 4) {
      if (data['token'] != null) _cookies['token'] = data['token'].toString();
      if (data['userid'] != null) _cookies['userid'] = data['userid'].toString();
      if (data['nickname'] != null) _cookies['nickname'] = data['nickname'].toString();
      await refreshAccount();
      return const QrPollResult(status: QrLoginStatus.confirmed, message: '登录成功');
    } else if (status == 2) {
      return const QrPollResult(status: QrLoginStatus.scanned, message: '已扫码，请在手机上确认');
    } else if (status == 0) {
      return const QrPollResult(status: QrLoginStatus.expired, message: '二维码已过期');
    }
    return const QrPollResult(status: QrLoginStatus.waiting, message: '等待扫码');
  }

  String _bytesToHex(List<int> bytes, {bool upper = false}) {
    final sb = StringBuffer();
    for (final b in bytes) {
      final h = b.toRadixString(16).padLeft(2, '0');
      sb.write(upper ? h.toUpperCase() : h);
    }
    return sb.toString();
  }

  Uint8List _hexToBytes(String hex) {
    final clean = hex.trim();
    final out = Uint8List(clean.length ~/ 2);
    for (var i = 0; i < out.length; i++) {
      out[i] = int.parse(clean.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return out;
  }

  String _randomLower(int len) {
    const chars = 'abcdefghijklmnopqrstuvwxyz0123456789';
    return List.generate(len, (_) => chars[_random.nextInt(chars.length)]).join();
  }

  ({String cipherHex, String? tempKey}) _aesEncryptHex(
    String plain, {
    String? key,
    String? iv,
  }) {
    String? tempKey;
    String realKey;
    String realIv;
    if (key != null && iv != null) {
      realKey = key;
      realIv = iv;
    } else {
      tempKey = _randomLower(16);
      final md = _md5Hex(tempKey);
      realKey = md.substring(0, 32);
      realIv = realKey.substring(realKey.length - 16);
    }
    final cipher = pc.PaddedBlockCipherImpl(
      pc.PKCS7Padding(),
      pc.CBCBlockCipher(pc.AESEngine()),
    )..init(
        true,
        pc.PaddedBlockCipherParameters<
            pc.ParametersWithIV<pc.KeyParameter>, Null>(
          pc.ParametersWithIV<pc.KeyParameter>(
            pc.KeyParameter(Uint8List.fromList(utf8.encode(realKey))),
            Uint8List.fromList(utf8.encode(realIv)),
          ),
          null,
        ),
      );
    final ct = cipher.process(Uint8List.fromList(utf8.encode(plain)));
    return (cipherHex: _bytesToHex(ct), tempKey: tempKey);
  }

  dynamic _aesDecryptJson(String hexCipher, String tempKey) {
    final md = _md5Hex(tempKey);
    final realKey = md.substring(0, 32);
    final realIv = realKey.substring(realKey.length - 16);
    final cipher = pc.PaddedBlockCipherImpl(
      pc.PKCS7Padding(),
      pc.CBCBlockCipher(pc.AESEngine()),
    )..init(
        false,
        pc.PaddedBlockCipherParameters<
            pc.ParametersWithIV<pc.KeyParameter>, Null>(
          pc.ParametersWithIV<pc.KeyParameter>(
            pc.KeyParameter(Uint8List.fromList(utf8.encode(realKey))),
            Uint8List.fromList(utf8.encode(realIv)),
          ),
          null,
        ),
      );
    final pt = cipher.process(_hexToBytes(hexCipher));
    final text = utf8.decode(pt, allowMalformed: true);
    try {
      return jsonDecode(text);
    } catch (_) {
      return text;
    }
  }

  String _rsaPkcs1v15EncryptUpperHex(String plain) {
    final pubKey = pc.RSAPublicKey(
      BigInt.parse(_liteRsaModHex, radix: 16),
      BigInt.from(65537),
    );
    final engine = pc.PKCS1Encoding(pc.RSAEngine())
      ..init(true, pc.PublicKeyParameter<pc.RSAPublicKey>(pubKey));
    final out = engine.process(Uint8List.fromList(utf8.encode(plain)));
    return _bytesToHex(out, upper: true);
  }

  String? _extractVerifyUrl(Map<String, dynamic> res) {
    final data = res['data'];
    final candidates = <dynamic>[
      res['verify_url'],
      res['secu_url'],
      res['url'],
      res['redirectUrl'],
      if (data is Map) ...[
        data['verify_url'],
        data['secu_url'],
        data['url'],
        data['redirectUrl'],
      ],
    ];
    for (final c in candidates) {
      final s = c?.toString().trim() ?? '';
      if (s.startsWith('http://') || s.startsWith('https://')) {
        return s;
      }
    }
    return null;
  }

  @override
  Future<void> sendSmsCode(String phone) async {
    final mobile = phone.trim();
    if (!RegExp(r'^1\d{10}$').hasMatch(mobile)) {
      throw PlatformException('请输入正确的 11 位手机号码');
    }
    _ensureDeviceIds();
    final res = await _request(
      baseUrl: 'http://login.user.kugou.com',
      path: '/v7/send_mobile_code',
      method: 'POST',
      extraHeaders: {'Cookie': 'mid=$_mid'},
      data: {
        'businessid': 5,
        'mobile': mobile,
        'plat': 3,
      },
    );
    final status = (res['status'] as num?)?.toInt() ?? 0;
    if (status != 1) {
      final msg = (res['error_msg'] ?? res['data'] ?? '发送验证码失败').toString();
      final verifyUrl = _extractVerifyUrl(res);
      if (verifyUrl != null || msg.contains('验证')) {
        throw VerificationRequiredException(
          '发送验证码需要人机验证：$msg',
          verifyUrl: verifyUrl,
        );
      }
      throw PlatformException('发送验证码失败：$msg');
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
    _ensureDeviceIds();
    final dateNow = DateTime.now().millisecondsSinceEpoch;
    final enc = _aesEncryptHex(
      jsonEncode({'pwd': password, 'code': '', 'clienttime_ms': dateNow}),
    );
    final tempKey = enc.tempKey ?? '';
    final pk = _rsaPkcs1v15EncryptUpperHex(
      jsonEncode({'clienttime_ms': dateNow, 'key': tempKey}),
    );
    final res = await _request(
      baseUrl: 'https://gateway.kugou.com',
      path: '/v9/login_by_pwd',
      method: 'POST',
      extraHeaders: const {'x-router': 'login.user.kugou.com'},
      data: {
        'plat': 1,
        'support_multi': 1,
        'clienttime_ms': dateNow,
        't1':
            '562a6f12a6e803453647d16a08f5f0c2ff7eee692cba2ab74cc4c8ab47fc467561a7c6b586ce7dc46a63613b246737c03a1dc8f8d162d8ce1d2c71893d19f1d4b797685a4c6d3d81341cbde65e488c4829a9b4d42ef2df470eb102979fa5adcdd9b4eecfea8b909ff7599abeb49867640f10c3c70fc444effca9d15db44a9a6c907731e2bb0f22cd9b3536380169995693e5f0e2424e3378097d3813186e3fe96bbe7023808a0981b4e2b6135a76faac',
        't2':
            '31c4daf4cf480169ccea1cb7d4a209295865a9d2b788510301694db229b87807469ea0d41b4d4b9173c2151da7294aeebfc9738df154bbdf11a4e117bb5dff6a3af8ce5ce333e681c1f29a44038f27567d58992eb81283e080778ac77db1400fdf49b7cf7e26be2e5af4da7830cc3be4',
        't3': 'MCwwLDAsMCwwLDAsMCwwLDA=',
        'username': user,
        'params': enc.cipherHex,
        'pk': pk,
      },
    );
    final status = (res['status'] as num?)?.toInt() ?? 0;
    if (status != 1) {
      final msg =
          (res['error_msg'] ?? res['data'] ?? '账号密码登录失败').toString();
      final verifyUrl = _extractVerifyUrl(res);
      if (verifyUrl != null || msg.contains('验证')) {
        throw VerificationRequiredException(
          '酷狗登录需要人机验证：$msg',
          verifyUrl: verifyUrl,
        );
      }
      throw PlatformException('酷狗密码登录失败：$msg');
    }
    final data = res['data'] as Map<String, dynamic>? ?? const {};
    final secu = data['secu_params']?.toString() ?? '';
    if (secu.isNotEmpty && tempKey.isNotEmpty) {
      final decrypted = _aesDecryptJson(secu, tempKey);
      if (decrypted is Map) {
        for (final e in decrypted.entries) {
          if (e.value != null && e.value.toString().isNotEmpty) {
            _cookies[e.key.toString()] = e.value.toString();
          }
        }
      } else if (decrypted is String && decrypted.isNotEmpty) {
        _cookies['token'] = decrypted;
      }
    }
    if ((data['token']?.toString() ?? '').isNotEmpty) {
      _cookies['token'] = data['token'].toString();
    }
    if ((data['userid']?.toString() ?? '').isNotEmpty) {
      _cookies['userid'] = data['userid'].toString();
    }
    if (data['vip_type'] != null) {
      _cookies['vip_type'] = data['vip_type'].toString();
    }
    if ((data['vip_token']?.toString() ?? '').isNotEmpty) {
      _cookies['vip_token'] = data['vip_token'].toString();
    }
    if ((data['nickname']?.toString() ?? '').isNotEmpty) {
      _cookies['nickname'] = data['nickname'].toString();
    }
    final acc = await refreshAccount();
    if (acc == null) {
      throw PlatformException('酷狗密码登录成功，但未获取到有效的客户端 Token');
    }
    return acc;
  }

  @override
  Future<PlatformAccount> loginWithSmsCode(String phone, String code) async {
    final mobile = phone.trim();
    final verifyCode = code.trim();
    if (mobile.isEmpty || verifyCode.isEmpty) {
      throw PlatformException('手机号和验证码不能为空');
    }
    _ensureDeviceIds();
    final dateTime = DateTime.now().millisecondsSinceEpoch;
    final enc = _aesEncryptHex(jsonEncode({'mobile': mobile, 'code': verifyCode}));
    final tempKey = enc.tempKey ?? '';
    final maskedMobile =
        '${mobile.length > 2 ? mobile.substring(0, 2) : mobile}*****${mobile.length > 10 ? mobile[10] : ''}';
    final t2 = _aesEncryptHex(
      '$_guid|0f607264fc6318a92b9e13c65db7cd3c|||$dateTime',
      key: _liteT2Key,
      iv: _liteT2Iv,
    ).cipherHex;
    final t1 = _aesEncryptHex(
      '|$dateTime',
      key: _liteT1Key,
      iv: _liteT1Iv,
    ).cipherHex;
    final paramsKey = _md5Hex('$_appid$_androidSalt$_clientver$dateTime');
    final pk = _rsaPkcs1v15EncryptUpperHex(
      jsonEncode({'clienttime_ms': dateTime, 'key': tempKey}),
    );

    final res = await _request(
      baseUrl: 'https://loginserviceretry.kugou.com',
      path: '/v7/login_by_verifycode',
      method: 'POST',
      extraHeaders: const {
        'support-calm': '1',
        'User-Agent': 'Android16-1070-11440-130-0-LOGIN-wifi',
      },
      data: {
        'plat': 1,
        'support_multi': 1,
        't1': t1,
        't2': t2,
        'clienttime_ms': dateTime,
        'mobile': maskedMobile,
        'key': paramsKey,
        'pk': pk,
        'params': enc.cipherHex,
        'dfid': _dfid,
        'dev': '',
        'gitversion': '5f0b7c4',
      },
    );
    final status = (res['status'] as num?)?.toInt() ?? 0;
    if (status != 1) {
      final msg =
          (res['error_msg'] ?? res['data'] ?? '验证码登录失败').toString();
      throw PlatformException('酷狗验证码登录失败：$msg');
    }
    final data = res['data'] as Map<String, dynamic>? ?? const {};
    final secu = data['secu_params']?.toString() ?? '';
    if (secu.isNotEmpty && tempKey.isNotEmpty) {
      final decrypted = _aesDecryptJson(secu, tempKey);
      if (decrypted is Map) {
        for (final e in decrypted.entries) {
          if (e.value != null && e.value.toString().isNotEmpty) {
            _cookies[e.key.toString()] = e.value.toString();
          }
        }
      } else if (decrypted is String && decrypted.isNotEmpty) {
        _cookies['token'] = decrypted;
      }
    }
    if ((data['token']?.toString() ?? '').isNotEmpty) {
      _cookies['token'] = data['token'].toString();
    }
    if ((data['userid']?.toString() ?? '').isNotEmpty) {
      _cookies['userid'] = data['userid'].toString();
    }
    if (data['vip_type'] != null) {
      _cookies['vip_type'] = data['vip_type'].toString();
    }
    if ((data['vip_token']?.toString() ?? '').isNotEmpty) {
      _cookies['vip_token'] = data['vip_token'].toString();
    }
    if ((data['nickname']?.toString() ?? '').isNotEmpty) {
      _cookies['nickname'] = data['nickname'].toString();
    }
    final acc = await refreshAccount();
    if (acc == null) {
      throw PlatformException('酷狗验证码登录成功，但未获取到有效的客户端 Token');
    }
    return acc;
  }

  @override
  Future<PlatformAccount> loginWithCookie(String cookieInput) async {
    final raw = cookieInput.trim();
    if (raw.isEmpty) throw PlatformException('Cookie 不能为空');
    if (!raw.contains('=')) {
      _cookies['token'] = raw;
    } else {
      for (final part in raw.split(';')) {
        final idx = part.indexOf('=');
        if (idx > 0) {
          final k = part.substring(0, idx).trim();
          final v = part.substring(idx + 1).trim();
          if (v.isNotEmpty) _cookies[k] = v;
        }
      }
      // 酷狗网页版常把核心凭据打包在 KuGoo=KugooID=...&t=...&NickName=... 中
      final kugooCompound = _cookies['KuGoo'];
      if (kugooCompound != null && kugooCompound.contains('=')) {
        final decoded = _safeDecodeUri(kugooCompound);
        for (final kv in decoded.split('&')) {
          final idx = kv.indexOf('=');
          if (idx > 0) {
            final k = kv.substring(0, idx).trim();
            final v = kv.substring(idx + 1).trim();
            if (v.isNotEmpty) _cookies.putIfAbsent(k, () => v);
          }
        }
      }
      if ((_cookies['token'] ?? '').isEmpty && (_cookies['t'] ?? '').isNotEmpty) {
        _cookies['token'] = _cookies['t']!;
      }
      if ((_cookies['userid'] ?? '').isEmpty) {
        final kid = _cookies['KugooID'] ?? _cookies['KugouID'] ?? '';
        if (kid.isNotEmpty) _cookies['userid'] = kid;
      }
      if ((_cookies['nickname'] ?? '').isEmpty &&
          (_cookies['NickName'] ?? '').isNotEmpty) {
        _cookies['nickname'] = _cookies['NickName']!;
      }
    }
    final acc = await refreshAccount();
    if (acc == null) {
      throw PlatformException('酷狗账号凭据无效或已过期');
    }
    return acc;
  }

  @override
  Future<void> logout() async {
    _cookies.clear();
    _account = null;
  }

  Track _extractSong(Map<String, dynamic> raw) {
    final s = (raw['songinfo'] ?? raw['info'] ?? raw['song'] ?? raw['data'] ?? raw)
        as Map<String, dynamic>;
    var name = (s['OriSongName'] ??
            s['songname'] ??
            s['SongName'] ??
            s['audio_name'] ??
            s['name'] ??
            s['title'] ??
            '')
        .toString()
        .trim();
    var singer = (s['SingerName'] ??
            s['singer'] ??
            s['singername'] ??
            s['author_name'] ??
            '')
        .toString()
        .trim();
    if (singer.isEmpty && s['authors'] is List) {
      singer = (s['authors'] as List)
          .whereType<Map<String, dynamic>>()
          .map((a) => (a['author_name'] ?? a['name'] ?? '').toString().trim())
          .where((v) => v.isNotEmpty)
          .join('、');
    }
    if (name.isEmpty && singer.isEmpty) {
      final fn = (s['FileName'] ?? s['filename'] ?? '').toString();
      name = fn.trim();
    }
    name = name.replaceFirst(RegExp(r'\.(mp3|flac|wav|m4a)$', caseSensitive: false), '').trim();
    if (singer.isEmpty && name.contains(' - ')) {
      final sep = name.indexOf(' - ');
      if (sep > 0) {
        singer = name.substring(0, sep).trim();
        name = name.substring(sep + 3).trim();
      }
    }
    final hash = (s['FileHash'] ??
            s['hash'] ??
            s['Hash'] ??
            s['SQFileHash'] ??
            s['sqhash'] ??
            s['HQFileHash'] ??
            s['hqhash'] ??
            '')
        .toString();
    final albumId = (s['AlbumID'] ?? s['album_id'] ?? s['albumid'] ?? 0).toString();
    final sqHash = (s['SQFileHash'] ?? s['sqhash'] ?? s['SQ'] ?? '').toString();
    final hqHash = (s['HQFileHash'] ?? s['hqhash'] ?? s['HQ'] ?? '').toString();
    final hint = sqHash.length > 10
        ? 'FLAC'
        : hqHash.length > 10
            ? '320k'
            : null;
    final duration = num.tryParse((s['Duration'] ?? s['duration'])?.toString() ?? '');
    final timeLength = int.tryParse((s['timelength'] ?? s['time_length'])?.toString() ?? '');
    final durationMs = duration != null && duration.isFinite && duration > 0
        ? (duration > 10000 ? duration : duration * 1000).round()
        : (timeLength ?? 0).clamp(0, 1 << 31);

    final privilege = (s['Privilege'] ?? s['privilege'] ?? 0) as num;
    final payType = (s['PayType'] ?? s['pay_type'] ?? 0) as num;
    final isVip = privilege == 10 || payType == 3 || s['is_vip'] == 1;

    return Track(
      platformId: id,
      songId: hash.isNotEmpty ? hash : (s['audio_id'] ?? s['id'] ?? '').toString(),
      title: name.isEmpty ? '未知歌曲' : name,
      artists: singer.isEmpty ? const [] : singer.split(RegExp(r'、|,|/')),
      album: (s['AlbumName'] ?? s['album_name'] ?? '').toString(),
      coverUrl: (s['Image'] ?? s['img'] ?? s['cover'])?.toString().replaceAll('{size}', '400'),
      durationMs: durationMs,
      maxQualityHint: hint,
      isVip: isVip,
      extra: {
        'hash': hash,
        'sqHash': sqHash,
        'hqHash': hqHash,
        'albumId': albumId,
      },
    );
  }

  @override
  Future<List<Track>> searchTracks(
    String keyword, {
    int page = 1,
    int pageSize = 30,
  }) async {
    final res = await _request(
      path: '/v2/search/song',
      extraHeaders: {'x-router': 'complexsearch.kugou.com'},
      params: {
        'keyword': keyword.trim(),
        'page': page,
        'pagesize': pageSize,
        'platform': 'AndroidFilter',
        'iscorrection': 1,
        'privilegefilter': 0,
        'area_code': 1,
        'dopicfull': 1,
        'clientver': 201,
      },
    );
    if ((res['error_code'] as num?)?.toInt() == 152) {
      throw PlatformException('酷狗搜索需要先登录账号');
    }
    final data = res['data'] as Map<String, dynamic>? ?? const {};
    final lists = data['lists'] as List<dynamic>? ?? const [];
    return lists
        .whereType<Map<String, dynamic>>()
        .map(_extractSong)
        .where((t) => t.songId.isNotEmpty)
        .toList();
  }

  @override
  Future<List<PlaylistSummary>> getUserPlaylists() async {
    final uid = int.tryParse(_cookies['userid'] ?? '0') ?? 0;
    final token = _cookies['token'] ?? '';
    if (uid == 0 || token.isEmpty) {
      throw PlatformException('请先登录酷狗音乐账号');
    }

    Future<Map<String, dynamic>> fetchList({required bool web}) {
      final webAppId = int.tryParse(_cookies['a_id'] ?? '') ?? 1014;
      return _request(
        path: '/v7/get_all_list',
        method: 'POST',
        useWebSign: web,
        extraHeaders: {'x-router': 'cloudlist.service.kugou.com'},
        params: {
          'plat': web ? 0 : 1,
          if (web) 'appid': webAppId,
          'userid': uid,
          'token': token,
        },
        data: {
          'userid': uid,
          'token': token,
          'total_ver': 979,
          'type': 2,
          'page': 1,
          'pagesize': 50,
        },
      );
    }

    List<dynamic> extractInfo(Map<String, dynamic> res) {
      final d = res['data'];
      if (d is Map<String, dynamic>) {
        final info = d['info'];
        if (info is List<dynamic>) return info;
      } else if (d is List<dynamic>) {
        return d;
      }
      return const [];
    }

    var res = await fetchList(web: false);
    var info = extractInfo(res);
    if (info.isEmpty) {
      final webRes = await fetchList(web: true);
      final webInfo = extractInfo(webRes);
      if (webInfo.isNotEmpty) {
        res = webRes;
        info = webInfo;
      }
    }

    if (info.isEmpty) {
      final errCode = (res['error_code'] as num?)?.toInt() ?? 0;
      final status = (res['status'] as num?)?.toInt() ?? 1;
      if (errCode != 0 || status == 0) {
        throw PlatformException(
          '酷狗个人歌单拉取失败（网页版 Token 权限受限，错误码 $errCode），建议退出后改用「扫码登录」',
        );
      }
    }

    return info.whereType<Map<String, dynamic>>().map((pl) {
      return PlaylistSummary(
        platformId: id,
        playlistId: (pl['global_collection_id'] ?? pl['listid'] ?? pl['id'] ?? '').toString(),
        title: (pl['name'] ?? pl['specialname'] ?? '酷狗歌单').toString(),
        coverUrl: pl['pic']?.toString().replaceAll('{size}', '400'),
        trackCount: (pl['count'] as num?)?.toInt() ?? 0,
        creatorName: (pl['list_create_username'] ?? '').toString(),
      );
    }).toList();
  }

  @override
  Future<PlaylistPage> getPlaylistPage(
    String playlistId, {
    int page = 1,
    int pageSize = 50,
    String? cursor,
  }) async {
    final res = await _request(
      path: '/pubsongs/v2/get_other_list_file_nofilt',
      params: {
        'area_code': 1,
        'begin_idx': (page - 1) * pageSize,
        'plat': 1,
        'type': 1,
        'mode': 1,
        'personal_switch': 1,
        'extend_fields': 'abtags,hot_cmt,popularization',
        'pagesize': pageSize,
        'global_collection_id': playlistId,
      },
    );
    if ((res['status'] as num?)?.toInt() != 1) {
      throw PlatformException('获取酷狗歌单失败');
    }
    final data = res['data'] as Map<String, dynamic>? ?? const {};
    final songs = data['songs'] as List<dynamic>? ?? const [];
    final total = (data['count'] as num?)?.toInt() ?? 0;
    final tracks = songs.whereType<Map<String, dynamic>>().map(_extractSong).toList();
    final loadedSoFar = (page - 1) * pageSize + tracks.length;
    return PlaylistPage(
      summary: PlaylistSummary(
        platformId: id,
        playlistId: playlistId,
        title: '酷狗歌单 $playlistId',
        trackCount: total > 0 ? total : tracks.length,
      ),
      tracks: tracks,
      hasMore: tracks.isNotEmpty && loadedSoFar < total,
    );
  }

  @override
  Future<PlaylistDetail> getPlaylistDetail(String playlistId) async {
    final allTracks = <Track>[];
    var page = 1;
    var total = 0;
    var hasTotal = false;
    const pagesize = 100;
    do {
      final res = await _request(
        path: '/pubsongs/v2/get_other_list_file_nofilt',
        params: {
          'area_code': 1,
          'begin_idx': (page - 1) * pagesize,
          'plat': 1,
          'type': 1,
          'mode': 1,
          'personal_switch': 1,
          'extend_fields': 'abtags,hot_cmt,popularization',
          'pagesize': pagesize,
          'global_collection_id': playlistId,
        },
      );
      if ((res['status'] as num?)?.toInt() != 1) {
        throw PlatformException('获取酷狗歌单失败');
      }
      final data = res['data'] as Map<String, dynamic>? ?? const {};
      final songs = data['songs'] as List<dynamic>? ?? const [];
      final count = int.tryParse(data['count']?.toString() ?? '');
      if (page == 1) { hasTotal = count != null; total = count ?? songs.length; }
      allTracks.addAll(songs.whereType<Map<String, dynamic>>().map(_extractSong));
      if (songs.isEmpty) break;
      page++;
    } while (allTracks.length < total);

    return PlaylistDetail(
      summary: PlaylistSummary(
        platformId: id,
        playlistId: playlistId,
        title: '酷狗歌单 $playlistId',
        trackCount: allTracks.length,
      ),
      tracks: allTracks,
      isComplete: hasTotal && allTracks.length >= total,
    );
  }

  @override
  Future<PlaylistDetail> resolveInput(String input) async {
    var text = input.trim();
    if (text.isEmpty) throw PlatformException('请输入酷狗歌单链接或 ID');
    final urlMatch = RegExp(r'https?://\S+').firstMatch(text);
    if (urlMatch != null) {
      final resp = await _dio.head<dynamic>(
        urlMatch.group(0)!,
        options: Options(followRedirects: true, validateStatus: (_) => true),
      );
      text = resp.realUri.toString();
      final pid = Uri.tryParse(text)?.queryParameters['global_specialid'] ??
          Uri.tryParse(text)?.queryParameters['id'];
      if (pid != null && pid.isNotEmpty) {
        return getPlaylistDetail(pid);
      }
    }
    return getPlaylistDetail(text);
  }

  @override
  Future<ResolvedMediaStream> resolveTrackStream(
    Track track,
    AudioQuality requestedQuality,
  ) async {
    final hash = (track.extra['hash'] ?? track.songId).toString().toLowerCase();
    final albumId = int.tryParse((track.extra['albumId'] ?? '0').toString()) ?? 0;

    final qualityOrder = <({AudioQuality q, String param})>[
      if (requestedQuality.priority >= AudioQuality.lossless.priority)
        (q: AudioQuality.lossless, param: 'flac'),
      if (requestedQuality.priority >= AudioQuality.high.priority)
        (q: AudioQuality.high, param: '320'),
      (q: AudioQuality.standard, param: '128'),
    ];

    for (final item in qualityOrder) {
      final res = await _request(
        path: '/v5/url',
        extraHeaders: {'x-router': 'trackercdn.kugou.com'},
        encryptKey: true,
        params: {
          'album_id': albumId,
          'area_code': 1,
          'hash': hash,
          'ssa_flag': 'is_fromtrack',
          'version': 11430,
          'page_id': 967177915,
          'quality': item.param,
          'album_audio_id': 0,
          'behavior': 'play',
          'pid': 411,
          'cmd': 26,
          'pidversion': 3001,
          'IsFreePart': 0,
          'ppage_id': '356753938,823673182,967485191',
          'cdnBackup': 1,
          'module': '',
          'clientver': 11430,
        },
      );
      final urls = res['url'] as List<dynamic>? ??
          (res['data']?['url'] as List<dynamic>? ?? const []);
      final url = urls.isNotEmpty
          ? urls.first.toString()
          : (res['backupUrl'] is List && (res['backupUrl'] as List).isNotEmpty
              ? (res['backupUrl'] as List).first.toString()
              : '');
      if (url.isNotEmpty) {
        final ext = item.q == AudioQuality.lossless ? '.flac' : '.mp3';
        return ResolvedMediaStream(
          url: url,
          extension: ext,
          actualQuality: item.q,
          expectedSize: (res['fileSize'] as num?)?.toInt(),
        );
      }
    }
    if (track.isVip || _account?.isVip != true) {
      throw PlatformException(
        isLoggedIn
            ? '没有 VIP 权限：该歌曲为酷狗 VIP 专享，当前账号没有 VIP 权限'
            : '需要 VIP 登录：该歌曲为酷狗 VIP 专享，请先在平台账号中登录',
      );
    }
    throw PlatformException('酷狗未返回可用的歌曲下载地址（可能暂无版权或登录状态已过期）');
  }

  @override
  Future<String?> fetchLyrics(Track track) async {
    try {
      final hash = (track.extra['hash'] ?? track.songId).toString().trim();
      final keyword = track.artistDisplay.isNotEmpty
          ? '${track.artistDisplay} - ${track.title}'
          : track.title;
      final duration = track.durationMs > 0 ? track.durationMs : 240000;

      Future<List<dynamic>> searchCandidates({required bool withHash}) async {
        final resp = await _dio.get<dynamic>(
          'https://lyrics.kugou.com/search',
          queryParameters: {
            'ver': 1,
            'man': 'yes',
            'client': 'pc',
            'keyword': keyword,
            'duration': duration,
            if (withHash && hash.isNotEmpty) 'hash': hash,
          },
        );
        final data =
            resp.data is String ? jsonDecode(resp.data as String) : resp.data;
        if (data is! Map<String, dynamic>) return const [];
        return data['candidates'] as List<dynamic>? ?? const [];
      }

      var candidates = await searchCandidates(withHash: true);
      if (candidates.isEmpty && hash.isNotEmpty) {
        candidates = await searchCandidates(withHash: false);
      }
      if (candidates.isEmpty) return null;

      Future<({String lrc, bool hasTranslation})?> downloadCandidate(
        Map<String, dynamic> cand,
      ) async {
        final id = cand['id']?.toString() ?? '';
        final accesskey = cand['accesskey']?.toString() ?? '';
        if (id.isEmpty || accesskey.isEmpty) return null;

        final krcResp = await _dio.get<dynamic>(
          'https://lyrics.kugou.com/download',
          queryParameters: {
            'ver': 1,
            'client': 'pc',
            'id': id,
            'accesskey': accesskey,
            'fmt': 'krc',
            'charset': 'utf8',
          },
        );
        final krcData = krcResp.data is String
            ? jsonDecode(krcResp.data as String)
            : krcResp.data;
        if (krcData is Map<String, dynamic>) {
          final encoded = krcData['content']?.toString() ?? '';
          if (encoded.isNotEmpty) {
            final decodedKrc = decodeKrcBytes(base64Decode(encoded));
            if (decodedKrc != null && decodedKrc.trim().isNotEmpty) {
              return parseKrcToLrc(decodedKrc);
            }
          }
        }

        // Fallback to plain LRC if KRC fails
        final dlResp = await _dio.get<dynamic>(
          'https://lyrics.kugou.com/download',
          queryParameters: {
            'ver': 1,
            'client': 'pc',
            'id': id,
            'accesskey': accesskey,
            'fmt': 'lrc',
            'charset': 'utf8',
          },
        );
        final dlData = dlResp.data is String
            ? jsonDecode(dlResp.data as String)
            : dlResp.data;
        if (dlData is! Map<String, dynamic>) return null;
        final encoded = dlData['content']?.toString() ?? '';
        if (encoded.isEmpty) return null;

        var decoded = utf8.decode(base64Decode(encoded), allowMalformed: true);
        if (decoded.startsWith('\uFEFF')) {
          decoded = decoded.substring(1);
        }
        final trimmed = decoded.trim();
        if (trimmed.isEmpty) return null;
        return (lrc: trimmed, hasTranslation: false);
      }

      String? fallbackLrc;
      for (final cand in candidates.take(3)) {
        if (cand is! Map<String, dynamic>) continue;
        final parsed = await downloadCandidate(cand);
        if (parsed == null) continue;
        if (parsed.hasTranslation) return parsed.lrc;
        fallbackLrc ??= parsed.lrc;
      }
      return fallbackLrc;
    } catch (_) {
      return null;
    }
  }

  static const List<int> _krcKey = [
    64, 71, 97, 119, 94, 50, 116, 71, 81, 54, 49, 45, 206, 210, 110, 105,
  ];

  static String? decodeKrcBytes(Uint8List raw) {
    if (raw.length <= 4) return null;
    // Check 'krc1' header
    if (raw[0] != 0x6B || raw[1] != 0x72 || raw[2] != 0x63 || raw[3] != 0x31) {
      var text = utf8.decode(raw, allowMalformed: true);
      if (text.startsWith('\uFEFF')) text = text.substring(1);
      return text;
    }
    final xored = Uint8List(raw.length - 4);
    for (var i = 0; i < xored.length; i++) {
      xored[i] = raw[i + 4] ^ _krcKey[i % _krcKey.length];
    }
    final decompressed = zlib.decode(xored);
    var text = utf8.decode(decompressed, allowMalformed: true);
    if (text.startsWith('\uFEFF')) text = text.substring(1);
    return text;
  }

  static ({String lrc, bool hasTranslation}) parseKrcToLrc(String krcText) {
    List<String>? translations;
    final timedLines = <({String ts, String text})>[];
    final lineReg = RegExp(r'^\[(\d+),(\d+)\](.*)$');
    final wordTagReg = RegExp(r'<[^>]*>');

    for (final rawLine in krcText.split('\n')) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;
      if (line.startsWith('[language:') && line.endsWith(']')) {
        try {
          final b64 = line.substring('[language:'.length, line.length - 1);
          final langJson = jsonDecode(
            utf8.decode(base64Decode(b64), allowMalformed: true),
          );
          if (langJson is Map<String, dynamic>) {
            final content = langJson['content'] as List<dynamic>? ?? const [];
            for (final item in content) {
              if (item is Map && item['type'] == 1) {
                final lc = item['lyricContent'] as List<dynamic>? ?? const [];
                translations = lc.map((entry) {
                  if (entry is List) {
                    return entry.map((e) => e?.toString() ?? '').join('').trim();
                  }
                  return entry?.toString().trim() ?? '';
                }).toList();
                break;
              }
            }
          }
        } catch (_) {}
        continue;
      }

      final m = lineReg.firstMatch(line);
      if (m == null) continue;
      final startMs = int.tryParse(m.group(1) ?? '') ?? 0;
      final text = (m.group(3) ?? '').replaceAll(wordTagReg, '').trim();
      final mm = (startMs ~/ 60000).toString().padLeft(2, '0');
      final ss = ((startMs % 60000) ~/ 1000).toString().padLeft(2, '0');
      final cc = ((startMs % 1000) ~/ 10).toString().padLeft(2, '0');
      timedLines.add((ts: '[$mm:$ss.$cc]', text: text));
    }

    final origBuf = StringBuffer();
    final transBuf = StringBuffer();
    var hasTranslation = false;

    for (var i = 0; i < timedLines.length; i++) {
      final item = timedLines[i];
      if (item.text.isNotEmpty) {
        origBuf.writeln('${item.ts}${item.text}');
      }
      if (translations != null && i < translations.length) {
        final tr = translations[i];
        if (tr.isNotEmpty && item.text.isNotEmpty) {
          hasTranslation = true;
          transBuf.writeln('${item.ts}$tr');
        }
      }
    }

    final orig = origBuf.toString().trim();
    final trans = transBuf.toString().trim();
    if (orig.isEmpty) {
      return (lrc: krcText.trim(), hasTranslation: false);
    }
    return (
      lrc: trans.isNotEmpty ? '$orig\n$trans' : orig,
      hasTranslation: hasTranslation,
    );
  }
}
