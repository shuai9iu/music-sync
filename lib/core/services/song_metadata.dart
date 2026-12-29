import 'dart:collection';

import 'package:dio/dio.dart';

import '../models/track.dart';

typedef SongMetadata = ({Track track, String? lyrics});

/// Public, credential-free sources also available in Lyrico Plugins.
class SongMetadataSources {
  SongMetadataSources({Dio? dio})
    : _dio =
          dio ??
          Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 3),
              receiveTimeout: const Duration(seconds: 4),
              headers: {
                'User-Agent':
                    'MusicSync/0.0 (https://github.com/shuai9iu/music-sync)',
              },
            ),
          );

  final Dio _dio;
  bool includeTranslations = true;
  final _retryAt = <String, DateTime>{};

  void invalidate(Track track) {
    final prefix = '${track.uniqueKey}\n';
    _entries.removeWhere((key, _) => key.startsWith(prefix));
    _retryAt.removeWhere((key, _) => key.startsWith(prefix));
    _timedLyrics.removeWhere((key, _) => key.startsWith('${track.uniqueKey}:'));
  }

  static String combineLyrics(String raw, {required bool translations}) {
    final lines = <int, List<String>>{};
    final header = <String>[];
    final stamp = RegExp(r'^\[(\d+):(\d{2})(?:[.:](\d{1,3}))?\]');
    for (final line in raw.split('\n')) {
      final match = stamp.firstMatch(line.trim());
      if (match == null) {
        header.add(line);
        continue;
      }
      final ms =
          (int.parse(match[1]!) * 60 + int.parse(match[2]!)) * 1000 +
          int.parse((match[3] ?? '').padRight(3, '0'));
      final group = lines[ms] ??= [];
      if (group.isEmpty || translations && !group.contains(line))
        group.add(line);
    }
    if (lines.isEmpty) return raw;
    return [
      ...header,
      for (final time in lines.keys.toList()..sort()) ...lines[time]!,
    ].join('\n');
  }

  final _entries = LinkedHashMap<String, Future<SongMetadata>>();
  final _timedLyrics = LinkedHashMap<String, String>();
  Future<void> _musicBrainz = Future.value();
  DateTime? _lastRecordingRequest;
  DateTime? _lyricsBackoff;
  DateTime? _recordingBackoff;

  static String? lrc(String? lyrics) {
    final text = lyrics?.trim();
    return text != null &&
            text.length <= 128 * 1024 &&
            RegExp(
              r'^\s*\[\d+:\d{2}(?:[.:]\d+)?\]\s*\S',
              multiLine: true,
            ).hasMatch(text)
        ? text
        : null;
  }

  static bool hasOriginalLyrics(Track track) => const {
    'netease',
    'kuwo',
    'kugou',
    'qq',
    'bodian',
    'soda',
  }.contains(track.platformId);

  static bool hasLyrics(String? value) => value?.trim().isNotEmpty == true;

  Future<SongMetadata> resolve(
    Track track, {
    Future<String?> Function()? originalLyrics,
    bool needLyrics = true,
    bool timedLyrics = false,
    bool needCover = false,
    bool needAlbum = false,
    Future<List<Track>> Function()? catalogue,
  }) {
    final key = [
      track.uniqueKey,
      catalogue != null,
      track.title,
      track.artistDisplay,
      includeTranslations,
      track.album,
      track.coverUrl,
      track.durationMs,
      track.extra['year'],
      track.extra['trackNumber'],
      originalLyrics != null,
      needLyrics,
      timedLyrics,
      needCover,
      needAlbum,
    ].join('\n');
    if (_retryAt[key]?.isBefore(DateTime.now()) == true) {
      _entries.remove(key);
      _retryAt.remove(key);
    }
    final cached = _entries.remove(key);
    final future =
        cached ??
        _resolve(
          track,
          originalLyrics,
          needLyrics,
          timedLyrics,
          needCover,
          needAlbum,
          catalogue,
        );
    _entries[key] = future;
    if (_entries.length > 512) {
      _retryAt.remove(_entries.keys.first);
      _entries.remove(_entries.keys.first);
    }
    if (cached == null) {
      future.then(
        (result) {
          if (needLyrics && !hasLyrics(result.lyrics) ||
              timedLyrics && lrc(result.lyrics) == null ||
              needCover && result.track.coverUrl?.isNotEmpty != true ||
              needAlbum && result.track.album.isEmpty) {
            if (identical(_entries[key], future)) {
              _retryAt[key] = DateTime.now().add(const Duration(minutes: 10));
            }
          }
        },
        onError: (Object _) {
          if (identical(_entries[key], future)) _entries.remove(key);
        },
      );
    }
    return future;
  }

  Future<SongMetadata> _resolve(
    Track track,
    Future<String?> Function()? originalLyrics,
    bool needLyrics,
    bool timedLyrics,
    bool needCover,
    bool needAlbum,
    Future<List<Track>> Function()? catalogue,
  ) async {
    final lyricKey =
        '${track.uniqueKey}:${track.durationMs}:$includeTranslations';
    String? lyrics = needLyrics ? _timedLyrics[lyricKey] : null;
    if (needLyrics && lyrics == null && originalLyrics != null) {
      try {
        lyrics = await originalLyrics().timeout(const Duration(seconds: 4));
      } catch (_) {
        // The public lyrics catalogue can still be tried.
      }
    }
    if (lyrics != null && lyrics.length <= 128 * 1024) {
      lyrics = combineLyrics(lyrics, translations: includeTranslations);
    }
    var album = track.album;
    final extra = {...track.extra};
    var cover = track.coverUrl;
    // A playlist can omit album and image fields that the same platform's
    // catalogue provides. Never borrow them from a different recording.
    if (catalogue != null && (needCover || needAlbum)) {
      try {
        final matches = await catalogue().timeout(const Duration(seconds: 5));
        for (final row in matches) {
          if (row.uniqueKey != track.uniqueKey) continue;
          if (album.isEmpty) album = row.album;
          if (cover?.isNotEmpty != true) cover = row.coverUrl;
          break;
        }
      } catch (_) {
        // Public metadata providers can still fill gaps.
      }
    }
    if (track.durationMs > 0 &&
        track.artists.isNotEmpty &&
        track.title.trim().isNotEmpty) {
      if (needLyrics &&
              (!hasLyrics(lyrics) || (timedLyrics && lrc(lyrics) == null)) ||
          needAlbum && album.isEmpty) {
        final result = await _findLyrics(track, album);
        if (result != null) {
          if (album.isEmpty) album = result['albumName']?.toString() ?? '';
          final synced = lrc(result['syncedLyrics']?.toString());
          if (lrc(lyrics) == null) {
            lyrics =
                synced ??
                (hasLyrics(lyrics)
                    ? lyrics
                    : result['plainLyrics']?.toString());
          }
        }
      }
      if (needCover && cover?.isNotEmpty != true ||
          needAlbum && album.isEmpty) {
        final result = await _findRelease(track, album);
        if (result != null) {
          if (album.isEmpty) album = result['title']?.toString() ?? '';
          final year = int.tryParse(
            result['date']?.toString().split('-').first ?? '',
          );
          if (year != null && year >= 1000 && year <= 9999)
            extra.putIfAbsent('year', () => year);
          final id = result['id']?.toString() ?? '';
          if (cover?.isNotEmpty != true &&
              RegExp(r'^[a-fA-F0-9-]{36}$').hasMatch(id)) {
            cover = 'https://coverartarchive.org/release/$id/front-500';
          }
        }
      }
    }
    final synced = lrc(lyrics);
    if (synced != null) {
      _timedLyrics.remove(lyricKey);
      _timedLyrics[lyricKey] = synced;
      if (_timedLyrics.length > 512)
        _timedLyrics.remove(_timedLyrics.keys.first);
    }
    return (
      track: Track(
        platformId: track.platformId,
        songId: track.songId,
        title: track.title,
        artists: track.artists,
        album: album,
        coverUrl: cover,
        durationMs: track.durationMs,
        maxQualityHint: track.maxQualityHint,
        isTrialOnly: track.isTrialOnly,
        isVip: track.isVip,
        extra: extra,
      ),
      lyrics: hasLyrics(lyrics) && lyrics!.length <= 128 * 1024 ? lyrics : null,
    );
  }

  static String _name(Object? value) => (value?.toString() ?? '')
      .trim()
      .toLowerCase()
      .replaceAll(RegExp(r'\s+'), ' ');

  Future<Map?> _findLyrics(Track track, String album) async {
    if (_lyricsBackoff?.isAfter(DateTime.now()) == true) return null;
    final duration = (track.durationMs / 1000).round();
    try {
      final response = await _dio.get<dynamic>(
        'https://lrclib.net/api/get',
        queryParameters: {
          'track_name': track.title,
          'artist_name': track.artists.join(' / '),
          if (album.isNotEmpty) 'album_name': album,
          'duration': duration,
        },
      );
      final row = response.data;
      if (row is! Map ||
          _name(row['trackName']) != _name(track.title) ||
          _name(row['artistName']) != _name(track.artists.join(' / ')) ||
          (album.isNotEmpty && _name(row['albumName']) != _name(album)) ||
          row['duration'] is! num ||
          ((row['duration'] as num) - duration).abs() > 2)
        return null;
      return row;
    } on DioException catch (error) {
      if (error.response?.statusCode != 404) {
        _lyricsBackoff = DateTime.now().add(const Duration(seconds: 30));
      }
      return null;
    }
  }

  Future<Map?> _findRelease(Track track, String album) async {
    if (_recordingBackoff?.isAfter(DateTime.now()) == true) return null;
    final requested = DateTime.now();
    final result = _musicBrainz.then((_) async {
      final delay =
          const Duration(milliseconds: 1100) -
          DateTime.now().difference(_lastRecordingRequest ?? DateTime(0));
      if (!delay.isNegative) await Future<void>.delayed(delay);
      if (DateTime.now().difference(requested) > const Duration(seconds: 4) ||
          _recordingBackoff?.isAfter(DateTime.now()) == true)
        return null;
      _lastRecordingRequest = DateTime.now();
      String quote(String value) =>
          '"${value.replaceAll(r'\', r'\\').replaceAll('"', r'\"')}"';
      try {
        final response = await _dio.get<dynamic>(
          'https://musicbrainz.org/ws/2/recording',
          queryParameters: {
            'query': [
              'recording:${quote(track.title)}',
              'artist:${quote(track.artists.join(' '))}',
              if (album.isNotEmpty) 'release:${quote(album)}',
            ].join(' AND '),
            'fmt': 'json',
            'limit': 10,
          },
        );
        final data = response.data;
        final rows = data is Map ? data['recordings'] : null;
        if (rows is! List) return null;
        final releases = <Map>[];
        for (final row in rows.whereType<Map>()) {
          final credit = row['artist-credit'];
          final length = row['length'];
          if (_name(row['title']) != _name(track.title) ||
              length is! num ||
              (length - track.durationMs).abs() > 2000 ||
              credit is! List ||
              credit
                      .whereType<Map>()
                      .map((artist) => _name(artist['name']))
                      .join('/') !=
                  track.artists.map(_name).join('/'))
            continue;
          final candidates = row['releases'];
          if (candidates is List) {
            releases.addAll(
              candidates.whereType<Map>().where(
                (release) =>
                    release['status'] == 'Official' &&
                    (album.isEmpty || _name(release['title']) == _name(album)),
              ),
            );
          }
        }
        if (releases.isEmpty ||
            releases.map((r) => _name(r['title'])).toSet().length != 1) {
          return null;
        }
        return releases.first;
      } on DioException {
        _recordingBackoff = DateTime.now().add(const Duration(seconds: 30));
        return null;
      }
    });
    _musicBrainz = result.then<void>((_) {});
    return result;
  }
}
