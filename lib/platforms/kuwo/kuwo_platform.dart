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

class KuwoPlatform extends MusicPlatformAdapter
    implements AuthorizedDownloadSource {
  KuwoPlatform({Dio? dio})
      : _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 10),
              receiveTimeout: const Duration(seconds: 20),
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

  static const String _webUa =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/134.0.0.0 Safari/537.36';
  static const String _mobileUa =
      'Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36';

  final Dio _dio;
  final Random _random = Random();
  String _uid = '';
  String _sid = '';
  String _cookie = '';
  PlatformAccount? _account;

  @override
  String get id => 'kuwo';

  @override
  String get displayName => '酷我音乐';

  @override
  String get shortName => '酷我';

  @override
  IconData get icon => Icons.headphones_rounded;

  @override
  Color get accentColor => const Color(0xFFFFB300);

  @override
  String get loginHint =>
      '在浏览器登录 kuwo.cn 后复制 Cookie（需包含 userid），或直接粘贴酷我用户数字 ID（userid）即可同步歌单。';

  @override
  PlatformCapabilities get capabilities => const PlatformCapabilities(
        supportsQrLogin: false,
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
    _uid = '';
    _sid = '';
    _cookie = '';
    _account = null;
    if (saved == null) return;
    _uid = (saved['uid'] as String?) ?? '';
    _sid = (saved['sid'] as String?) ?? '';
    _cookie = (saved['cookie'] as String?) ?? '';
    if (saved['account'] is Map<String, dynamic>) {
      _account = PlatformAccount.fromJson(saved['account'] as Map<String, dynamic>);
    }
  }

  @override
  Map<String, dynamic>? exportSession() {
    if (_uid.isEmpty && _account == null) return null;
    return {
      'uid': _uid,
      'sid': _sid,
      'cookie': _cookie,
      'account': _account?.toJson(),
    };
  }

  @override
  Future<PlatformAccount?> refreshAccount() async {
    if (_uid.isEmpty) {
      _account = null;
      return null;
    }
    try {
      final resp = await _dio.get<dynamic>(
        'http://nplserver.kuwo.cn/pl.svc',
        queryParameters: {
          'op': 'getuserlist',
          'pn': '0',
          'rn': '20',
          'encode': 'utf8',
          'keyset': 'pl2012',
          'identity': 'kuwo',
          'pcmp4': '1',
          'vipver': 'MUSIC_9.1.1.2_BCS2',
          'newver': '1',
          'uid': _uid,
          if (_sid.isNotEmpty) 'sid': _sid,
        },
        options: Options(headers: {
          if (_cookie.isNotEmpty) 'Cookie': _cookie,
        }),
      );
      final data = resp.data is String ? jsonDecode(resp.data as String) : resp.data;
      if (data is Map<String, dynamic>) {
        final uname = _extractCookieVal(_cookie, ['uname3']) ?? '酷我用户 $_uid';
        _account = PlatformAccount(
          platformId: id,
          userId: _uid,
          nickname: Uri.decodeComponent(uname),
          vipLabel: _sid.isNotEmpty ? '已登录' : 'UID 同步',
          loggedInAt: DateTime.now(),
        );
        return _account;
      }
    } catch (_) {}
    _account = PlatformAccount(
      platformId: id,
      userId: _uid,
      nickname: '酷我用户 $_uid',
      vipLabel: '已配置',
      loggedInAt: DateTime.now(),
    );
    return _account;
  }

  String? _extractCookieVal(String raw, List<String> keys) {
    for (final key in keys) {
      final m = RegExp('(?:^|;\\s*)$key=([^;\\s]+)').firstMatch(raw);
      if (m != null && (m.group(1)?.isNotEmpty ?? false)) {
        return m.group(1)!;
      }
    }
    return null;
  }

  @override
  Future<QrLoginSession> startQrLogin() async {
    throw PlatformException('酷我音乐请使用 Cookie / 用户 ID 登录');
  }

  @override
  Future<QrPollResult> pollQrLogin(QrLoginSession session) async {
    throw PlatformException('酷我音乐请使用 Cookie / 用户 ID 登录');
  }

  @override
  Future<PlatformAccount> loginWithCookie(String cookieInput) async {
    final raw = cookieInput.trim();
    if (raw.isEmpty) throw PlatformException('请输入酷我 Cookie 或用户数字 ID');
    if (RegExp(r'^\d+$').hasMatch(raw)) {
      _uid = raw;
      _sid = '';
      _cookie = 'userid=$raw;';
    } else {
      final uid = _extractCookieVal(raw, ['userid', 'uid', 't3kwid', 'qlogin_uid']);
      if (uid == null || uid.isEmpty) {
        throw PlatformException('Cookie 中缺少 userid 字段，请复制完整的 kuwo.cn Cookie 或直接输入用户数字 ID');
      }
      _uid = uid;
      _sid = _extractCookieVal(raw, ['websid', 'sid']) ?? '';
      _cookie = raw;
    }
    final acc = await refreshAccount();
    if (acc == null) {
      throw PlatformException('酷我账号校验失败，请检查 userid 是否有效');
    }
    return acc;
  }

  @override
  Future<void> logout() async {
    _uid = '';
    _sid = '';
    _cookie = '';
    _account = null;
  }

  Track _parseTrack(Map<String, dynamic> raw) {
    final ridRaw = (raw['MUSICRID'] ?? raw['musicrid'] ?? raw['rid'] ?? raw['id'] ?? '')
        .toString()
        .trim();
    final songId = ridRaw.replaceFirst('MUSIC_', '');
    final title = (raw['SONGNAME'] ?? raw['songName'] ?? raw['name'] ?? '未知歌曲')
        .toString()
        .trim();
    final artistStr = (raw['ARTIST'] ?? raw['artist'] ?? '').toString().trim();
    final artists = artistStr
        .split(RegExp(r'[&/,]'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    final album = (raw['ALBUM'] ?? raw['album'] ?? '').toString().trim();
    final durationSec = int.tryParse(
          (raw['DURATION'] ?? raw['duration'] ?? '0').toString(),
        ) ??
        0;
    var cover = (raw['hts_MVPIC'] ??
            raw['albumpic'] ??
            raw['pic'] ??
            raw['web_albumpic_short'] ??
            '')
        .toString()
        .trim();
    if (cover.isNotEmpty && !cover.startsWith('http')) {
      cover = 'https://img4.kuwo.cn/star/albumcover/$cover';
    }
    final payInfo = raw['payInfo'];
    final isVip = (payInfo is Map && payInfo['play']?.toString() == '1100') ||
        raw['is_point']?.toString() == '1' ||
        raw['pay']?.toString() == '16515072';

    return Track(
      platformId: id,
      songId: songId,
      title: title,
      artists: artists,
      album: album,
      coverUrl: cover.isNotEmpty ? cover : null,
      durationMs: durationSec * 1000,
      isVip: isVip,
      extra: {
        'freeDownload':
            !isVip &&
            payInfo is Map &&
            const {
              '0',
              '0000',
            }.contains((payInfo['download'] ?? payInfo['down'])?.toString()) &&
            const {'0', '0000'}.contains(payInfo['play']?.toString()),
      },
    );
  }

  @override
  Future<List<Track>> searchTracks(String keyword, {int page = 1, int pageSize = 30}) async {
    final q = keyword.trim();
    if (q.isEmpty) return const [];
    final resp = await _dio.get<dynamic>(
      'http://www.kuwo.cn/search/searchMusicBykeyWord',
      queryParameters: {
        'vipver': '1',
        'client': 'kt',
        'ft': 'music',
        'cluster': '0',
        'strategy': '2012',
        'encoding': 'utf8',
        'rformat': 'json',
        'mobi': '1',
        'issubtitle': '1',
        'show_copyright_off': '1',
        'pn': '${page < 1 ? 0 : page - 1}',
        'rn': '$pageSize',
        'all': q,
      },
    );
    final data = resp.data is String ? jsonDecode(resp.data as String) : resp.data;
    final list = data?['abslist'] as List<dynamic>? ?? const [];
    return list
        .whereType<Map<String, dynamic>>()
        .map(_parseTrack)
        .where((t) => t.songId.isNotEmpty)
        .toList();
  }

  @override
  Future<List<PlaylistSummary>> getUserPlaylists() async {
    if (_uid.isEmpty) throw PlatformException('请先登录酷我音乐账号（或填入用户 ID）');
    final results = <PlaylistSummary>[];
    final seen = <String>{};
    var okResponse = false;
    try {
      final resp = await _dio.get<dynamic>(
        'http://nplserver.kuwo.cn/pl.svc',
        queryParameters: {
          'op': 'getuserlist',
          'pn': '0',
          'rn': '100',
          'encode': 'utf8',
          'keyset': 'pl2012',
          'identity': 'kuwo',
          'pcmp4': '1',
          'vipver': 'MUSIC_9.1.1.2_BCS2',
          'newver': '1',
          'uid': _uid,
          if (_sid.isNotEmpty) 'sid': _sid,
        },
        options: Options(headers: {
          if (_cookie.isNotEmpty) 'Cookie': _cookie,
        }),
      );
      final data = resp.data is String ? jsonDecode(resp.data as String) : resp.data;
      if (data is Map && data['result'] == 'ok') {
        okResponse = true;
      }
      final list = (data?['plist'] ?? data?['playlist'] ?? data?['list'] ?? data?['data'])
              as List<dynamic>? ??
          const [];
      for (final pl in list.whereType<Map<String, dynamic>>()) {
        final pid = (pl['id'] ?? pl['pid'] ?? '').toString().trim();
        if (pid.isEmpty || !seen.add(pid)) continue;
        final pic = (pl['pic'] ?? pl['img'] ?? '').toString().trim();
        results.add(PlaylistSummary(
          platformId: id,
          playlistId: pid,
          title: (pl['title'] ?? pl['name'] ?? '未命名歌单').toString().trim(),
          coverUrl: pic.isNotEmpty ? pic : null,
          trackCount: int.tryParse(
                (pl['musicnum'] ?? pl['total'] ?? pl['songnum'] ?? '0').toString(),
              ) ??
              0,
          creatorName: _account?.nickname ?? '',
        ));
      }
    } catch (_) {}
    if (results.isEmpty && !okResponse) {
      throw PlatformException('未能拉取酷我个人歌单（若网页端受限，可直接复制歌单链接或 ID 到「发现下载」解析）');
    }
    return results;
  }

  @override
  Future<PlaylistDetail> getPlaylistDetail(String playlistId) async {
    final pid = playlistId.trim();
    final tracks = <Track>[];
    final seen = <String>{};
    String title = '酷我歌单 $pid';
    String? cover;
    var page = 1;
    int? expected;
    var finished = false;
    while (true) {
      final resp = await _dio.get<dynamic>(
        'https://m.kuwo.cn/newh5app/wapi/api/www/playlist/playListInfo',
        queryParameters: {'pid': pid, 'pn': '$page', 'rn': '100'},
      );
      final data = resp.data is String ? jsonDecode(resp.data as String) : resp.data;
      final info = data?['data'] as Map<String, dynamic>?;
      if (info == null) break;
      if (page == 1) {
        title = info['name']?.toString().trim().isNotEmpty == true
            ? info['name'].toString().trim()
            : title;
        cover = info['img']?.toString().trim();
      }
      final list = info['musicList'] as List<dynamic>? ?? const [];
      if (list.isEmpty) break;
      for (final item in list.whereType<Map<String, dynamic>>()) {
        final t = _parseTrack(item);
        if (t.songId.isNotEmpty && seen.add(t.songId)) {
          tracks.add(t);
        }
      }
      expected ??= int.tryParse(info['total']?.toString() ?? '');
      if (expected != null && tracks.length >= expected) {
        finished = true;
        break;
      }
      if (list.length < 100) break;
      page++;
    }
    if (tracks.isEmpty) {
      throw PlatformException('未能获取酷我歌单曲目，请检查歌单 ID 是否正确');
    }
    return PlaylistDetail(
      summary: PlaylistSummary(
        platformId: id,
        playlistId: pid,
        title: title,
        coverUrl: (cover != null && cover.isNotEmpty) ? cover : null,
        trackCount: tracks.length,
      ),
      tracks: tracks,
      isComplete: finished,
    );
  }

  @override
  Future<PlaylistDetail> resolveInput(String input) async {
    final trimmed = input.trim();
    if (trimmed.isEmpty) throw PlatformException('请输入酷我音乐歌单链接或 ID');
    final idMatch = RegExp(r'(?:playlist_detail/|pid=|id=)(\d+)').firstMatch(trimmed) ??
        RegExp(r'^(\d+)$').firstMatch(trimmed);
    if (idMatch != null) {
      return getPlaylistDetail(idMatch.group(1)!);
    }
    throw PlatformException('未识别的酷我音乐歌单链接或 ID');
  }

  @override
  bool get canResolveDownloads => true;

  @override
  Future<ResolvedMediaStream> resolveDownloadStream(
    Track track,
    AudioQuality requested,
  ) async {
    if (track.songId.trim().isEmpty) {
      throw DownloadSourceUnavailable('酷我歌曲缺少 ID，无法获取音频地址');
    }

    Object? publicFailure;
    try {
      return await _resolvePublicPlayUrl(track);
    } catch (error) {
      publicFailure = error;
    }

    try {
      final stream = await _resolveLegacyPlaybackUrl(track);
      if (stream != null) return stream;
    } catch (_) {}

    // Some songs no longer expose a public download URL but still return a
    // complete stream through the same resolver used by the player.
    try {
      return await resolveTrackStream(track, requested);
    } on PlatformException catch (error) {
      throw DownloadSourceUnavailable(
        _downloadUnavailableMessage(publicFailure, error),
      );
    }
  }

  Future<ResolvedMediaStream> _resolvePublicPlayUrl(Track track) async {
    final response = await _dio.get<dynamic>(
      'https://www.kuwo.cn/api/v1/www/music/playUrl',
      queryParameters: {'mid': track.songId, 'type': 'music', 'httpsStatus': 1},
      options: Options(headers: {'Referer': 'https://www.kuwo.cn/'}),
    );
    final body = response.data;
    dynamic raw = body;
    if (body is String) {
      try {
        raw = jsonDecode(body);
      } on FormatException {
        throw DownloadSourceUnavailable('酷我未提供公开的完整音源');
      }
    }
    final data = raw is Map && raw['code']?.toString() == '200'
        ? raw['data']
        : null;
    if (data is Map &&
        data['isTrial'] != true &&
        data['freeTrialInfo'] == null) {
      final url = data['url']?.toString() ?? '';
      final uri = Uri.tryParse(url);
      final path = uri?.path.toLowerCase() ?? '';
      final format = data['format']?.toString().toLowerCase() ?? '';
      final isFlac = path.endsWith('.flac') || format.contains('flac');
      if (uri != null &&
          const {'http', 'https'}.contains(uri.scheme) &&
          uri.hasAuthority &&
          (path.endsWith('.mp3') ||
              path.endsWith('.flac') ||
              format.contains('mp3') ||
              format.contains('flac'))) {
        return ResolvedMediaStream(
          url: url,
          extension: isFlac ? '.flac' : '.mp3',
          actualQuality: isFlac ? AudioQuality.lossless : AudioQuality.standard,
        );
      }
    }
    throw DownloadSourceUnavailable('酷我未返回公开的完整音源');
  }

  Future<ResolvedMediaStream?> _resolveLegacyPlaybackUrl(Track track) async {
    final forwardedFor = _domesticIp();
    final headers = {
      'User-Agent': _mobileUa,
      'Accept': '*/*',
      'Referer': 'https://www.kuwo.cn/',
      'X-Forwarded-For': forwardedFor,
    };
    final resp = await _dio.get<dynamic>(
      'https://mobi.kuwo.cn/mobi.s',
      queryParameters: {
        'f': 'web',
        'user': '0',
        'source': 'kwplayercar_ar_6.0.0.9_B_jiakong_vh.apk',
        'type': 'convert_url_with_sign',
        // 128k currently resolves to a CDN endpoint that returns 502. The
        // legacy 320k path remains reachable and still yields a normal MP3.
        'br': '320kmp3',
        'sig': '0',
        'rid': track.songId,
        'from': 'PC',
      },
      options: Options(headers: headers),
    );
    final body = resp.data is String ? jsonDecode(resp.data as String) : resp.data;
    if (body is! Map || body['code']?.toString() != '200') return null;
    final data = body['data'];
    if (data is! Map) return null;
    final bitrate = int.tryParse(data['bitrate']?.toString() ?? '') ?? 0;
    final url = data['url']?.toString().trim() ?? '';
    final uri = Uri.tryParse(url);
    if (bitrate <= 1 ||
        uri == null ||
        !const {'http', 'https'}.contains(uri.scheme) ||
        !uri.hasAuthority) {
      return null;
    }
    final format = data['format']?.toString().toLowerCase() ?? '';
    final isFlac = format.contains('flac') || uri.path.toLowerCase().endsWith('.flac');
    return ResolvedMediaStream(
      url: url,
      extension: isFlac ? '.flac' : '.mp3',
      actualQuality: isFlac
          ? AudioQuality.lossless
          : (bitrate >= 320 ? AudioQuality.high : AudioQuality.standard),
      headers: headers,
    );
  }

  String _domesticIp() =>
      '116.${20 + _random.nextInt(60)}.${_random.nextInt(255)}.${_random.nextInt(255)}';

  String _downloadUnavailableMessage(
    Object? publicFailure,
    PlatformException playbackError,
  ) {
    final publicMessage = switch (publicFailure) {
      DownloadSourceUnavailable(:final message) => message,
      DioException() => '公开下载地址连接失败',
      _ => '酷我未返回公开的完整音源',
    };
    final playbackMessage = playbackError.message.trim();
    return playbackMessage.isEmpty
        ? publicMessage
        : '$publicMessage；播放地址也不可用：$playbackMessage';
  }

  @override
  Future<ResolvedMediaStream> resolveTrackStream(
    Track track,
    AudioQuality requestedQuality,
  ) async {
    final songId = track.songId;

    try {
      final legacy = await _resolveLegacyPlaybackUrl(track);
      if (legacy != null) return legacy;
    } catch (_) {}

    final wantFlac = requestedQuality.priority >= AudioQuality.lossless.priority;
    final brList = wantFlac
        ? ['2000kflac', '320kmp3', '128kmp3']
        : (requestedQuality == AudioQuality.high
            ? ['320kmp3', '128kmp3']
            : ['128kmp3']);

    // 1. Official nmobi / mobi.s convert_url_with_sign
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
          options: Options(headers: {'User-Agent': _webUa, 'Accept': '*/*'}),
        );
        final data = resp.data is String ? jsonDecode(resp.data as String) : resp.data;
        final url = data?['data']?['url']?.toString().trim() ?? '';
        final bitrate = int.tryParse(data?['data']?['bitrate']?.toString() ?? '');
        if (bitrate != null && bitrate <= 1) continue;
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

    // 2. Fallback musicdl third-party Kuwo resolvers
    final level = wantFlac
        ? 'lossless'
        : (requestedQuality == AudioQuality.high ? 'exhigh' : 'standard');
    for (final endpoint in [
      'http://music.nxinxz.com/kw.php?id=$songId&level=$level&type=json',
      'https://musicapi.haitangw.net/music/kw.php?id=$songId&level=$level&type=json',
    ]) {
      try {
        final resp = await _dio.get<dynamic>(endpoint);
        final data = resp.data is String ? jsonDecode(resp.data as String) : resp.data;
        final url = data?['data']?['url']?.toString().trim() ?? '';
        if (url.startsWith('http')) {
          final isFlac = url.contains('.flac');
          return ResolvedMediaStream(
            url: url,
            extension: isFlac ? '.flac' : '.mp3',
            actualQuality: isFlac ? AudioQuality.lossless : AudioQuality.high,
          );
        }
      } catch (_) {}
    }

    throw PlatformException(
      track.isVip
          ? '没有 VIP 权限：该酷我音乐曲目暂无可用免费音源'
          : '未能获取该酷我音乐曲目的可用音频流',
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
