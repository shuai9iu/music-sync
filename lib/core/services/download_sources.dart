import 'dart:async';
import 'dart:collection';

import 'package:dio/dio.dart';

import '../models/audio_quality.dart';
import '../models/track.dart';
import '../platform/music_platform.dart';
import '../platform/platform_registry.dart';
import '../utils/audio_integrity.dart';

typedef DownloadSource = ({
  Track track,
  Track reference,
  ResolvedMediaStream stream,
});
typedef _CatalogueSearch = ({List<Track> tracks, String? failure});

class DownloadSources {
  DownloadSources(this._registry);

  final PlatformRegistry _registry;
  final _searches =
      LinkedHashMap<
        String,
        ({Future<_CatalogueSearch> results, DateTime expires})
      >();
  final _busySearches = <String, Future<void>>{};
  static const _timeout = Duration(seconds: 6);

  static bool isUnavailableStatus(int? code) =>
      const {301, 401, 403, 404, 410}.contains(code);

  List<MusicPlatformAdapter> get supportedPlatforms => _registry.all
      .where((adapter) => adapter.capabilities.supportsSearch)
      .toList();

  Future<T> _wait<T>(Future<T> request, CancelToken cancel) =>
      Future.any([request, cancel.whenCancel.then<T>((error) => throw error)]);

  Stream<DownloadSource> candidates(
    Track original,
    AudioQuality quality,
    CancelToken cancel, {
    bool allowAlternateSources = false,
    bool originalOnly = false,
    List<String>? fallbackSourceIds,
    void Function()? onSearching,
    Future<bool> Function()? tryLocal,
    Future<bool> Function({String? platformId, required bool allowTitleOnly})?
    tryLocalReplacement,
    void Function(String platformId)? onFallbackPlatform,
    void Function(String platformId, String reason)? onFallbackReason,
  }) async* {
    final preferred = _registry.byId(original.platformId);
    if (preferred == null) throw PlatformException('未注册歌曲所属平台');
    var originalFailure = original.isTrialOnly
        ? '原平台仅提供试听片段'
        : '原平台未提供可下载的完整音源';
    try {
      final resolved = await _resolvePlatform(
        preferred,
        original,
        quality,
        cancel,
      );
      if (resolved.stream != null) {
        yield (track: original, reference: original, stream: resolved.stream!);
      }
      originalFailure = resolved.failure ?? originalFailure;
    } on VerificationRequiredException {
      rethrow;
    }
    if (tryLocal != null && await tryLocal()) return;
    if (originalOnly) {
      throw DownloadSourceUnavailable(
        '$originalFailure。本次仅从${preferred.displayName}下载。',
      );
    }
    if (!allowAlternateSources) {
      throw DownloadSourceUnavailable('$originalFailure。可在设置中开启「自动换音源」。');
    }
    if (fallbackSourceIds?.isEmpty == true) {
      throw DownloadSourceUnavailable('$originalFailure。设置中未选择备用音源。');
    }
    if (_title(original.title).isEmpty) {
      throw DownloadSourceUnavailable('$originalFailure。缺少歌名，无法查找备用音源。');
    }

    if (fallbackSourceIds != null) {
      for (final id in fallbackSourceIds.toSet()) {
        if (cancel.isCancelled) throw cancel.cancelError!;
        if (id == original.platformId) continue;
        onFallbackPlatform?.call(id);
        if (await tryLocalReplacement?.call(
              platformId: id,
              allowTitleOnly: false,
            ) ==
            true) {
          return;
        }
        final adapter = _registry.byId(id);
        if (adapter != null && _canSearchDownloads(adapter)) {
          yield* _alternateCandidates(
            original,
            quality,
            cancel,
            [adapter],
            onSearching,
            onFallbackReason,
          );
        } else {
          onFallbackReason?.call(id, '当前账号或平台暂不可用');
        }
        if (await tryLocalReplacement?.call(
              platformId: id,
              allowTitleOnly: true,
            ) ==
            true) {
          return;
        }
      }
    } else {
      if (await tryLocalReplacement?.call(allowTitleOnly: false) == true)
        return;
      final providers = _registry.all
          .where(
            (adapter) =>
                adapter.id != original.platformId &&
                _canSearchDownloads(adapter),
          )
          .toList();
      yield* _alternateCandidates(
        original,
        quality,
        cancel,
        providers,
        onSearching,
        onFallbackReason,
      );
      if (await tryLocalReplacement?.call(allowTitleOnly: true) == true) return;
    }
    throw DownloadSourceUnavailable('$originalFailure。所选备用平台暂无匹配的完整音源。');
  }

  static bool _canSearchDownloads(MusicPlatformAdapter adapter) =>
      adapter.capabilities.supportsSearch;

  Stream<DownloadSource> _alternateCandidates(
    Track original,
    AudioQuality quality,
    CancelToken cancel,
    List<MusicPlatformAdapter> providers,
    void Function()? onSearching,
    void Function(String platformId, String reason)? onFallbackReason,
  ) async* {
    if (providers.isEmpty) return;
    final title = original.title.trim();
    final artist = original.artists.firstOrNull?.trim() ?? '';
    final fullQuery = '$title $artist'.trim();
    final tried = <String>{};
    final errors = <String, String>{};
    final offered = <String>{};
    onSearching?.call();
    var results = await _wait(
      Future.wait(providers.map((adapter) => _search(adapter, fullQuery))),
      cancel,
    );
    for (final useTitleQuery in [false, true]) {
      if (useTitleQuery) {
        if (fullQuery != title) {
          onSearching?.call();
          final relaxed = await _wait(
            Future.wait(providers.map((adapter) => _search(adapter, title))),
            cancel,
          );
          results = [
            for (var i = 0; i < providers.length; i++)
              (
                tracks: [...results[i].tracks, ...relaxed[i].tracks],
                failure: relaxed[i].failure ?? results[i].failure,
              ),
          ];
        }
      }
      final matches =
          <({Track track, MusicPlatformAdapter source, bool vipAccount})>[];
      for (final (index, result) in results.indexed) {
        final adapter = providers[index];
        for (final song in result.tracks) {
          if (song.platformId != adapter.id || song.songId.isEmpty) continue;
          final score = matchScore(original, song);
          if (score == 0 || (!useTitleQuery && score == 1)) continue;
          matches.add((
            track: song,
            source: adapter,
            vipAccount: adapter.currentAccount?.isVip == true,
          ));
        }
      }
      matches.sort((a, b) {
        final ranking = compareMatches(original, a.track, b.track);
        if (ranking != 0) return ranking;
        if (a.vipAccount != b.vipAccount) return a.vipAccount ? -1 : 1;
        return a.track.uniqueKey.compareTo(b.track.uniqueKey);
      });
      for (final match in matches) {
        if (cancel.isCancelled) throw cancel.cancelError!;
        if (!tried.add(match.track.uniqueKey)) {
          continue;
        }
        try {
          final platform = match.track.platformId;
          final resolved = await _resolvePlatform(
            match.source,
            match.track,
            quality,
            cancel,
          );
          if (resolved.stream != null) {
            offered.add(platform);
            yield (
              track: match.track,
              reference: match.track.durationMs > 0 || original.durationMs <= 0
                  ? match.track
                  : original,
              stream: resolved.stream!,
            );
          } else {
            errors[platform] = resolved.failure ?? '平台返回的音频格式或地址不可用';
          }
        } on DownloadSourceUnavailable catch (error) {
          errors[match.track.platformId] = error.message;
        } on PlatformException catch (error) {
          errors[match.track.platformId] = error.message;
        } on TimeoutException {
          errors[match.track.platformId] = '获取音源超时';
        } on DioException catch (error) {
          if (CancelToken.isCancel(error)) rethrow;
          errors[match.track.platformId] = '获取音源时连接平台失败';
        }
      }
    }
    for (final (index, provider) in providers.indexed) {
      if (offered.contains(provider.id)) continue;
      onFallbackReason?.call(
        provider.id,
        errors[provider.id] ?? results[index].failure ?? '未找到可下载的匹配歌曲',
      );
    }
  }

  Future<({ResolvedMediaStream? stream, String? failure})> _resolvePlatform(
    MusicPlatformAdapter adapter,
    Track track,
    AudioQuality quality,
    CancelToken cancel,
  ) async {
    String? failure;

    void recordError(Object error) {
      if (error is DownloadSourceUnavailable) {
        failure = error.message;
      } else if (error is TimeoutException) {
        failure = '获取音源超时';
      } else if (error is DioException) {
        if (CancelToken.isCancel(error)) throw error;
        failure = '连接${adapter.displayName}获取音源失败';
      } else if (error is PlatformException) {
        final message = error.message.trim();
        failure = message.isNotEmpty
            ? message
            : '${adapter.displayName}未提供可用的完整音源';
      } else {
        failure = '${adapter.displayName}未提供可用的完整音源';
      }
    }

    if (cancel.isCancelled) throw cancel.cancelError!;
    try {
      final stream = await _wait(
        adapter.resolveTrackStream(track, quality).timeout(_timeout),
        cancel,
      );
      final valid = _validateStream(stream, allowDecryptKey: true);
      if (valid != null) return (stream: valid, failure: null);
      failure = '平台返回的音频格式或地址不可用';
    } on VerificationRequiredException {
      rethrow;
    } catch (error) {
      recordError(error);
    }

    // Download-specific endpoints remain a supplement for platforms that have
    // them. The playback stream above is always attempted first so platform
    // accounts that can play a track can download it normally.
    if (adapter is AuthorizedDownloadSource) {
      final source = adapter as AuthorizedDownloadSource;
      if (source.canResolveDownloads) {
        try {
          final stream = await _resolve(source, track, quality, cancel);
          if (stream != null) return (stream: stream, failure: null);
          failure ??= '平台返回的音频格式或地址不可用';
        } on VerificationRequiredException {
          rethrow;
        } catch (error) {
          recordError(error);
        }
      }
    }
    return (stream: null, failure: failure);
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
    return _validateStream(stream, allowDecryptKey: false);
  }

  ResolvedMediaStream? _validateStream(
    ResolvedMediaStream stream, {
    required bool allowDecryptKey,
  }) {
    final uri = Uri.tryParse(stream.url);
    if (stream.isTrial) throw DownloadSourceUnavailable('原平台仅提供试听片段');
    if ((!allowDecryptKey && stream.decryptKey != null) ||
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

  Future<_CatalogueSearch> _search(
    MusicPlatformAdapter adapter,
    String keyword,
  ) {
    final key = [
      adapter.id,
      adapter.currentAccount?.userId,
      keyword,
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
        final tracks = await adapter
            .searchTracks(keyword, pageSize: 10)
            .timeout(_timeout);
        return (tracks: tracks, failure: null);
      } catch (error) {
        _searches.remove(key);
        final failure = switch (error) {
          TimeoutException() => '搜索超时',
          DioException() when error.response?.statusCode != null =>
            '搜索接口返回 HTTP ${error.response!.statusCode}',
          DioException() => '搜索时连接平台失败',
          _ => '无法读取平台搜索结果',
        };
        return (tracks: <Track>[], failure: failure);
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

  static int matchScore(Track original, Track candidate) {
    if (candidate.isTrialOnly) return 0;
    final title = _title(original.title);
    final sameTitle = title.isNotEmpty && title == _title(candidate.title);
    if (!sameTitle) {
      final base = _baseTitle(original.title);
      if (base.isEmpty || base != _baseTitle(candidate.title)) return 0;
    }
    final artists = _artists(original.artists);
    final other = _artists(candidate.artists);
    if (!artists.any(other.contains)) return 1;
    if (!sameTitle) return 2;
    return artists.length == other.length && artists.containsAll(other) ? 4 : 3;
  }

  static int compareMatches(Track original, Track left, Track right) {
    final score = matchScore(
      original,
      right,
    ).compareTo(matchScore(original, left));
    if (score != 0) return score;
    final album = _title(original.album);
    if (album.isNotEmpty) {
      final leftSameAlbum = _title(left.album) == album;
      final rightSameAlbum = _title(right.album) == album;
      if (leftSameAlbum != rightSameAlbum) return leftSameAlbum ? -1 : 1;
    }
    final leftHasDuration = left.durationMs > 0;
    final rightHasDuration = right.durationMs > 0;
    if (leftHasDuration != rightHasDuration) return leftHasDuration ? -1 : 1;
    if (!leftHasDuration || original.durationMs <= 0) return 0;
    return (original.durationMs - left.durationMs).abs().compareTo(
      (original.durationMs - right.durationMs).abs(),
    );
  }

  static final _punctuation = RegExp(r'[\s\p{Punctuation}]+', unicode: true);
  static String _title(String value) {
    final ascii = String.fromCharCodes(
      value.runes.map(
        (rune) => rune >= 0xff01 && rune <= 0xff5e ? rune - 0xfee0 : rune,
      ),
    );
    return ascii.toLowerCase().replaceAll(_punctuation, '');
  }

  static final _versionSuffix = RegExp(
    r'(?:\s*[（(\[【]\s*(?:live|remix|original mix|radio edit|acoustic|cover|remaster(?:ed)?|现场|翻唱|混音|重制)[^）)\]】]*[）)\]】]|\s+[-–—]\s+(?:live|remix|original mix|radio edit|acoustic|cover|remaster(?:ed)?|现场|翻唱|混音|重制).*)\s*$',
    caseSensitive: false,
  );

  static String _baseTitle(String title) {
    while (_versionSuffix.hasMatch(title)) {
      title = title.replaceFirst(_versionSuffix, '');
    }
    return _title(title);
  }

  static Set<String> _artists(Iterable<String> artists) => artists
      .expand((name) => name.split(RegExp(r'\s*(?:/|、|＆|,|，|;|；)\s*')))
      .map(_title)
      .where((name) => name.isNotEmpty)
      .toSet();
}
