import 'dart:async';
import 'dart:collection';

import 'package:dio/dio.dart';

import '../models/audio_quality.dart';
import '../models/audio_length.dart';
import '../models/track.dart';
import '../platform/music_platform.dart';
import '../platform/platform_registry.dart';
import '../utils/audio_integrity.dart';

typedef DownloadSource = ({Track track, ResolvedMediaStream stream});

class DownloadSources {
  DownloadSources(this._registry);

  final PlatformRegistry _registry;
  final _searches =
      LinkedHashMap<
        String,
        ({Future<List<Track>> results, DateTime expires})
      >();
  final _busySearches = <String, Future<void>>{};
  static const _timeout = Duration(seconds: 6);

  static bool isUnavailableStatus(int? code) =>
      const {301, 401, 403, 404, 410}.contains(code);

  Future<T> _wait<T>(Future<T> request, CancelToken cancel) =>
      Future.any([request, cancel.whenCancel.then<T>((error) => throw error)]);

  Stream<DownloadSource> candidates(
    Track original,
    AudioQuality quality,
    CancelToken cancel, {
    void Function()? onSearching,
    Future<bool> Function()? tryLocal,
  }) async* {
    final preferred = _registry.byId(original.platformId);
    if (preferred == null) throw PlatformException('未注册歌曲所属平台');
    var originalFailure = switch (original) {
      Track(isTrialOnly: true) => '原平台仅提供试听片段',
      Track(platformId: 'soda') => '汽水音乐没有可直接下载的完整音源',
      _ => '原平台未提供可下载的完整音源',
    };
    if (preferred is AuthorizedDownloadSource) {
      final source = preferred as AuthorizedDownloadSource;
      if (source.canResolveDownloads) {
        try {
          final stream = await _resolve(source, original, quality, cancel);
          if (stream != null) yield (track: original, stream: stream);
        } on DownloadSourceUnavailable catch (error) {
          originalFailure = error.message;
        } on VerificationRequiredException {
          rethrow;
        } on PlatformException catch (error) {
          if (!isUnavailableStatus(int.tryParse(error.code ?? ''))) rethrow;
          originalFailure = '当前账号没有从原平台获得完整音源';
        } on DioException catch (error) {
          if (!isUnavailableStatus(error.response?.statusCode)) rethrow;
          originalFailure = '原平台未提供可用的下载地址';
        }
      }
    }
    if (tryLocal != null && await tryLocal()) return;
    if (original.durationMs <= 0 ||
        _title(original.title).isEmpty ||
        _artists(original).isEmpty) {
      throw DownloadSourceUnavailable('$originalFailure。缺少曲目时长或歌手，无法确认其他版本');
    }

    final providers = _registry.all
        .where(
          (adapter) =>
              adapter.id != original.platformId &&
              adapter is AuthorizedDownloadSource &&
              (adapter as AuthorizedDownloadSource).canResolveDownloads &&
              adapter.capabilities.supportsSearch,
        )
        .toList();
    if (providers.isEmpty) throw DownloadSourceUnavailable(originalFailure);
    onSearching?.call();
    final results = await _wait(
      Future.wait(providers.map((adapter) => _search(adapter, original))),
      cancel,
    );

    final matches =
        <
          ({
            Track track,
            AuthorizedDownloadSource source,
            bool sameAlbum,
            bool vipAccount,
            int durationGap,
          })
        >[];
    for (final (index, songs) in results.indexed) {
      final adapter = providers[index];
      final source = adapter as AuthorizedDownloadSource;
      if (!source.canResolveDownloads) continue;
      final seen = <String>{};
      final providerMatches =
          songs
              .where(
                (song) =>
                    song.platformId == adapter.id &&
                    song.songId.isNotEmpty &&
                    seen.add(song.songId) &&
                    matchesRecording(original, song),
              )
              .map(
                (track) => (
                  track: track,
                  source: source,
                  sameAlbum:
                      original.album.isNotEmpty &&
                      _title(original.album) == _title(track.album),
                  durationGap: (original.durationMs - track.durationMs).abs(),
                  vipAccount: adapter.currentAccount?.isVip == true,
                ),
              )
              .toList()
            ..sort((a, b) {
              if (a.sameAlbum != b.sameAlbum) return a.sameAlbum ? -1 : 1;
              return a.durationGap.compareTo(b.durationGap);
            });
      matches.addAll(providerMatches.take(2));
    }
    matches.sort((a, b) {
      if (a.sameAlbum != b.sameAlbum) return a.sameAlbum ? -1 : 1;
      final duration = a.durationGap.compareTo(b.durationGap);
      if (duration != 0) return duration;
      if (a.vipAccount != b.vipAccount) return a.vipAccount ? -1 : 1;
      return a.track.uniqueKey.compareTo(b.track.uniqueKey);
    });
    for (final match in matches) {
      if (cancel.isCancelled) throw cancel.cancelError!;
      if (!match.source.canResolveDownloads) continue;
      try {
        final stream = await _resolve(
          match.source,
          match.track,
          quality,
          cancel,
        );
        if (stream != null) yield (track: match.track, stream: stream);
      } on DownloadSourceUnavailable {
        // Try the next matching recording.
      } on PlatformException {
        continue;
      } on TimeoutException {
        continue;
      } on DioException catch (error) {
        if (CancelToken.isCancel(error)) rethrow;
        continue;
      }
    }
    throw DownloadSourceUnavailable('$originalFailure。其他平台暂无匹配的完整音源');
  }

  Future<ResolvedMediaStream?> _resolve(
    AuthorizedDownloadSource source,
    Track track,
    AudioQuality quality,
    CancelToken cancel,
  ) async {
    if (cancel.isCancelled) throw cancel.cancelError!;
    final stream = await _wait(
      source.resolveDownloadStream(track, quality).timeout(_timeout),
      cancel,
    );
    final uri = Uri.tryParse(stream.url);
    if (stream.isTrial) throw DownloadSourceUnavailable('原平台仅提供试听片段');
    if (stream.decryptKey != null ||
        uri == null ||
        !uri.hasAuthority ||
        uri.userInfo.isNotEmpty ||
        !const {'http', 'https'}.contains(uri.scheme) ||
        !AudioIntegrity.audioExtensions.contains(
          fileExtension(stream.extension),
        )) {
      return null;
    }
    return stream;
  }

  Future<List<Track>> _search(MusicPlatformAdapter adapter, Track track) {
    final key = [
      adapter.id,
      adapter.currentAccount?.userId,
      track.uniqueKey,
      track.title,
      track.artistDisplay,
    ].join('\n');
    final now = DateTime.now();
    final cached = _searches.remove(key);
    if (cached != null && cached.expires.isAfter(now)) {
      _searches[key] = cached;
      return cached.results;
    }
    // Two retries for the same song share one request; unrelated songs on a
    // provider are searched in order so a playlist cannot flood its endpoint.
    final waiting = _busySearches[adapter.id] ?? Future<void>.value();
    final results = waiting.then((_) async {
      try {
        return await adapter
            .searchTracks('${track.title} ${track.artists.first}', pageSize: 10)
            .timeout(_timeout);
      } catch (_) {
        _searches.remove(key);
        return <Track>[];
      }
    });
    final done = results.then<void>((_) {});
    _busySearches[adapter.id] = done;
    done.then((_) {
      if (identical(_busySearches[adapter.id], done))
        _busySearches.remove(adapter.id);
    });
    _searches[key] = (
      results: results,
      expires: now.add(const Duration(minutes: 5)),
    );
    if (_searches.length > 256) _searches.remove(_searches.keys.first);
    return results;
  }

  static String fileExtension(String raw) =>
      raw.startsWith('.') ? raw.toLowerCase() : '.${raw.toLowerCase()}';

  static bool matchesRecording(Track original, Track candidate) {
    if (candidate.isTrialOnly ||
        _title(original.title) != _title(candidate.title) ||
        original.durationMs <= 0 ||
        candidate.durationMs <= 0 ||
        (original.durationMs - candidate.durationMs).abs() >
            durationTolerance(original.durationMs))
      return false;
    if (original.album.isNotEmpty &&
        candidate.album.isNotEmpty &&
        _versionMarkers(original.album) != _versionMarkers(candidate.album))
      return false;
    final artists = _artists(original);
    final other = _artists(candidate);
    return artists.isNotEmpty &&
        artists.length == other.length &&
        artists.containsAll(other);
  }

  static final _version = RegExp(
    r'\b(?:live|remix|acoustic|unplugged|instrumental|karaoke|sped up|slowed)\b|现场|演唱会|混音|伴奏|加速|降速',
    caseSensitive: false,
  );

  static String _versionMarkers(String value) =>
      (_version
              .allMatches(value)
              .map((match) => match.group(0)!.toLowerCase())
              .toSet()
              .toList()
            ..sort())
          .join(',');

  static final _punctuation = RegExp(r'[\s\p{Punctuation}]+', unicode: true);
  static String _title(String value) {
    final ascii = String.fromCharCodes(
      value.runes.map(
        (rune) => rune >= 0xff01 && rune <= 0xff5e ? rune - 0xfee0 : rune,
      ),
    );
    return ascii.toLowerCase().replaceAll(_punctuation, '');
  }

  static Set<String> _artists(Track track) => track.artists
      .expand((name) => name.split(RegExp(r'\s*(?:/|、|＆|，|;|；)\s*')))
      .map(_title)
      .where((name) => name.isNotEmpty)
      .toSet();
}
