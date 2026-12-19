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

class BodianPlatform extends MusicPlatformAdapter {
  BodianPlatform({Dio? dio})
      : _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 10),
              receiveTimeout: const Duration(seconds: 20),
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

  final Dio _dio;
  final Random _random = Random();

  String _uid = '-1';
  String _token = '';
  String _devId = '';
  PlatformAccount? _account;

  @override
  String get id => 'bodian';

  @override
  String get displayName => '波点音乐';

  @override
  String get shortName => '波点';

  @override
  IconData get icon => Icons.radio_button_checked_rounded;

  @override
  Color get accentColor => const Color(0xFF7C4DFF);

  @override
  String get loginHint =>
      '支持使用波点音乐 App 扫码登录，或粘贴 uid=xxx; token=xxx 凭证；未登录也可直接搜索与解析歌单。';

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

  String _ensureDevId() {
    if (_devId.isNotEmpty) return _devId;
    final bytes = List<int>.generate(16, (_) => _random.nextInt(256));
    _devId = md5.convert(bytes).toString();
    return _devId;
  }

  Map<String, String> _bdHeaders() => {
        'user-agent': 'Dart/3.3 (dart:io)',
        'plat': 'win',
        'accept-encoding': 'gzip',
        'api-ver': 'application/json',
        'channel': 'W1',
        'brand': 'Windows 11 Pro for Workstations',
        'net': 'wifi',
        'content-type': 'application/json',
        'ver': '1.1.5',
        'svrver': '13',
        'devid': _ensureDevId(),
        'qimei36': _ensureDevId(),
      };

  String _signQuery(String path, Map<String, String> params, [String bodyText = '']) {
    final encoded = params.entries
        .map((e) => '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value)}')
        .join('&');
    final alnum = encoded.split('').where((c) => RegExp(r'[A-Za-z0-9]').hasMatch(c)).toList()
      ..sort();
    var seed = 'kuwotest${alnum.join()}';
    if (bodyText.isNotEmpty) {
      seed += md5.convert(utf8.encode('${bodyText}kuwotest')).toString();
    }
    return md5.convert(utf8.encode('$seed$path')).toString();
  }

  @override
  Future<void> restoreSession(Map<String, dynamic>? saved) async {
    _uid = '-1';
    _token = '';
    _account = null;
    if (saved == null) {
      _ensureDevId();
      return;
    }
    _devId = (saved['devId'] as String?) ?? '';
    _ensureDevId();
    _uid = (saved['uid'] as String?) ?? '-1';
    _token = (saved['token'] as String?) ?? '';
    if (saved['account'] is Map<String, dynamic>) {
      _account = PlatformAccount.fromJson(saved['account'] as Map<String, dynamic>);
    }
  }

  @override
  Map<String, dynamic>? exportSession() {
    if (_token.isEmpty && _account == null) {
      return {'devId': _ensureDevId()};
    }
    return {
      'devId': _ensureDevId(),
      'uid': _uid,
      'token': _token,
      'account': _account?.toJson(),
    };
  }

  @override
  Future<PlatformAccount?> refreshAccount() async {
    if (_token.isEmpty || _uid == '-1') {
      _account = null;
      return null;
    }
    _account = PlatformAccount(
      platformId: id,
      userId: _uid,
      nickname: '波点用户 $_uid',
      vipLabel: '已配置凭证',
      loggedInAt: DateTime.now(),
    );
    return _account;
  }

  Future<Map<String, dynamic>> _callApi(
    String path, {
    Map<String, String> params = const {},
    Map<String, dynamic>? body,
    String method = 'GET',
    bool signed = false,
    bool anonymous = false,
  }) async {
    final uid = anonymous ? '-1' : (_uid.isNotEmpty ? _uid : '-1');
    final token = anonymous ? '' : _token;
    final query = <String, String>{
      ...params,
      'uid': uid,
      'token': token,
    };
    final bodyText = body == null ? '' : jsonEncode(body);
    if (signed) {
      query['timestamp'] = DateTime.now().millisecondsSinceEpoch.toString();
      query['sign'] = _signQuery(path, query, bodyText);
    }
    final headers = <String, String>{
      ..._bdHeaders(),
      'ver': '1.1.7',
      if (!anonymous && _token.isNotEmpty) ...{
        'uid': uid,
        'token': token,
      },
    };
    final url = 'https://bd-api.kuwo.cn$path';
    final resp = method == 'POST'
        ? await _dio.post<dynamic>(
            url,
            queryParameters: query,
            data: bodyText.isNotEmpty ? bodyText : null,
            options: Options(headers: headers),
          )
        : await _dio.get<dynamic>(
            url,
            queryParameters: query,
            data: bodyText.isNotEmpty ? bodyText : null,
            options: Options(headers: headers),
          );
    final decoded = resp.data is String ? jsonDecode(resp.data as String) : resp.data;
    if (decoded is! Map<String, dynamic>) {
      throw PlatformException('波点音乐接口返回格式异常');
    }
    return decoded;
  }

  @override
  Future<QrLoginSession> startQrLogin() async {
    final resp = await _callApi(
      '/api/ucenter/login/qrCode',
      anonymous: true,
      signed: true,
    );
    final code = (resp['code'] as num?)?.toInt() ?? 0;
    final qrCode = resp['data']?['qrCode']?.toString().trim() ?? '';
    if (code != 200 || qrCode.isEmpty) {
      throw PlatformException('获取波点音乐登录二维码失败');
    }
    final scanUrl = Uri.https('bodian-oia.kuwo.cn', '/bodian/download.html', {
      'pageName': 'login_pc',
      'pt': '3',
      'id': qrCode,
    }).toString();
    return QrLoginSession(key: qrCode, qrContent: scanUrl);
  }

  @override
  Future<QrPollResult> pollQrLogin(QrLoginSession session) async {
    final statusResp = await _callApi(
      '/api/ucenter/login/qrCodeStatus',
      params: {'qrCode': session.key},
      anonymous: true,
      signed: true,
    );
    final statusCode = (statusResp['code'] as num?)?.toInt() ?? 0;
    if (statusCode != 200) {
      return QrPollResult(
        status: QrLoginStatus.failed,
        message: '波点二维码状态校验失败 ($statusCode)',
      );
    }
    final qrStatus = (statusResp['data']?['status'] as num?)?.toInt() ?? 0;
    if (qrStatus == 1) {
      return const QrPollResult(status: QrLoginStatus.waiting, message: '等待扫码…');
    }
    if (qrStatus == 2) {
      return const QrPollResult(status: QrLoginStatus.expired, message: '二维码已过期，请刷新');
    }
    if (qrStatus != 3) {
      return QrPollResult(
        status: QrLoginStatus.failed,
        message: '未知扫码状态 ($qrStatus)',
      );
    }

    final loginResp = await _callApi(
      '/api/ucenter/users/login',
      method: 'POST',
      body: {'authType': 10, 'qrCode': session.key},
      anonymous: true,
      signed: true,
    );
    final loginCode = (loginResp['code'] as num?)?.toInt() ?? 0;
    if (loginCode == 11027) {
      return const QrPollResult(
        status: QrLoginStatus.scanned,
        message: '已扫码，请在手机上确认登录',
      );
    }
    if (loginCode != 200) {
      return QrPollResult(
        status: QrLoginStatus.failed,
        message: '波点登录确认失败 ($loginCode)',
      );
    }
    final loginData = loginResp['data'] as Map<String, dynamic>?;
    final user = (loginData?['userInfo'] ?? loginData?['user']) as Map<String, dynamic>?;
    final uid = (loginData?['uid'] ?? loginData?['id'] ?? user?['uid'] ?? user?['id'] ?? '')
        .toString()
        .trim();
    final token = (loginData?['token'] ?? '').toString().trim();
    if (uid.isEmpty || token.isEmpty) {
      return const QrPollResult(
        status: QrLoginStatus.failed,
        message: '波点登录成功但未返回有效凭证',
      );
    }
    _uid = uid;
    _token = token;
    final nickname = (user?['nickname'] ?? '').toString().trim();
    final avatar = (user?['headImg'] ?? user?['avatarUrl'] ?? '').toString().trim();
    final isVip = user?['isVip'] == true || (user?['vip'] as num?)?.toInt() == 1;
    _account = PlatformAccount(
      platformId: id,
      userId: uid,
      nickname: nickname.isNotEmpty ? nickname : '波点用户 $uid',
      avatarUrl: avatar.isNotEmpty ? avatar : null,
      isVip: isVip,
      vipLabel: isVip ? '波点 VIP' : '已登录',
      loggedInAt: DateTime.now(),
    );
    return const QrPollResult(status: QrLoginStatus.confirmed, message: '登录成功');
  }

  @override
  Future<PlatformAccount> loginWithCookie(String cookieInput) async {
    final raw = cookieInput.trim();
    if (raw.isEmpty) throw PlatformException('请输入 uid 与 token');
    final uidMatch = RegExp(r'uid=([^;\s]+)').firstMatch(raw);
    final tokMatch = RegExp(r'token=([^;\s]+)').firstMatch(raw);
    _uid = uidMatch?.group(1) ?? '-1';
    _token = tokMatch?.group(1) ?? raw;
    if (_token.isEmpty) throw PlatformException('缺少 token 字段');
    final acc = await refreshAccount();
    return acc!;
  }

  @override
  Future<void> logout() async {
    _uid = '-1';
    _token = '';
    _account = null;
  }

  Track _parseTrack(Map<String, dynamic> raw) {
    final songId = (raw['id'] ?? raw['musicId'] ?? '').toString().trim();
    final title = (raw['name'] ?? raw['songName'] ?? '未知歌曲').toString().trim();
    final artistStr = (raw['artist'] ?? '').toString().trim();
    final artists = artistStr
        .split(RegExp(r'[&/,]'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    final album = (raw['album'] ?? '').toString().trim();
    final durationSec = (raw['duration'] as num?)?.toInt() ?? 0;
    final cover = (raw['albumPic'] ?? raw['pic'] ?? '').toString().trim();
    final payInfo = raw['payInfo'];
    final isVip = raw['isVip'] == true ||
        raw['pay']?.toString() == '16515072' ||
        (payInfo is Map && payInfo['play']?.toString() == '1100') ||
        (raw['vip'] as num?)?.toInt() == 1;

    return Track(
      platformId: id,
      songId: songId,
      title: title,
      artists: artists,
      album: album,
      coverUrl: cover.isNotEmpty ? cover : null,
      durationMs: durationSec * 1000,
      isVip: isVip,
    );
  }

  @override
  Future<List<Track>> searchTracks(String keyword, {int page = 1, int pageSize = 30}) async {
    final q = keyword.trim();
    if (q.isEmpty) return const [];
    final resp = await _dio.get<dynamic>(
      'https://bd-api.kuwo.cn/api/search/music/list',
      queryParameters: {
        'pn': '${page < 1 ? 0 : page - 1}',
        'rn': '$pageSize',
        'keyword': q,
        'correct': '1',
        'uid': _uid,
        'token': _token,
      },
      options: Options(headers: _bdHeaders()),
    );
    final data = resp.data is String ? jsonDecode(resp.data as String) : resp.data;
    final list = data?['data']?['resultList'] as List<dynamic>? ?? const [];
    return list
        .whereType<Map<String, dynamic>>()
        .map(_parseTrack)
        .where((t) => t.songId.isNotEmpty)
        .toList();
  }

  @override
  Future<List<PlaylistSummary>> getUserPlaylists() async {
    if (_uid.isEmpty || _uid == '-1' || _token.isEmpty) {
      throw PlatformException('请先登录波点音乐账号');
    }
    final results = <PlaylistSummary>[];
    final seen = <String>{};
    void addRawPlaylist(Map<String, dynamic> pl) {
      final pid = (pl['id'] ?? pl['playlistId'] ?? '').toString().trim();
      if (pid.isEmpty || !seen.add(pid)) return;
      final pic = (pl['pic'] ?? pl['img'] ?? pl['cover'] ?? '').toString().trim();
      results.add(PlaylistSummary(
        platformId: id,
        playlistId: pid,
        title: (pl['name'] ?? pl['title'] ?? '未命名歌单').toString().trim(),
        coverUrl: pic.isNotEmpty ? pic : null,
        trackCount: (pl['musicCount'] ?? pl['total'] ?? pl['songNum'] ?? 0) is num
            ? ((pl['musicCount'] ?? pl['total'] ?? pl['songNum']) as num).toInt()
            : 0,
        creatorName: _account?.nickname ?? '',
      ));
    }

    final userParams = {'userId': _uid, 'fromUid': _uid};
    try {
      final fond = await _callApi('/api/service/playlist/fond', params: userParams);
      if (fond['data'] is Map<String, dynamic>) {
        addRawPlaylist(fond['data'] as Map<String, dynamic>);
      }
    } catch (_) {}
    try {
      final owned = await _callApi('/api/service/playlist/userCreate', params: userParams);
      final list = (owned['data'] is List ? owned['data'] : owned['data']?['list'])
              as List<dynamic>? ??
          const [];
      for (final item in list.whereType<Map<String, dynamic>>()) {
        addRawPlaylist(item);
      }
    } catch (_) {}
    try {
      final collected = await _callApi(
        '/api/service/collect/4/list',
        params: {...userParams, 'offset': '0', 'limit': '50'},
      );
      final list = collected['data']?['playLists'] as List<dynamic>? ?? const [];
      for (final item in list.whereType<Map<String, dynamic>>()) {
        if ((item['sourceType'] as num?)?.toInt() != 6) {
          addRawPlaylist(item);
        }
      }
    } catch (_) {}

    if (results.isEmpty) {
      throw PlatformException('未能拉取波点音乐歌单，请检查登录状态');
    }
    return results;
  }

  @override
  Future<PlaylistDetail> getPlaylistDetail(
    String playlistId, {
    String sourceId = '5',
  }) async {
    final pid = playlistId.trim();
    final tracks = <Track>[];
    final seen = <String>{};
    var page = 1;
    int? expected;
    var finished = false;
    while (true) {
      final resp = await _dio.get<dynamic>(
        'https://bd-api.kuwo.cn/api/service/playlist/$pid/musicList',
        queryParameters: {
          'source': sourceId,
          'pn': '$page',
          'rn': '100',
          'uid': _uid,
          'token': _token,
        },
        options: Options(headers: _bdHeaders()),
      );
      final data = resp.data is String ? jsonDecode(resp.data as String) : resp.data;
      final list = data?['data']?['list'] as List<dynamic>? ?? const [];
      if (list.isEmpty) break;
      for (final item in list.whereType<Map<String, dynamic>>()) {
        final t = _parseTrack(item);
        if (t.songId.isNotEmpty && seen.add(t.songId)) {
          tracks.add(t);
        }
      }
      expected ??= int.tryParse(data?['data']?['total']?.toString() ?? '');
      if (expected != null && tracks.length >= expected) {
        finished = true;
        break;
      }
      if (list.length < 100) break;
      page++;
    }
    if (tracks.isEmpty) {
      throw PlatformException('未能获取波点音乐歌单曲目，请检查歌单链接或 ID');
    }
    return PlaylistDetail(
      summary: PlaylistSummary(
        platformId: id,
        playlistId: pid,
        title: '波点歌单 $pid',
        trackCount: tracks.length,
      ),
      tracks: tracks,
      isComplete: finished,
    );
  }

  @override
  Future<PlaylistDetail> resolveInput(String input) async {
    final trimmed = input.trim();
    if (trimmed.isEmpty) throw PlatformException('请输入波点音乐歌单链接或 ID');
    final uri = Uri.tryParse(trimmed);
    final sourceId = uri?.queryParameters['source'] ??
        uri?.queryParameters['sourceType'] ??
        '5';
    final pid = uri?.queryParameters['playlistId'] ??
        uri?.queryParameters['playListId'] ??
        uri?.queryParameters['pid'] ??
        uri?.queryParameters['id'] ??
        RegExp(r'(\d+)').firstMatch(trimmed)?.group(1);
    if (pid != null && pid.isNotEmpty) {
      return getPlaylistDetail(pid, sourceId: sourceId);
    }
    throw PlatformException('未识别的波点音乐歌单链接或 ID');
  }

  @override
  Future<ResolvedMediaStream> resolveTrackStream(
    Track track,
    AudioQuality requestedQuality,
  ) async {
    final songId = track.songId;
    final wantFlac = requestedQuality.priority >= AudioQuality.lossless.priority;

    // 1. Official Bodian API when token is configured
    if (_token.isNotEmpty && _uid != '-1') {
      final (fmt, br) = wantFlac
          ? ('flac', '2000kflac')
          : (requestedQuality == AudioQuality.high
              ? ('mp3', '320kmp3')
              : ('mp3', '128kmp3'));
      try {
        final ts = DateTime.now().millisecondsSinceEpoch.toString();
        final bodyMap = {
          'devId': _ensureDevId(),
          'musicId': songId,
          'format': fmt,
          'br': br,
          'freeSign': '',
        };
        final bodyStr = jsonEncode(bodyMap);
        final params = {
          'uid': _uid,
          'token': _token,
          'timestamp': ts,
          'devId': _ensureDevId(),
          'musicId': songId,
          'format': fmt,
          'br': br,
          'freeSign': '',
        };
        params['sign'] = _signQuery('/api/play/music/v2/audioUrl', params, bodyStr);
        final resp = await _dio.get<dynamic>(
          'https://bd-api.kuwo.cn/api/play/music/v2/audioUrl',
          queryParameters: params,
          data: bodyStr,
          options: Options(headers: {
            ..._bdHeaders(),
            'uid': _uid,
            'token': _token,
          }),
        );
        final data = resp.data is String ? jsonDecode(resp.data as String) : resp.data;
        final url = (data?['data']?['audioHttpsUrl'] ?? data?['data']?['audioUrl'] ?? '')
            .toString()
            .trim();
        if (url.startsWith('http')) {
          return ResolvedMediaStream(
            url: url,
            extension: fmt == 'flac' ? '.flac' : '.mp3',
            actualQuality: fmt == 'flac'
                ? AudioQuality.lossless
                : (br.contains('320') ? AudioQuality.high : AudioQuality.standard),
          );
        }
      } catch (_) {}
    }

    // 2. Fallback nmobi / mobi (aligned with musicdl BodianMusicClient)
    final brList = wantFlac
        ? ['2000kflac', '320kmp3', '128kmp3']
        : (requestedQuality == AudioQuality.high
            ? ['320kmp3', '128kmp3']
            : ['128kmp3']);
    for (final br in brList) {
      try {
        final resp = await _dio.get<dynamic>(
          'https://nmobi.kuwo.cn/mobi.s',
          queryParameters: {
            'f': 'web',
            'source': 'kwplayercar_ar_6.0.0.9_B_jiakong_vh.apk',
            'type': 'convert_url_with_sign',
            'rid': songId,
            'br': br,
            'user': _random.nextInt(1 << 30).toString(),
            'loginUid': _random.nextInt(1 << 30).toString(),
          },
        );
        final data = resp.data is String ? jsonDecode(resp.data as String) : resp.data;
        final url = data?['data']?['url']?.toString().trim() ?? '';
        if (url.startsWith('http')) {
          final isFlac = br.contains('flac') || url.contains('.flac');
          return ResolvedMediaStream(
            url: url,
            extension: isFlac ? '.flac' : '.mp3',
            actualQuality: isFlac
                ? AudioQuality.lossless
                : (br.contains('320') ? AudioQuality.high : AudioQuality.standard),
          );
        }
      } catch (_) {}
    }

    throw PlatformException(
      track.isVip
          ? '没有 VIP 权限：该波点音乐曲目需要会员权限或有效凭证'
          : '未能获取该波点音乐曲目的可用音频流',
    );
  }

  @override
  Future<String?> fetchLyrics(Track track) async {
    final musicId = track.songId.replaceFirst(RegExp(r'^MUSIC_'), '');
    final endpoints = <String>[
      'https://www.kuwo.cn/openapi/v1/www/lyric/getlyric',
      'http://kuwo.cn/newh5/singles/songinfoandlrc',
    ];
    for (final url in endpoints) {
      try {
        final resp = await _dio.get<dynamic>(
          url,
          queryParameters: {'musicId': musicId},
          options: Options(headers: {
            'Referer': 'https://www.kuwo.cn/play_detail/$musicId',
          }),
        );
        final data =
            resp.data is String ? jsonDecode(resp.data as String) : resp.data;
        final list = data?['data']?['lrclist'] as List<dynamic>? ?? const [];
        if (list.isEmpty) continue;
        final rawItems = <({int ms, String text})>[];
        for (final item in list.whereType<Map<String, dynamic>>()) {
          final timeSec = double.tryParse(item['time']?.toString() ?? '') ?? 0;
          final line = item['lineLyric']?.toString().trim() ?? '';
          if (line.isEmpty) continue;
          rawItems.add((ms: (timeSec * 1000).round(), text: line));
        }
        if (rawItems.isEmpty) continue;
        final hasCjk = RegExp(r'[\u4e00-\u9fff]');
        final fixed = <({int ms, String text})>[];
        for (var i = 0; i < rawItems.length; i++) {
          final cur = rawItems[i];
          if (i + 1 < rawItems.length &&
              rawItems[i + 1].ms == cur.ms &&
              hasCjk.hasMatch(cur.text) &&
              !hasCjk.hasMatch(rawItems[i + 1].text) &&
              fixed.isNotEmpty &&
              !hasCjk.hasMatch(fixed.last.text)) {
            fixed.add((ms: fixed.last.ms, text: cur.text));
          } else {
            fixed.add(cur);
          }
        }
        final buf = StringBuffer();
        for (final item in fixed) {
          final mm = (item.ms ~/ 60000).toString().padLeft(2, '0');
          final ss = ((item.ms % 60000) ~/ 1000).toString().padLeft(2, '0');
          final cc = ((item.ms % 1000) ~/ 10).toString().padLeft(2, '0');
          buf.writeln('[$mm:$ss.$cc]${item.text}');
        }
        final lrc = buf.toString().trim();
        if (lrc.isNotEmpty) return lrc;
      } catch (_) {
        // Try next endpoint.
      }
    }
    return null;
  }
}
