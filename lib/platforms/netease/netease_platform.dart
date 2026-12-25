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
import 'netease_crypto.dart';

class NeteasePlatform extends MusicPlatformAdapter
    implements AuthorizedDownloadSource, PlaybackAccessSource {
  NeteasePlatform({Dio? dio})
      : _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 12),
              receiveTimeout: const Duration(seconds: 25),
              headers: {'User-Agent': _userAgent},
              validateStatus: (status) => status != null && status < 500,
            )) {
    if (!kIsWeb && _dio.httpClientAdapter is IOHttpClientAdapter) {
      (_dio.httpClientAdapter as IOHttpClientAdapter).createHttpClient = () {
        final client = HttpClient();
        client.findProxy = (_) => 'DIRECT';
        return client;
      };
    }
  }

  static const String _eapiHost = 'https://interface.music.163.com';
  static const String _userAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36 '
      'NeteaseMusicDesktop/3.1.27.204968';

  final Dio _dio;
  final Map<String, String> _cookies = {};
  final Random _random = Random();

  String _deviceId = '';
  PlatformAccount? _account;
  bool _guestChecked = false;
  final Map<String, ({PlaylistSummary summary, List<int> trackIds})> _playlistCache = {};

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
  String get loginHint => '支持官方客户端扫码登录，或粘贴包含 MUSIC_U=... 的 Cookie。';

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
    _deviceId = List.generate(32, (_) => chars[_random.nextInt(chars.length)]).join();
    return _deviceId;
  }

  @override
  Future<void> restoreSession(Map<String, dynamic>? saved) async {
    _cookies.clear();
    _account = null;
    _guestChecked = false;
    if (saved == null) {
      _ensureDeviceId();
      return;
    }
    _deviceId = (saved['deviceId'] as String?) ?? '';
    _ensureDeviceId();
    final rawCookies = saved['cookies'] as Map<String, dynamic>?;
    if (rawCookies != null) {
      for (final entry in rawCookies.entries) {
        if (entry.value != null && entry.value.toString().isNotEmpty) {
          _cookies[entry.key] = entry.value.toString();
        }
      }
    }
    if (saved['account'] is Map<String, dynamic>) {
      _account = PlatformAccount.fromJson(saved['account'] as Map<String, dynamic>);
    }
  }

  @override
  Map<String, dynamic>? exportSession() {
    return {
      'deviceId': _ensureDeviceId(),
      'cookies': _cookies,
      'account': _account?.toJson(),
    };
  }

  void _absorbSetCookies(Headers headers) {
    final setCookies = headers.map['set-cookie'] ?? const <String>[];
    for (final line in setCookies) {
      final first = line.split(';').first;
      final idx = first.indexOf('=');
      if (idx > 0) {
        final name = first.substring(0, idx).trim();
        final value = first.substring(idx + 1).trim();
        if (value.isNotEmpty) {
          _cookies[name] = value;
        }
      }
    }
  }

  Map<String, String> _clientHeader() {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final reqSuffix = _random.nextInt(10000).toString().padLeft(4, '0');
    final h = <String, String>{
      'osver': '10.0.22631',
      'deviceId': _ensureDeviceId(),
      'os': 'pc',
      'appver': '3.1.27.204968',
      'versioncode': '204968',
      'mobilename': '',
      'buildver': '${nowMs ~/ 1000}',
      'resolution': '1920x1080',
      '__csrf': _cookies['__csrf'] ?? '',
      'channel': 'netease',
      'requestId': '${nowMs}_$reqSuffix',
    };
    if ((_cookies['MUSIC_U'] ?? '').isNotEmpty) {
      h['MUSIC_U'] = _cookies['MUSIC_U']!;
    }
    if ((_cookies['MUSIC_A'] ?? '').isNotEmpty) {
      h['MUSIC_A'] = _cookies['MUSIC_A']!;
    }
    return h;
  }

  Future<void> _ensureGuestFirst(String path) async {
    if (path == '/register/anonimous' || _guestChecked) return;
    _guestChecked = true;
    if ((_cookies['MUSIC_U'] ?? '').isNotEmpty ||
        (_cookies['MUSIC_A'] ?? '').isNotEmpty) {
      return;
    }
    try {
      await _eapiSend('/register/anonimous', {
        'username': NeteaseCrypto.anonymousUsername(_ensureDeviceId()),
      });
    } catch (_) {
      // Guest token is best-effort.
    }
  }

  Future<Map<String, dynamic>> _eapiRaw(
    String path,
    Map<String, dynamic> params,
  ) async {
    await _ensureGuestFirst(path);
    return _eapiSend(path, params);
  }

  Future<Map<String, dynamic>> _weapi(
    String path,
    Map<String, dynamic> params,
  ) async {
    await _ensureGuestFirst(path);
    final csrf = _cookies['__csrf'] ?? '';
    final payload = <String, dynamic>{
      ...params,
      if (csrf.isNotEmpty) 'csrf_token': csrf,
    };
    final enc = NeteaseCrypto.weapiParams(jsonEncode(payload));
    final cookieMap = <String, String>{
      'os': 'pc',
      'appver': '3.1.17.204416',
      'deviceId': _ensureDeviceId(),
      ..._cookies,
    };
    final cookieHeader =
        cookieMap.entries.map((e) => '${e.key}=${e.value}').join('; ');

    final response = await _dio.post<dynamic>(
      'https://music.163.com/weapi$path',
      queryParameters: csrf.isNotEmpty ? {'csrf_token': csrf} : null,
      data: {
        'params': enc.params,
        'encSecKey': enc.encSecKey,
      },
      options: Options(
        contentType: Headers.formUrlEncodedContentType,
        headers: {
          'User-Agent': _userAgent,
          'Referer': 'https://music.163.com',
          'Cookie': cookieHeader,
        },
        responseType: ResponseType.plain,
      ),
    );
    _absorbSetCookies(response.headers);
    final raw = response.data?.toString() ?? '';
    final decoded = jsonDecode(raw);
    if (decoded is Map<String, dynamic>) return decoded;
    throw PlatformException('网易云返回格式异常');
  }

  Future<Map<String, dynamic>> _eapiSend(
    String path,
    Map<String, dynamic> params,
  ) async {
    final headerMap = _clientHeader();
    final body = <String, dynamic>{
      ...params,
      'header': headerMap,
    };
    final jsonText = jsonEncode(body);
    final encryptedParams = NeteaseCrypto.eapiParams('/api$path', jsonText);
    final cookieHeader = _cookies.entries
        .map((e) => '${e.key}=${e.value}')
        .join('; ');

    final response = await _dio.post<dynamic>(
      '$_eapiHost/eapi$path',
      data: 'params=$encryptedParams',
      options: Options(
        contentType: Headers.formUrlEncodedContentType,
        headers: {
          'User-Agent': _userAgent,
          if (cookieHeader.isNotEmpty) 'Cookie': cookieHeader,
        },
        responseType: ResponseType.plain,
      ),
    );
    _absorbSetCookies(response.headers);
    final raw = response.data?.toString() ?? '';
    if (raw.isEmpty) {
      throw PlatformException('网易云接口返回空响应');
    }
    final decoded = jsonDecode(raw);
    if (decoded is! Map<String, dynamic>) {
      throw PlatformException('网易云接口返回格式异常');
    }
    return decoded;
  }

  Future<Map<String, dynamic>> _eapi(
    String path,
    Map<String, dynamic> params,
  ) async {
    final res = await _eapiRaw(path, params);
    final code = (res['code'] as num?)?.toInt() ?? -1;
    if (code != 200) {
      final msg = (res['message'] ?? res['msg'] ?? '请求失败 ($code)').toString();
      throw PlatformException(msg, code: code.toString());
    }
    return res;
  }

  @override
  Future<PlatformAccount?> refreshAccount() async {
    if ((_cookies['MUSIC_U'] ?? '').isEmpty) {
      _account = null;
      return null;
    }
    try {
      final res = await _eapi('/w/nuser/account/get', {});
      final profile = res['profile'] as Map<String, dynamic>?;
      if (profile == null) {
        _account = null;
        return null;
      }
      final account = res['account'] as Map<String, dynamic>?;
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
      return _account;
    } catch (_) {
      return _account;
    }
  }

  @override
  Future<QrLoginSession> startQrLogin() async {
    final res = await _eapi('/login/qrcode/unikey', {'type': 1});
    final key = res['unikey']?.toString() ?? '';
    if (key.isEmpty) {
      throw PlatformException('获取网易云二维码 key 失败');
    }
    return QrLoginSession(
      key: key,
      qrContent: 'https://music.163.com/login?codekey=$key',
    );
  }

  @override
  Future<QrPollResult> pollQrLogin(QrLoginSession session) async {
    final res = await _eapiRaw('/login/qrcode/client/login', {
      'key': session.key,
      'type': 1,
    });
    final code = (res['code'] as num?)?.toInt() ?? -1;
    switch (code) {
      case 800:
        return const QrPollResult(status: QrLoginStatus.expired, message: '二维码已过期');
      case 801:
        return const QrPollResult(status: QrLoginStatus.waiting, message: '等待扫码');
      case 802:
        return QrPollResult(
          status: QrLoginStatus.scanned,
          scannedNickname: res['nickname']?.toString(),
          message: '已扫码，请在手机上确认登录',
        );
      case 803:
        final cookieStr = res['cookie']?.toString();
        if (cookieStr != null && cookieStr.isNotEmpty) {
          _importCookieString(cookieStr);
        }
        await refreshAccount();
        return const QrPollResult(status: QrLoginStatus.confirmed, message: '登录成功');
      default:
        return QrPollResult(
          status: QrLoginStatus.failed,
          message: res['message']?.toString() ?? '扫码状态异常 ($code)',
        );
    }
  }

  void _importCookieString(String raw) {
    for (final part in raw.split(';')) {
      final trimmed = part.trim();
      final idx = trimmed.indexOf('=');
      if (idx <= 0) continue;
      final k = trimmed.substring(0, idx).trim();
      final v = trimmed.substring(idx + 1).trim();
      if (const {'MUSIC_U', 'MUSIC_A', '__csrf'}.contains(k) ||
          !raw.contains(';')) {
        _cookies[k] = v;
      }
    }
  }

  Future<PlatformAccount> _finishDirectLogin(
    Map<String, dynamic> res, {
    required String actionLabel,
  }) async {
    final code = (res['code'] as num?)?.toInt() ?? -1;
    if (code != 200) {
      final msg =
          (res['message'] ?? res['msg'] ?? '$actionLabel失败 ($code)').toString();
      final verifyUrl =
          (res['redirectUrl'] ?? res['verifyUrl'] ?? '').toString().trim();
      if (verifyUrl.startsWith('http') || code == -460 || code == 250) {
        throw VerificationRequiredException(
          '网易云安全验证：$msg',
          verifyUrl: verifyUrl.startsWith('http') ? verifyUrl : null,
        );
      }
      throw PlatformException('$actionLabel失败：$msg');
    }
    final cookieStr = res['cookie']?.toString();
    if (cookieStr != null && cookieStr.isNotEmpty) {
      _importCookieString(cookieStr);
    }
    _guestChecked = true;
    final acc = await refreshAccount();
    if (acc == null) {
      throw PlatformException('$actionLabel成功，但未获取到有效登录态');
    }
    return acc;
  }

  @override
  Future<void> sendSmsCode(String phone) async {
    final mobile = phone.trim();
    if (!RegExp(r'^1\d{10}$').hasMatch(mobile)) {
      throw PlatformException('请输入正确的 11 位手机号码');
    }
    final res = await _weapi('/sms/captcha/sent', {
      'ctcode': '86',
      'secrete': 'music_middleuser_pclogin',
      'cellphone': mobile,
    });
    final code = (res['code'] as num?)?.toInt() ?? -1;
    if (code != 200) {
      final msg = (res['message'] ?? res['msg'] ?? '发送验证码失败 ($code)').toString();
      final verifyUrl =
          (res['redirectUrl'] ?? res['verifyUrl'] ?? '').toString().trim();
      if (verifyUrl.startsWith('http') || code == -460) {
        throw VerificationRequiredException(
          '网易云安全验证：$msg',
          verifyUrl: verifyUrl.startsWith('http') ? verifyUrl : null,
        );
      }
      throw PlatformException('发送验证码失败：$msg');
    }
  }

  @override
  Future<PlatformAccount> loginWithSmsCode(String phone, String code) async {
    final mobile = phone.trim();
    final captcha = code.trim();
    if (mobile.isEmpty || captcha.isEmpty) {
      throw PlatformException('手机号和验证码不能为空');
    }
    final res = await _weapi('/w/login/cellphone', {
      'type': '1',
      'https': 'true',
      'phone': mobile,
      'countrycode': '86',
      'remember': 'true',
      'secureCaptcha': '',
      'captcha': captcha,
    });
    return _finishDirectLogin(res, actionLabel: '网易云验证码登录');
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
    final Map<String, dynamic> res;
    if (user.contains('@')) {
      res = await _eapiRaw('/w/login', {
        'type': '0',
        'https': 'true',
        'username': user,
        'password': pwdMd5,
        'rememberLogin': 'true',
      });
    } else {
      res = await _weapi('/w/login/cellphone', {
        'type': '1',
        'https': 'true',
        'phone': user,
        'countrycode': '86',
        'remember': 'true',
        'secureCaptcha': '',
        'password': pwdMd5,
      });
    }
    return _finishDirectLogin(res, actionLabel: '网易云密码登录');
  }

  @override
  Future<PlatformAccount> loginWithCookie(String cookieInput) async {
    final trimmed = cookieInput.trim();
    if (trimmed.isEmpty) {
      throw PlatformException('Cookie 不能为空');
    }
    if (!trimmed.contains('=')) {
      _cookies['MUSIC_U'] = trimmed;
    } else {
      _importCookieString(trimmed);
    }
    _guestChecked = true;
    final acc = await refreshAccount();
    if (acc == null) {
      _cookies.remove('MUSIC_U');
      throw PlatformException('Cookie 无效或已过期，请重新获取');
    }
    return acc;
  }

  @override
  Future<void> logout() async {
    try {
      await _eapiRaw('/logout', {});
    } catch (_) {}
    _cookies.remove('MUSIC_U');
    _cookies.remove('__csrf');
    _account = null;
    _guestChecked = false;
  }

  Track _parseTrack(Map<String, dynamic> song, {Map<String, dynamic>? privilege}) {
    final ar = (song['ar'] as List<dynamic>? ?? song['artists'] as List<dynamic>? ?? const [])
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

    final fee = (pl?['fee'] as num?)?.toInt() ?? (song['fee'] as num?)?.toInt() ?? 0;

    return Track(
      platformId: id,
      songId: song['id'].toString(),
      title: song['name']?.toString() ?? '未知歌曲',
      artists: ar,
      album: al?['name']?.toString() ?? '',
      coverUrl: al?['picUrl']?.toString(),
      durationMs: (song['dt'] as num?)?.toInt() ??
          (song['duration'] as num?)?.toInt() ??
          0,
      maxQualityHint: hint,
      extra: {
        if (song['no'] case final int number when number > 0 && number <= 65535) 'trackNumber': number,
        if (song['publishTime'] case final int time when time > 0 && time < 253402300800000)
          'year': DateTime.fromMillisecondsSinceEpoch(time, isUtc:true).year,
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
        all.add(PlaylistSummary(
          platformId: id,
          playlistId: item['id'].toString(),
          title: item['name']?.toString() ?? '未命名歌单',
          coverUrl: item['coverImgUrl']?.toString(),
          trackCount: (item['trackCount'] as num?)?.toInt() ?? 0,
          creatorName: creator?['nickname']?.toString() ?? '',
          description: item['description']?.toString() ?? '',
        ));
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
      for (final p in (res['privileges'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()) {
        final pid = (p['id'] as num?)?.toInt();
        if (pid != null) privMap[pid] = p;
      }
      for (final s in (res['songs'] as List<dynamic>? ?? const [])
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
    return PlaylistDetail(summary: summary, tracks: tracks,
        isComplete: pl['trackCount'] is num && tracks.length == summary.trackCount);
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

    final playlistMatch =
        RegExp(r'(?:playlist\?id=|playlist/)(\d+)').firstMatch(text);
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
        headers: const {'User-Agent': _userAgent},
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
        final limit = start is num && end is num && start >= 0 && end > start &&
                start.isFinite && end.isFinite && end - start <= 600
            ? Duration(milliseconds: ((end - start) * 1000).round())
            : null;
        final stream = ResolvedMediaStream(
          url: url,
          extension: ext,
          actualQuality: _parseLevel(actualLevel, q),
          headers: const {'User-Agent': _userAgent},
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
