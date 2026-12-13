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

class KuwoPlatform extends MusicPlatformAdapter {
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

  final Dio _dio;
  final Random _random = Random();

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
  String get loginHint => '酷我音乐支持免登录直接搜索、解析歌单与下载。';

  @override
  PlatformCapabilities get capabilities => const PlatformCapabilities(
        supportsQrLogin: false,
        supportsCookieLogin: false,
        supportsSearch: true,
        supportsUserPlaylists: false,
        supportsPlaylistLink: true,
        supportedQualities: [
          AudioQuality.lossless,
          AudioQuality.high,
          AudioQuality.standard,
        ],
      );

  @override
  PlatformAccount? get currentAccount => null;

  @override
  Future<void> restoreSession(Map<String, dynamic>? saved) async {}

  @override
  Map<String, dynamic>? exportSession() => null;

  @override
  Future<PlatformAccount?> refreshAccount() async => null;

  @override
  Future<QrLoginSession> startQrLogin() async {
    throw PlatformException('酷我音乐无需登录，可直接搜索或解析歌单');
  }

  @override
  Future<QrPollResult> pollQrLogin(QrLoginSession session) async {
    throw PlatformException('酷我音乐无需登录');
  }

  @override
  Future<PlatformAccount> loginWithCookie(String cookieInput) async {
    throw PlatformException('酷我音乐无需登录，可直接搜索或解析歌单');
  }

  @override
  Future<void> logout() async {}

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
  Future<List<PlaylistSummary>> getUserPlaylists() async => const [];

  @override
  Future<PlaylistDetail> getPlaylistDetail(String playlistId) async {
    final pid = playlistId.trim();
    final tracks = <Track>[];
    final seen = <String>{};
    String title = '酷我歌单 $pid';
    String? cover;
    var page = 1;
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
      final total = (info['total'] as num?)?.toInt() ?? 0;
      if (tracks.length >= total || list.length < 100) break;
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
  Future<ResolvedMediaStream> resolveTrackStream(
    Track track,
    AudioQuality requestedQuality,
  ) async {
    final songId = track.songId;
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
    try {
      final resp = await _dio.get<dynamic>(
        'https://m.kuwo.cn/newh5/singles/songinfoandlrc',
        queryParameters: {'musicId': track.songId},
        options: Options(headers: {
          'Referer': 'https://m.kuwo.cn/yinyue/${track.songId}',
        }),
      );
      final data = resp.data is String ? jsonDecode(resp.data as String) : resp.data;
      final list = data?['data']?['lrclist'] as List<dynamic>? ?? const [];
      if (list.isEmpty) return null;
      final buf = StringBuffer();
      for (final item in list.whereType<Map<String, dynamic>>()) {
        final timeSec = double.tryParse(item['time']?.toString() ?? '') ?? 0;
        final line = item['lineLyric']?.toString().trim() ?? '';
        final totalMs = (timeSec * 1000).round();
        final mm = (totalMs ~/ 60000).toString().padLeft(2, '0');
        final ss = ((totalMs % 60000) ~/ 1000).toString().padLeft(2, '0');
        final cc = ((totalMs % 1000) ~/ 10).toString().padLeft(2, '0');
        buf.writeln('[$mm:$ss.$cc]$line');
      }
      final lrc = buf.toString().trim();
      return lrc.isEmpty ? null : lrc;
    } catch (_) {
      return null;
    }
  }
}
