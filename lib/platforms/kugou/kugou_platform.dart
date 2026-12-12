import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';

import '../../core/models/audio_quality.dart';
import '../../core/models/platform_account.dart';
import '../../core/models/playlist.dart';
import '../../core/models/track.dart';
import '../../core/platform/music_platform.dart';

class KugouPlatform extends MusicPlatformAdapter {
  KugouPlatform({Dio? dio, String apiBaseUrl = 'http://127.0.0.1:3000'})
      : _apiBaseUrl = apiBaseUrl,
        _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 10),
              receiveTimeout: const Duration(seconds: 25),
              validateStatus: (s) => s != null && s < 500,
            ));

  final Dio _dio;
  String _apiBaseUrl;
  final Map<String, String> _cookies = {};
  PlatformAccount? _account;

  String get apiBaseUrl => _apiBaseUrl;
  void updateApiBaseUrl(String url) {
    final trimmed = url.trim().replaceAll(RegExp(r'/+$'), '');
    if (trimmed.isNotEmpty) {
      _apiBaseUrl = trimmed;
    }
  }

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
  String get loginHint =>
      '基于 KuGouMusicApi 兼容协议（可在设置中配置服务地址），支持扫码登录或粘贴 token=...; userid=... Cookie。';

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

  @override
  Future<void> restoreSession(Map<String, dynamic>? saved) async {
    _cookies.clear();
    _account = null;
    if (saved == null) return;
    if (saved['apiBaseUrl'] is String &&
        (saved['apiBaseUrl'] as String).isNotEmpty) {
      _apiBaseUrl = saved['apiBaseUrl'] as String;
    }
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

  @override
  Map<String, dynamic>? exportSession() {
    return {
      'apiBaseUrl': _apiBaseUrl,
      'cookies': _cookies,
      'account': _account?.toJson(),
    };
  }

  void _absorbSetCookies(Headers headers) {
    for (final line in headers.map['set-cookie'] ?? const <String>[]) {
      final first = line.split(';').first;
      final idx = first.indexOf('=');
      if (idx > 0) {
        final k = first.substring(0, idx).trim();
        final v = first.substring(idx + 1).trim();
        if (v.isNotEmpty) _cookies[k] = v;
      }
    }
  }

  String get _cookieHeader =>
      _cookies.entries.map((e) => '${e.key}=${e.value}').join('; ');

  Future<Map<String, dynamic>> _api(
    String method,
    String route, {
    Map<String, dynamic>? params,
  }) async {
    try {
      final resp = await _dio.request<dynamic>(
        '$_apiBaseUrl$route',
        queryParameters: params,
        data: method == 'GET' ? null : params,
        options: Options(
          method: method,
          headers: {
            if (_cookieHeader.isNotEmpty) 'Cookie': _cookieHeader,
          },
        ),
      );
      _absorbSetCookies(resp.headers);
      final data = resp.data is String ? jsonDecode(resp.data as String) : resp.data;
      if (data is Map<String, dynamic>) return data;
      return {'status': 0, 'data': data};
    } on DioException catch (e) {
      throw PlatformException(
        '无法连接酷狗 API ($_apiBaseUrl)：${e.message ?? '网络错误'}。请在设置中确认 KuGouMusicApi 服务已启动。',
      );
    }
  }

  @override
  Future<PlatformAccount?> refreshAccount() async {
    if ((_cookies['token'] ?? '').isEmpty) {
      _account = null;
      return null;
    }
    try {
      final res = await _api('GET', '/user/vip/detail');
      if ((res['status'] as num?)?.toInt() != 1) {
        return _account;
      }
      final data = res['data'] as Map<String, dynamic>? ?? const {};
      final vipType = (_cookies['vip_type'] ?? data['vip_type'] ?? '0').toString();
      final isVip = vipType != '0' && vipType.isNotEmpty;
      _account = PlatformAccount(
        platformId: id,
        userId: _cookies['userid'] ?? data['userid']?.toString() ?? 'kugou',
        nickname: (data['nickname'] ?? '酷狗用户 ${_cookies['userid'] ?? ''}').toString(),
        isVip: isVip,
        vipLabel: isVip ? '酷狗 VIP' : '普通账号',
        loggedInAt: DateTime.now(),
      );
      return _account;
    } catch (_) {
      return _account;
    }
  }

  @override
  Future<QrLoginSession> startQrLogin() async {
    final ts = DateTime.now().millisecondsSinceEpoch;
    final keyRes = await _api('GET', '/login/qr/key', params: {'timestamp': ts});
    final data = (keyRes['data'] ?? keyRes) as Map<String, dynamic>;
    final qrUrl = (data['url'] ?? data['qrurl'] ?? data['qr_url'] ?? '').toString();
    var key = Uri.tryParse(qrUrl)?.queryParameters['qrcode'] ?? '';
    if (key.isEmpty) {
      key = (data['qrcode'] ?? data['key'] ?? data['unikey'] ?? '').toString();
    }
    if (key.isEmpty) {
      throw PlatformException('获取酷狗二维码 key 失败');
    }

    final createRes = await _api('GET', '/login/qr/create', params: {
      'key': key,
      'qrimg': true,
      'timestamp': DateTime.now().millisecondsSinceEpoch,
    });
    final cData = (createRes['data'] ?? createRes) as Map<String, dynamic>;
    final qrText = (cData['qrcode'] ?? cData['url'] ?? cData['qrurl'] ?? key).toString();
    final b64 = (cData['qrcode_img'] ?? cData['base64'] ?? cData['qrimg'] ?? '').toString();
    return QrLoginSession(
      key: key,
      qrContent: qrText,
      qrImageBytes: b64.contains('base64,') ? base64Decode(b64.split('base64,').last) : null,
    );
  }

  @override
  Future<QrPollResult> pollQrLogin(QrLoginSession session) async {
    final res = await _api('GET', '/login/qr/check', params: {
      'key': session.key,
      'timestamp': DateTime.now().millisecondsSinceEpoch,
    });
    final data = (res['data'] ?? res) as Map<String, dynamic>;
    final status = (data['status'] as num?)?.toInt() ??
        (res['status'] as num?)?.toInt() ??
        0;
    if (status == 4 || status == 803 || (_cookies['token'] ?? '').isNotEmpty) {
      if (data['token'] != null) _cookies['token'] = data['token'].toString();
      if (data['userid'] != null) _cookies['userid'] = data['userid'].toString();
      try {
        await _api('POST', '/youth/vip');
      } catch (_) {}
      await refreshAccount();
      return const QrPollResult(status: QrLoginStatus.confirmed, message: '登录成功');
    } else if (status == 2) {
      return const QrPollResult(status: QrLoginStatus.scanned, message: '已扫码，请确认');
    } else if (status == 0) {
      return const QrPollResult(status: QrLoginStatus.expired, message: '二维码已过期');
    }
    return const QrPollResult(status: QrLoginStatus.waiting, message: '等待扫码');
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
    }
    final acc = await refreshAccount();
    if (acc == null) {
      throw PlatformException('酷狗 Cookie 无效或无法连接到 API 服务');
    }
    return acc;
  }

  @override
  Future<void> logout() async {
    _cookies.remove('token');
    _cookies.remove('userid');
    _cookies.remove('vip_type');
    _cookies.remove('vip_token');
    _account = null;
  }

  Track _extractSong(Map<String, dynamic> raw) {
    final s = (raw['songinfo'] ?? raw['info'] ?? raw['song'] ?? raw['data'] ?? raw)
        as Map<String, dynamic>;
    var name = (s['OriSongName'] ??
            s['name'] ??
            s['title'] ??
            s['songname'] ??
            s['SongName'] ??
            s['audio_name'] ??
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
    if (name.isEmpty && singer.isEmpty) {
      final fn = (s['FileName'] ?? s['filename'] ?? '').toString();
      final sep = fn.indexOf(' - ');
      if (sep > 0) {
        singer = fn.substring(0, sep).trim();
        name = fn.substring(sep + 3).trim();
      } else {
        name = fn;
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
    final durationSec = (s['Duration'] ?? s['duration'] ?? 0) as num;
    final durationMs = durationSec > 10000
        ? durationSec.toInt()
        : (durationSec * 1000).toInt();

    return Track(
      platformId: id,
      songId: hash.isNotEmpty ? hash : (s['audio_id'] ?? s['id'] ?? '').toString(),
      title: name.isEmpty ? '未知歌曲' : name,
      artists: singer.isEmpty ? const [] : singer.split(RegExp(r'、|,|/')),
      album: (s['AlbumName'] ?? s['album_name'] ?? '').toString(),
      coverUrl: (s['Image'] ?? s['img'] ?? s['cover'])?.toString().replaceAll('{size}', '400'),
      durationMs: durationMs,
      maxQualityHint: hint,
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
    final res = await _api('GET', '/search', params: {
      'keywords': keyword.trim(),
      'page': page,
      'pagesize': pageSize,
    });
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
    final res = await _api('GET', '/user/playlist');
    final info = (res['data']?['info'] ?? res['data'] ?? const []) as List<dynamic>;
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
  Future<PlaylistDetail> getPlaylistDetail(String playlistId) async {
    final allTracks = <Track>[];
    var page = 1;
    var total = 0;
    do {
      final res = await _api('GET', '/playlist/track/all', params: {
        'id': playlistId,
        'page': page,
        'pagesize': 200,
      });
      if ((res['status'] as num?)?.toInt() != 1) {
        throw PlatformException('获取酷狗歌单失败');
      }
      final data = res['data'] as Map<String, dynamic>? ?? const {};
      final songs = data['songs'] as List<dynamic>? ?? const [];
      total = (data['count'] as num?)?.toInt() ?? songs.length;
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
    );
  }

  @override
  Future<PlaylistDetail> resolveInput(String input) async {
    var text = input.trim();
    if (text.isEmpty) throw PlatformException('请输入酷狗歌单链接或 global_specialid');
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
    final hash = (track.extra['hash'] ?? track.songId).toString();
    final albumId = track.extra['albumId'] ?? 0;

    final qualityOrder = <({AudioQuality q, String param})>[
      if (requestedQuality.priority >= AudioQuality.lossless.priority)
        (q: AudioQuality.lossless, param: 'flac'),
      if (requestedQuality.priority >= AudioQuality.high.priority)
        (q: AudioQuality.high, param: '320'),
      (q: AudioQuality.standard, param: '128'),
    ];

    for (final item in qualityOrder) {
      final res = await _api('GET', '/song/url', params: {
        'hash': hash,
        'quality': item.param,
        'album_id': albumId,
      });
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
    throw PlatformException('酷狗未返回可用的歌曲下载地址（可能需要 VIP 或登录状态已过期）');
  }
}
