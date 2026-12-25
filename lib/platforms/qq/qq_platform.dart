import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../core/models/audio_quality.dart';
import '../../core/models/platform_account.dart';
import '../../core/models/playlist.dart';
import '../../core/models/track.dart';
import '../../core/platform/music_platform.dart';

class QqPlatform extends MusicPlatformAdapter
    implements AuthorizedDownloadSource, PlaybackAccessSource {
  QqPlatform({Dio? dio})
      : _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 10),
              receiveTimeout: const Duration(seconds: 20),
              headers: {
                'User-Agent': _webUa,
                'Referer': 'https://y.qq.com/',
                'Origin': 'https://y.qq.com',
              },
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

  static const String _webUa =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/148.0.0.0 Safari/537.36';
  static const String _musicuUrl = 'https://u.y.qq.com/cgi-bin/musicu.fcg';
  static const String _musicDomain = 'https://isure.stream.qqmusic.qq.com/';

  final Dio _dio;
  final Random _random = Random();

  String _cookie = '';
  String _uin = '';
  String _musicKey = '';
  PlatformAccount? _account;
  String _qrSig = '';
  final Map<String, String> _qrCookies = {};

  @override
  String get id => 'qq';

  @override
  String get displayName => 'QQ 音乐';

  @override
  String get shortName => 'QQ';

  @override
  IconData get icon => Icons.queue_music_rounded;

  @override
  Color get accentColor => const Color(0xFF31C27C);

  @override
  String get loginHint =>
      '可在浏览器登录 y.qq.com 后复制 Cookie（需包含 uin 与 qqmusic_key）粘贴到此处；未登录也可直接搜索与解析歌单。';

  @override
  PlatformCapabilities get capabilities => const PlatformCapabilities(
        supportsQrLogin: true,
        supportsCookieLogin: true,
        supportsSearch: true,
        supportsUserPlaylists: true,
        supportsPlaylistLink: true,
        supportedQualities: [
          AudioQuality.hires,
          AudioQuality.lossless,
          AudioQuality.high,
          AudioQuality.standard,
        ],
      );

  @override
  PlatformAccount? get currentAccount => _account;

  String _randomGuid() => List.generate(
        32,
        (_) => _random.nextInt(16).toRadixString(16),
      ).join();

  String _randomSearchId() {
    final t = (1 + _random.nextInt(20)) * 18014398509481984;
    final n = _random.nextInt(4194304) * 4294967296;
    final r = DateTime.now().millisecondsSinceEpoch % (24 * 60 * 60 * 1000);
    return '${t + n + r}';
  }

  int _hash33(String s, [int init = 0]) {
    var h = init;
    for (final code in s.codeUnits) {
      h = ((h << 5) + h + code) & 0x7FFFFFFF;
    }
    return h;
  }

  String _extractCookieValue(String raw, List<String> keys) {
    for (final key in keys) {
      final m = RegExp('(?:^|;\\s*)$key=([^;\\s]+)').firstMatch(raw);
      if (m != null && (m.group(1)?.isNotEmpty ?? false)) {
        return m.group(1)!;
      }
    }
    return '';
  }

  void _syncCookieFields(String raw) {
    _cookie = raw.trim();
    _uin = _extractCookieValue(_cookie, ['uin', 'o_uin', 'wxuin', 'musicid'])
        .replaceFirst(RegExp(r'^o0*'), '');
    _musicKey = _extractCookieValue(_cookie, ['qqmusic_key', 'qm_keyst', 'musickey']);
  }

  Map<String, dynamic> _commParams() => {
        'cv': 13020508,
        'v': 13020508,
        'QIMEI36': '6c9d3cd110abca9b16311cee10001e717614',
        'ct': '11',
        'tmeAppID': 'qqmusic',
        'format': 'json',
        'inCharset': 'utf-8',
        'outCharset': 'utf-8',
        'uid': _uin.isNotEmpty ? _uin : '3931641530',
        if (_uin.isNotEmpty && _musicKey.isNotEmpty) 'qq': _uin,
        if (_uin.isNotEmpty && _musicKey.isNotEmpty) 'authst': _musicKey,
      };

  Future<Map<String, dynamic>> _postMusicu(
    String module,
    String method,
    Map<String, dynamic> params, {
    String ct = '11',
  }) async {
    final comm = _commParams()..['ct'] = ct;
    final payload = {
      'comm': comm,
      '$module.$method': {
        'module': module,
        'method': method,
        'param': params,
      },
    };
    final resp = await _dio.post<dynamic>(
      _musicuUrl,
      data: jsonEncode(payload),
      options: Options(
        contentType: 'application/json; charset=utf-8',
        headers: {
          if (_cookie.isNotEmpty) 'Cookie': _cookie,
        },
      ),
    );
    final data = resp.data is String ? jsonDecode(resp.data as String) : resp.data;
    if (data is! Map<String, dynamic>) {
      throw PlatformException('QQ 音乐接口返回格式异常');
    }
    return data;
  }

  @override
  Future<void> restoreSession(Map<String, dynamic>? saved) async {
    _cookie = '';
    _uin = '';
    _musicKey = '';
    _account = null;
    if (saved == null) return;
    _syncCookieFields((saved['cookie'] as String?) ?? '');
    if (saved['account'] is Map<String, dynamic>) {
      _account = PlatformAccount.fromJson(saved['account'] as Map<String, dynamic>);
    }
  }

  @override
  Map<String, dynamic>? exportSession() {
    if (_cookie.isEmpty && _account == null) return null;
    return {
      'cookie': _cookie,
      'account': _account?.toJson(),
    };
  }

  @override
  Future<PlatformAccount?> refreshAccount() async {
    if (_uin.isEmpty || _musicKey.isEmpty) {
      _account = null;
      return null;
    }
    try {
      final resp = await _dio.get<dynamic>(
        'https://c.y.qq.com/rsc/fcgi-bin/fcg_get_user_info.fcg',
        queryParameters: {
          'uin': _uin,
          'g_tk': _hash33(_musicKey).toString(),
          'format': 'json',
        },
        options: Options(headers: {'Cookie': _cookie}),
      );
      final data = resp.data is String ? jsonDecode(resp.data as String) : resp.data;
      if (data is Map<String, dynamic> && (data['code'] as num?)?.toInt() == 0) {
        final creator = data['data']?['creator'] as Map<String, dynamic>?;
        final nick = creator?['nick']?.toString().trim() ?? '';
        final avatar = creator?['headpic']?.toString().trim();
        final isVip = (data['data']?['vip_info']?['vip'] ?? 0) == 1;
        _account = PlatformAccount(
          platformId: id,
          userId: _uin,
          nickname: nick.isNotEmpty ? nick : 'QQ 用户 $_uin',
          avatarUrl: (avatar != null && avatar.isNotEmpty) ? avatar : null,
          isVip: isVip,
          vipLabel: isVip ? '绿钻 VIP' : '普通账号',
          loggedInAt: DateTime.now(),
        );
        return _account;
      }
    } catch (_) {}

    _account = PlatformAccount(
      platformId: id,
      userId: _uin,
      nickname: 'QQ 用户 $_uin',
      vipLabel: '已登录',
      loggedInAt: DateTime.now(),
    );
    return _account;
  }

  @override
  Future<QrLoginSession> startQrLogin() async {
    _qrCookies.clear();
    _qrSig = '';
    final resp = await _dio.get<List<int>>(
      'https://ssl.ptlogin2.qq.com/ptqrshow',
      queryParameters: {
        'appid': '716027609',
        'e': '2',
        'l': 'M',
        's': '3',
        'd': '72',
        'v': '4',
        't': _random.nextDouble().toString(),
        'daid': '383',
        'pt_3rd_aid': '100497308',
      },
      options: Options(responseType: ResponseType.bytes),
    );
    for (final line in resp.headers.map['set-cookie'] ?? const <String>[]) {
      final first = line.split(';').first;
      final idx = first.indexOf('=');
      if (idx > 0) {
        final k = first.substring(0, idx).trim();
        final v = first.substring(idx + 1).trim();
        _qrCookies[k] = v;
        if (k == 'qrsig') _qrSig = v;
      }
    }
    if (_qrSig.isEmpty || resp.data == null || resp.data!.isEmpty) {
      throw PlatformException('获取 QQ 登录二维码失败');
    }
    return QrLoginSession(
      key: _qrSig,
      qrContent: 'qq_qr_image',
      qrImageBytes: Uint8List.fromList(resp.data!),
    );
  }

  @override
  Future<QrPollResult> pollQrLogin(QrLoginSession session) async {
    final ptqrtoken = _hash33(session.key).toString();
    final cookieHeader =
        _qrCookies.entries.map((e) => '${e.key}=${e.value}').join('; ');
    final resp = await _dio.get<String>(
      'https://ssl.ptlogin2.qq.com/ptqrlogin',
      queryParameters: {
        'u1': 'https://graph.qq.com/oauth2.0/login_jump',
        'ptqrtoken': ptqrtoken,
        'ptredirect': '0',
        'h': '1',
        't': '1',
        'g': '1',
        'from_ui': '1',
        'ptlang': '2052',
        'action': '0-0-${DateTime.now().millisecondsSinceEpoch}',
        'js_ver': '22080914',
        'js_type': '1',
        'pt_uistyle': '40',
        'aid': '716027609',
        'daid': '383',
        'pt_3rd_aid': '100497308',
      },
      options: Options(
        headers: {
          if (cookieHeader.isNotEmpty) 'Cookie': cookieHeader,
          'Referer': 'https://xui.ptlogin2.qq.com/',
        },
        responseType: ResponseType.plain,
      ),
    );
    final body = resp.data ?? '';
    final m = RegExp(r"ptuiCB\(([^)]+)\)").firstMatch(body);
    if (m == null) {
      return const QrPollResult(status: QrLoginStatus.waiting, message: '等待扫码…');
    }
    final args = m
        .group(1)!
        .split("','")
        .map((s) => s.replaceAll("'", '').trim())
        .toList();
    final code = args.isNotEmpty ? args[0] : '';
    if (code == '66') {
      return const QrPollResult(status: QrLoginStatus.waiting, message: '请使用手机 QQ 扫码登录');
    } else if (code == '67') {
      return const QrPollResult(status: QrLoginStatus.scanned, message: '已扫码，请在手机上确认登录');
    } else if (code == '65') {
      return const QrPollResult(status: QrLoginStatus.expired, message: '二维码已过期，请刷新');
    } else if (code == '0') {
      final jumpUrl = args.length > 2 ? args[2] : '';
      if (jumpUrl.isEmpty) {
        return const QrPollResult(
          status: QrLoginStatus.failed,
          message: 'QQ 登录跳转地址为空，请刷新重试',
        );
      }

      // 1. Follow check_sig (no redirects) to collect p_skey / skey / uin
      final jResp = await _dio.get<dynamic>(
        jumpUrl,
        options: Options(
          followRedirects: false,
          validateStatus: (_) => true,
          headers: {'Referer': 'https://xui.ptlogin2.qq.com/'},
        ),
      );
      for (final line in jResp.headers.map['set-cookie'] ?? const <String>[]) {
        final first = line.split(';').first;
        final idx = first.indexOf('=');
        if (idx > 0) {
          final k = first.substring(0, idx).trim();
          final v = first.substring(idx + 1).trim();
          if (v.isNotEmpty) _qrCookies[k] = v;
        }
      }
      final pSkey = _qrCookies['p_skey'] ?? '';
      if (pSkey.isEmpty) {
        return const QrPollResult(
          status: QrLoginStatus.failed,
          message: '未获取到 QQ 授权凭证 (p_skey)，请重试或改用 Cookie 登录',
        );
      }

      // 2. OAuth2 authorize -> capture redirect code
      final authCookie =
          _qrCookies.entries.map((e) => '${e.key}=${e.value}').join('; ');
      final uiBytes = List<int>.generate(16, (_) => _random.nextInt(256));
      uiBytes[6] = (uiBytes[6] & 0x0f) | 0x40;
      uiBytes[8] = (uiBytes[8] & 0x3f) | 0x80;
      final uiHex = uiBytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
      final uiUuid = '${uiHex.substring(0, 8)}-${uiHex.substring(8, 12)}-'
          '${uiHex.substring(12, 16)}-${uiHex.substring(16, 20)}-${uiHex.substring(20, 32)}';

      final authResp = await _dio.post<dynamic>(
        'https://graph.qq.com/oauth2.0/authorize',
        data: {
          'response_type': 'code',
          'client_id': '100497308',
          'redirect_uri':
              'https://y.qq.com/portal/wx_redirect.html?login_type=1&surl=https://y.qq.com/',
          'scope': 'get_user_info,get_app_friends',
          'state': 'state',
          'switch': '',
          'from_ptlogin': '1',
          'src': '1',
          'update_auth': '1',
          'openapi': '1010_1030',
          'g_tk': _hash33(pSkey, 5381).toString(),
          'auth_time': DateTime.now().millisecondsSinceEpoch.toString(),
          'ui': uiUuid,
        },
        options: Options(
          contentType: Headers.formUrlEncodedContentType,
          followRedirects: false,
          validateStatus: (_) => true,
          headers: {
            'Cookie': authCookie,
            'Referer': 'https://graph.qq.com/',
          },
        ),
      );
      final location = authResp.headers.value('location') ?? '';
      final codeMatch = RegExp(r'code=([^&]+)').firstMatch(location);
      final authCode = codeMatch?.group(1) ?? '';
      if (authCode.isEmpty) {
        return const QrPollResult(
          status: QrLoginStatus.failed,
          message: 'QQ 授权码获取失败，请重试或改用 Cookie 登录',
        );
      }

      // 3. Exchange OAuth code for QQ Music credential (musicid + musickey)
      final loginResp = await _dio.post<dynamic>(
        _musicuUrl,
        data: jsonEncode({
          'comm': {
            ..._commParams(),
            'tmeLoginType': 2,
          },
          'QQConnectLogin.LoginServer.QQLogin': {
            'module': 'QQConnectLogin.LoginServer',
            'method': 'QQLogin',
            'param': {'code': authCode},
          },
        }),
        options: Options(contentType: 'application/json; charset=utf-8'),
      );
      final loginJson = loginResp.data is String
          ? jsonDecode(loginResp.data as String)
          : loginResp.data;
      final loginData =
          loginJson?['QQConnectLogin.LoginServer.QQLogin']?['data']
              as Map<String, dynamic>?;
      final musicId =
          (loginData?['str_musicid'] ?? loginData?['musicid'] ?? '').toString().trim();
      final musicKey = (loginData?['musickey'] ?? '').toString().trim();
      if (musicId.isEmpty || musicKey.isEmpty) {
        return const QrPollResult(
          status: QrLoginStatus.failed,
          message: 'QQ 音乐凭证交换失败，请重试或改用 Cookie 登录',
        );
      }

      _uin = musicId;
      _musicKey = musicKey;
      _cookie =
          'uin=$musicId; musicid=$musicId; qqmusic_key=$musicKey; qm_keyst=$musicKey; musickey=$musicKey;';
      await refreshAccount();
      return const QrPollResult(status: QrLoginStatus.confirmed, message: '登录成功');
    }
    final msg = args.length > 4 ? args[4] : '扫码状态异常 ($code)';
    return QrPollResult(status: QrLoginStatus.failed, message: msg);
  }

  @override
  Future<PlatformAccount> loginWithCookie(String cookieInput) async {
    final raw = cookieInput.trim();
    if (raw.isEmpty) throw PlatformException('Cookie 不能为空');
    _syncCookieFields(raw);
    if (_uin.isEmpty) {
      throw PlatformException('Cookie 中缺少 uin 字段，请完整复制 y.qq.com 的 Cookie');
    }
    final acc = await refreshAccount();
    if (acc == null) {
      throw PlatformException('QQ Cookie 无效或已过期');
    }
    return acc;
  }

  @override
  Future<void> logout() async {
    _cookie = '';
    _uin = '';
    _musicKey = '';
    _account = null;
  }

  Track _parseSong(Map<String, dynamic> raw) {
    final mid = (raw['mid'] ?? raw['songmid'] ?? '').toString().trim();
    final title = (raw['title'] ?? raw['songname'] ?? raw['name'] ?? '未知歌曲')
        .toString()
        .trim();
    final singers = (raw['singer'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map((s) => s['name']?.toString().trim() ?? '')
        .where((s) => s.isNotEmpty)
        .toList();
    final albumObj = raw['album'] as Map<String, dynamic>?;
    final albumName =
        (albumObj?['title'] ?? albumObj?['name'] ?? raw['albumname'] ?? '')
            .toString()
            .trim();
    final albumMid =
        (albumObj?['mid'] ?? raw['albummid'] ?? '').toString().trim();
    final pay = raw['pay'] as Map<String, dynamic>?;
    int payInt(String k) => (pay?[k] as num?)?.toInt() ?? 0;
    final isVip = payInt('pay_play') != 0 ||
        payInt('payplay') != 0 ||
        payInt('pay_down') != 0 ||
        payInt('paydown') != 0 ||
        payInt('pay_month') != 0 ||
        payInt('paymonth') != 0;
    final intervalSec = (raw['interval'] as num?)?.toInt() ?? 0;

    return Track(
      platformId: id,
      songId: mid,
      title: title,
      artists: singers,
      album: albumName,
      coverUrl: albumMid.isNotEmpty
          ? 'https://y.gtimg.cn/music/photo_new/T002R500x500M000$albumMid.jpg'
          : null,
      durationMs: intervalSec * 1000,
      isVip: isVip,
      extra: {
        'freeDownload':
            (pay?['pay_down'] ?? pay?['paydown'])?.toString() == '0',
      },
    );
  }

  @override
  Future<List<Track>> searchTracks(String keyword, {int page = 1, int pageSize = 30}) async {
    final q = keyword.trim();
    if (q.isEmpty) return const [];
    final data = await _postMusicu(
      'music.search.SearchCgiService',
      'DoSearchForQQMusicMobile',
      {
        'searchid': _randomSearchId(),
        'query': q,
        'search_type': 0,
        'num_per_page': pageSize,
        'page_num': page < 1 ? 1 : page,
        'highlight': 1,
        'grp': 1,
      },
    );
    final list = (data['music.search.SearchCgiService.DoSearchForQQMusicMobile']
                ?['data']?['body']?['item_song'] as List<dynamic>?) ??
        const [];
    return list
        .whereType<Map<String, dynamic>>()
        .map(_parseSong)
        .where((t) => t.songId.isNotEmpty)
        .toList();
  }

  @override
  Future<List<PlaylistSummary>> getUserPlaylists() async {
    if (_uin.isEmpty) throw PlatformException('请先登录 QQ 音乐账号');
    final results = <PlaylistSummary>[];
    final seen = <String>{};
    try {
      final resp = await _dio.get<dynamic>(
        'https://c.y.qq.com/rsc/fcgi-bin/fcg_user_created_diss',
        queryParameters: {
          'hostuin': _uin,
          'sin': '0',
          'size': '100',
          'r': _random.nextDouble().toString(),
          'g_tk': _hash33(_musicKey).toString(),
          'loginUin': _uin,
          'hostUin': '0',
          'format': 'json',
          'inCharset': 'utf8',
          'outCharset': 'utf-8',
          'platform': 'yqq.json',
          'needNewCode': '0',
        },
        options: Options(headers: {'Cookie': _cookie, 'Referer': 'https://y.qq.com/'}),
      );
      final data = resp.data is String ? jsonDecode(resp.data as String) : resp.data;
      final list = data?['data']?['disslist'] as List<dynamic>? ?? const [];
      for (final pl in list.whereType<Map<String, dynamic>>()) {
        final tid = (pl['tid'] ?? pl['dissid'] ?? '').toString().trim();
        if (tid.isEmpty || tid == '0' || !seen.add(tid)) continue;
        results.add(PlaylistSummary(
          platformId: id,
          playlistId: tid,
          title: pl['diss_name']?.toString() ?? '未命名歌单',
          coverUrl: pl['diss_cover']?.toString(),
          trackCount: (pl['song_cnt'] as num?)?.toInt() ?? 0,
          creatorName: _account?.nickname ?? '',
        ));
      }
    } catch (_) {}

    if (results.isEmpty) {
      throw PlatformException('未能拉取 QQ 音乐歌单，请检查 Cookie 中的 uin 与 qqmusic_key 是否有效');
    }
    return results;
  }

  @override
  Future<PlaylistDetail> getPlaylistDetail(String playlistId) async {
    final resp = await _dio.get<dynamic>(
      'https://c.y.qq.com/qzone/fcg-bin/fcg_ucc_getcdinfo_byids_cp.fcg',
      queryParameters: {
        'disstid': playlistId.trim(),
        'type': '1',
        'json': '1',
        'utf8': '1',
        'onlysong': '0',
        'format': 'json',
      },
      options: Options(headers: {
        'Referer': 'https://y.qq.com/n/ryqq/playlist/$playlistId',
        if (_cookie.isNotEmpty) 'Cookie': _cookie,
      }),
    );
    final data = resp.data is String ? jsonDecode(resp.data as String) : resp.data;
    final cdlist = data?['cdlist'] as List<dynamic>? ?? const [];
    final cd = cdlist.isNotEmpty && cdlist.first is Map<String, dynamic>
        ? cdlist.first as Map<String, dynamic>
        : const <String, dynamic>{};
    if (cd.isEmpty) throw PlatformException('QQ 音乐歌单不存在或无权访问');
    final total = int.tryParse((cd['total_song_num'] ?? cd['songnum'] ?? '').toString());
    final songList =
        (cd['songlist'] ?? cd['list'] ?? data?['songlist']) as List<dynamic>? ??
            const [];
    final tracks = songList
        .whereType<Map<String, dynamic>>()
        .map(_parseSong)
        .where((t) => t.songId.isNotEmpty)
        .toList();

    return PlaylistDetail(
      summary: PlaylistSummary(
        platformId: id,
        playlistId: playlistId,
        title: cd['dissname']?.toString() ?? 'QQ 音乐歌单 $playlistId',
        coverUrl: cd['logo']?.toString(),
        trackCount: total ?? tracks.length,
        creatorName: cd['nickname']?.toString() ?? '',
      ),
      tracks: tracks,
      isComplete: total != null && tracks.length >= total,
    );
  }

  @override
  Future<PlaylistDetail> resolveInput(String input) async {
    final trimmed = input.trim();
    if (trimmed.isEmpty) throw PlatformException('请输入 QQ 音乐歌单链接或 ID');
    final idMatch = RegExp(r'(?:playlist/|id=)(\d+)').firstMatch(trimmed) ??
        RegExp(r'^(\d+)$').firstMatch(trimmed);
    if (idMatch != null) {
      return getPlaylistDetail(idMatch.group(1)!);
    }
    throw PlatformException('未识别的 QQ 音乐歌单链接或 ID');
  }

  @override
  bool get canResolveDownloads => _uin.isNotEmpty && _musicKey.isNotEmpty;

  @override
  Future<ResolvedMediaStream> resolveDownloadStream(
    Track track,
    AudioQuality requested,
  ) async {
    if (canResolveDownloads && track.extra['freeDownload'] == true) {
      final stream = await _resolveVkey(track, requested, requireFull: true);
      if (stream != null) return stream;
    }
    throw DownloadSourceUnavailable('QQ 音乐当前账号未获得该歌曲的完整下载地址');
  }

  @override
  Future<ResolvedMediaStream> refreshPlaybackSource(Track track) async {
    final stream = await _resolveVkey(track, AudioQuality.standard, requireFull: true);
    if (stream != null) return stream;
    throw PlatformException('QQ 音乐当前没有向此会话返回可用的播放源');
  }

  Future<ResolvedMediaStream?> _resolveVkey(
    Track track,
    AudioQuality requestedQuality, {
    bool requireFull = false,
  }) async {
    if (!canResolveDownloads) return null;
    final songId = track.songId;
    final qualities = <({String prefix, String ext, AudioQuality q})>[
      if (requestedQuality.priority >= AudioQuality.lossless.priority)
        (prefix: 'F000', ext: '.flac', q: AudioQuality.lossless),
      if (requestedQuality.priority >= AudioQuality.high.priority) ...[
        (prefix: 'M800', ext: '.mp3', q: AudioQuality.high),
        (prefix: 'O800', ext: '.ogg', q: AudioQuality.high),
      ],
      (prefix: 'M500', ext: '.mp3', q: AudioQuality.standard),
      (prefix: 'C400', ext: '.m4a', q: AudioQuality.standard),
    ];
    try {
      final filenames = qualities
          .map((q) => '${q.prefix}$songId$songId${q.ext}')
          .toList();
      final res = await _postMusicu('music.vkey.GetVkey', 'UrlGetVkey', {
        'filename': filenames,
        'guid': _randomGuid(),
        'songmid': List.filled(filenames.length, songId),
        'songtype': List.filled(filenames.length, 0),
      }, ct: '19');
      final list =
          res['music.vkey.GetVkey.UrlGetVkey']?['data']?['midurlinfo']
              as List<dynamic>? ??
          const [];
      for (var i = 0; i < list.length && i < qualities.length; i++) {
        final info = list[i];
        if (info is! Map<String, dynamic>) continue;
        if (requireFull && (info['freeTrialInfo'] != null || info['isTrial'] == true)) continue;
        final purl = (info['purl'] ?? info['wifiurl'] ?? '').toString().trim();
        if (purl.isNotEmpty) {
          final fullUrl = purl.startsWith('http') ? purl : '$_musicDomain$purl';
          return ResolvedMediaStream(
            url: fullUrl,
            extension: qualities[i].ext,
            actualQuality: qualities[i].q,
          );
        }
      }
    } catch (_) {}

    return null;
  }

  @override
  Future<ResolvedMediaStream> resolveTrackStream(
    Track track,
    AudioQuality requestedQuality,
  ) async {
    final songId = track.songId;

    final official = await _resolveVkey(track, requestedQuality);
    if (official != null) return official;

    // 2. Fallback public resolvers (strict 4s timeout so VIP failures never hang)
    final fastOpts = Options(
      sendTimeout: const Duration(seconds: 3),
      receiveTimeout: const Duration(seconds: 4),
    );
    final vkeysQuality = requestedQuality.priority >= AudioQuality.lossless.priority
        ? '10'
        : (requestedQuality == AudioQuality.high ? '8' : '4');
    try {
      final resp = await _dio.get<dynamic>(
        'https://api.vkeys.cn/music/tencent/song/link',
        queryParameters: {'mid': songId, 'quality': vkeysQuality},
        options: fastOpts,
      );
      final data = resp.data is String ? jsonDecode(resp.data as String) : resp.data;
      final url = data?['data']?['url']?.toString().trim() ?? '';
      if (url.startsWith('http')) {
        final ext = url.contains('.flac')
            ? '.flac'
            : (url.contains('.m4a') ? '.m4a' : '.mp3');
        return ResolvedMediaStream(
          url: url,
          extension: ext,
          actualQuality: ext == '.flac' ? AudioQuality.lossless : AudioQuality.high,
        );
      }
    } catch (_) {}

    try {
      final resp = await _dio.get<dynamic>(
        'https://api.chksz.com/api/qq_music',
        queryParameters: {
          'mid': songId,
          'size': requestedQuality.priority >= AudioQuality.lossless.priority
              ? 'flac'
              : '320',
        },
        options: Options(
          sendTimeout: const Duration(seconds: 3),
          receiveTimeout: const Duration(seconds: 4),
          headers: {'Referer': 'https://cp.chksz.top/'},
        ),
      );
      final data = resp.data is String ? jsonDecode(resp.data as String) : resp.data;
      final url = data?['url']?.toString().trim() ?? '';
      if (url.startsWith('http')) {
        final ext = url.contains('.flac')
            ? '.flac'
            : (url.contains('.m4a') ? '.m4a' : '.mp3');
        return ResolvedMediaStream(
          url: url,
          extension: ext,
          actualQuality: ext == '.flac' ? AudioQuality.lossless : AudioQuality.high,
        );
      }
    } catch (_) {}

    throw PlatformException(
      track.isVip
          ? '没有 VIP 权限：该 QQ 音乐曲目需要绿钻 VIP 或已登录会员账号'
          : '未能获取该 QQ 音乐曲目的可用音频流',
    );
  }

  @override
  Future<String?> fetchLyrics(Track track) async {
    String? mergeOrigAndTrans(String origB64, String transB64) {
      if (origB64.isEmpty) return null;
      final orig = utf8.decode(base64Decode(origB64), allowMalformed: true).trim();
      if (orig.isEmpty) return null;
      if (transB64.isEmpty) return orig;
      try {
        final rawTrans =
            utf8.decode(base64Decode(transB64), allowMalformed: true).trim();
        if (rawTrans.isEmpty) return orig;
        final lrcLineReg = RegExp(r'^(\[\d{2}:\d{2}[.:]\d{2,3}\])(.*)$');
        final cleanedLines = <String>[];
        for (final line in rawTrans.split('\n')) {
          final trimmed = line.trim();
          if (trimmed.isEmpty) continue;
          final m = lrcLineReg.firstMatch(trimmed);
          if (m != null) {
            final text = m.group(2)!.trim();
            if (text.isEmpty || text == '//') continue;
          }
          cleanedLines.add(trimmed);
        }
        final trans = cleanedLines.join('\n').trim();
        if (trans.isNotEmpty) return '$orig\n$trans';
      } catch (_) {}
      return orig;
    }

    try {
      final musicuData = await _postMusicu(
        'music.musichallSong.PlayLyricInfo',
        'GetPlayLyricInfo',
        {
          'songMID': track.songId,
          'trans': 1,
          'roma': 1,
          'qrc': 0,
          'crypt': 0,
          'lrc_t': 0,
          'cv': 2111,
          'ct': 19,
        },
      );
      final info = musicuData['music.musichallSong.PlayLyricInfo.GetPlayLyricInfo']
          ?['data'] as Map<String, dynamic>?;
      final b64 = info?['lyric']?.toString().trim() ?? '';
      final transB64 = info?['trans']?.toString().trim() ?? '';
      final merged = mergeOrigAndTrans(b64, transB64);
      if (merged != null && merged.isNotEmpty) return merged;
    } catch (_) {}

    try {
      final resp = await _dio.get<dynamic>(
        'https://c.y.qq.com/lyric/fcgi-bin/fcg_query_lyric_new.fcg',
        queryParameters: {
          'songmid': track.songId,
          'g_tk': '5381',
          'loginUin': '0',
          'hostUin': '0',
          'format': 'json',
          'inCharset': 'utf8',
          'outCharset': 'utf-8',
          'platform': 'yqq',
        },
        options: Options(headers: {'Referer': 'https://y.qq.com/portal/player.html'}),
      );
      final data = resp.data is String ? jsonDecode(resp.data as String) : resp.data;
      final b64 = data?['lyric']?.toString().trim() ?? '';
      final transB64 = data?['trans']?.toString().trim() ?? '';
      return mergeOrigAndTrans(b64, transB64);
    } catch (_) {
      return null;
    }
  }
}
