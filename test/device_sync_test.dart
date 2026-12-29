import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:m3e_collection/m3e_collection.dart';
import 'package:flutter/material.dart';
import 'package:music_sync/app/app_state.dart';
import 'package:music_sync/main.dart';
import 'package:music_sync/ui/home_shell.dart';
import 'package:music_sync/core/services/config_store.dart';
import 'package:music_sync/ui/screens/device_library_page.dart';
import 'package:music_sync/ui/screens/sync_manager_screen.dart';
import 'package:music_sync/core/models/audio_quality.dart';
import 'package:music_sync/core/models/audio_length.dart';
import 'package:music_sync/core/models/app_settings.dart';
import 'package:music_sync/core/models/download_task.dart';
import 'package:music_sync/core/models/playlist.dart';
import 'package:music_sync/core/models/platform_account.dart';
import 'package:music_sync/core/models/sync_target.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/platform/music_platform.dart';
import 'package:music_sync/core/platform/platform_registry.dart';
import 'package:music_sync/core/services/device_manifest.dart';
import 'package:music_sync/core/services/device_health.dart';
import 'package:music_sync/core/services/sync_log.dart';
import 'package:music_sync/core/services/device_storage.dart';
import 'package:music_sync/core/services/device_sync_batch.dart';
import 'package:music_sync/core/services/device_sync_service.dart';
import 'package:music_sync/core/services/download_manager.dart';
import 'package:music_sync/core/services/download_sources.dart';
import 'package:music_sync/platforms/kuwo/kuwo_platform.dart';
import 'package:music_sync/core/services/metadata_tagger.dart';
import 'package:music_sync/core/services/player_service.dart';
import 'package:music_sync/core/services/song_metadata.dart';

class _Adapter implements MusicPlatformAdapter, AuthorizedDownloadSource {
  @override
  String get id => 'test';
  @override
  PlatformAccount? get currentAccount => null;
  final playlists = <String, List<Track>>{};
  final incomplete = <String>{};
  Future<void>? playlistGate;
  ResolvedMediaStream? mediaStream;
  int resolveTrackStreamCalls = 0;

  @override
  Future<PlaylistDetail> getPlaylistDetail(String playlistId) async {
    await playlistGate;
    final tracks = playlists[playlistId];
    if (tracks == null) throw PlatformException('需要登录');
    return PlaylistDetail(
      summary: _playlist(playlistId),
      tracks: tracks,
      isComplete: !incomplete.contains(playlistId),
    );
  }

  @override
  Future<String?> fetchLyrics(Track track) async => null;

  @override
  bool get canResolveDownloads => true;

  @override
  Future<ResolvedMediaStream> resolveDownloadStream(
    Track track,
    AudioQuality quality,
  ) => resolveTrackStream(track, quality);

  @override
  Future<ResolvedMediaStream> resolveTrackStream(
    Track track,
    AudioQuality requestedQuality,
  ) async {
    resolveTrackStreamCalls++;
    final stream = mediaStream;
    if (stream == null) {
      throw PlatformException('测试未配置音频流');
    }
    return stream;
  }

  @override
  Future<String> postProcessDownloadedFile(
    String rawFilePath,
    Track track,
    ResolvedMediaStream stream,
  ) async {
    return rawFilePath;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _DownloadCatalog extends _Adapter {
  _DownloadCatalog(this.id);
  @override
  final String id;
  @override
  PlatformCapabilities get capabilities => const PlatformCapabilities();
  final songs = <Track>[];
  final downloadUrls = <String>[];
  final searchKeywords = <String>[];
  final songsByKeyword = <String, List<Track>>{};
  final unavailableSongs = <String>{};
  int searches = 0;
  final lyricRequests = <String>[];
  String? lyricResult;
  bool allowDownloads = true;

  @override
  bool get canResolveDownloads => allowDownloads;

  @override
  Future<String?> fetchLyrics(Track track) async {
    lyricRequests.add(track.songId);
    return lyricResult;
  }

  @override
  Future<List<Track>> searchTracks(
    String keyword, {
    int page = 1,
    int pageSize = 30,
  }) async {
    searches++;
    searchKeywords.add(keyword);
    return songsByKeyword[keyword] ?? songs;
  }

  @override
  Future<ResolvedMediaStream> resolveDownloadStream(
    Track track,
    AudioQuality quality,
  ) async {
    downloadUrls.add(track.songId);
    if (unavailableSongs.contains(track.songId)) throw DownloadSourceUnavailable('没有完整音源');
    return ResolvedMediaStream(
      url: 'https://alternate.invalid/${track.songId}.mp3',
      extension: '.mp3',
      actualQuality: AudioQuality.standard,
    );
  }
}

class _StreamOnlyCatalog implements MusicPlatformAdapter {
  _StreamOnlyCatalog(this.id);

  @override
  final String id;
  int lookups = 0;
  bool failLookup = false;

  @override
  String get displayName => '汽水流媒体测试';
  @override
  String get shortName => '汽水测试';
  @override
  IconData get icon => Icons.music_note_rounded;
  @override
  Color get accentColor => const Color(0xFF00BFA5);
  @override
  String get loginHint => '';
  @override
  PlatformCapabilities get capabilities => const PlatformCapabilities();
  @override
  PlatformAccount? get currentAccount => null;

  @override
  Future<ResolvedMediaStream> resolveTrackStream(
    Track track,
    AudioQuality requestedQuality,
  ) async {
    lookups++;
    if (failLookup) throw PlatformException('汽水流媒体暂时不可用');
    return ResolvedMediaStream(
      url: 'https://stream.invalid/${track.songId}.m4a',
      extension: '.m4a',
      actualQuality: AudioQuality.high,
      decryptKey: 'stream-auth',
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _SodaCatalogueOnly extends _DownloadCatalog {
  _SodaCatalogueOnly() : super('soda');
  @override
  bool get canResolveDownloads => false;
}

class _StagedScanFolder extends DeviceFolder {
  _StagedScanFolder(super.location, {this.blockedChild});
  final _StagedScanFolder? blockedChild;
  final allowFinish = Completer<void>();

  @override
  Stream<DeviceEntry> entries() async* {
    final child = blockedChild;
    if (child != null) {
      yield* super.entries().where((entry) => !entry.directory);
      yield DeviceEntry('slow', true, 0, child);
      return;
    }
    for (var i = 0; i < 32; i++) {
      yield DeviceEntry('扫描歌曲 $i.mp3', false, 8192, this);
    }
    await allowFinish.future;
    yield DeviceEntry('最后一首.mp3', false, 8192, this);
  }
}

class _PartialScanFolder extends DeviceFolder {
  const _PartialScanFolder(super.location);

  @override
  Stream<DeviceEntry> entries() async* {
    const error = FileSystemException('read failed', null, OSError('I/O', 5));
    yield DeviceEntry(
      'Android',
      true,
      0,
      DeviceFolder('$location/Android', relativePath: 'Android'),
    );
    yield* Stream<DeviceEntry>.error(
      const DeviceFileReadException('不可读.mp3', error),
    );
    yield DeviceEntry('可读歌曲.mp3', false, 8192, this);
    throw error;
  }
}

class _AudioResponseAdapter implements HttpClientAdapter {
  _AudioResponseAdapter(this.bytes);

  final Uint8List bytes;
  int requestCount = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requestCount++;
    var start = 0;
    final range = options.headers['Range']?.toString();
    if (range != null && range.startsWith('bytes=')) {
      final end = range.substring(6).split('-').first;
      start = int.tryParse(end) ?? 0;
    }
    final chunk = start >= bytes.length
        ? Uint8List(0)
        : Uint8List.sublistView(bytes, start);
    return ResponseBody.fromBytes(
      chunk,
      start > 0 ? 206 : 200,
      headers: {
        Headers.contentLengthHeader: [chunk.length.toString()],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _FullFolder extends DeviceFolder {
  const _FullFolder(super.location);
  @override
  Future<int?> freeSpace() async => 7;
}

class _RejectLyricsPublish extends DeviceFolder {
  const _RejectLyricsPublish(super.location);

  @override
  Future<bool> rename(String from, String to, {bool replace = false}) {
    if (from.endsWith('-new.tmp') && to.endsWith('.lrc')) {
      return Future.value(false);
    }
    return super.rename(from, to, replace: replace);
  }
}

class _RejectMetadataPublish extends DeviceFolder {
  const _RejectMetadataPublish(super.location);

  @override
  Future<bool> rename(String from, String to, {bool replace = false}) {
    if (from.endsWith('-stage.mp3')) {
      throw FileSystemException('provider refused the replacement');
    }
    return super.rename(from, to, replace: replace);
  }
}

class _UnstableReadFolder extends DeviceFolder {
  const _UnstableReadFolder(super.location, this.unstableName);

  final String unstableName;

  @override
  Future<String?> hashOnDisk(
    String name, {
    bool flush = false,
    bool Function()? isCancelled,
  }) async => name == unstableName ? 'different-content' : null;
}

PlaylistSummary _playlist(String id) =>
    PlaylistSummary(platformId: 'test', playlistId: id, title: id);

const _track = Track(
  platformId: 'test',
  songId: '1',
  title: '歌',
  artists: ['歌手'],
);
final _audio = Uint8List.fromList([
  0x49,
  0x44,
  0x33,
  ...List<int>.filled(8192, 7),
]);
final _streamAudio = Uint8List.fromList([
  0xff,
  0xfb,
  0x90,
  0x64,
  ...List<int>.filled(8200, 7),
]);

void main() {
  late Directory temporary;
  late DeviceFolder folder;
  late _Adapter adapter;
  late DeviceSyncService sync;
  late DownloadManager downloads;

  setUp(() async {
    temporary = await Directory.systemTemp.createTemp('music_sync_test_');
    folder = DeviceFolder(
      await Directory('${temporary.path}/device')
          .create()
          .then((dir) => dir.path),
    );
    adapter = _Adapter();
    final registry = PlatformRegistry([adapter]);
    downloads = DownloadManager(registry: registry);
    sync = DeviceSyncService(registry: registry, downloadManager: downloads);
  });

  tearDown(() async {
    downloads.dispose();
    await temporary.delete(recursive: true);
  });

  SyncTarget target(List<String> ids, {bool cleanup = false}) => SyncTarget(
    id: 'folder-id',
    name: '通勤',
    targetPath: folder.location,
    format: DeviceTranscodeFormat.original,
    boundPlaylists: ids.map(_playlist).toList(),
    deleteOrphanedOnDevice: cleanup,
  );

  Future<File> write(String name, List<int> value) =>
      File(folder.filePath(name)).writeAsBytes(value);

  Map<String, dynamic> trackRecord(String file) => {
    'filename': file,
    'format': 'original',
    'size': _audio.length,
    'sha256': sha256.convert(_audio).toString(),
  };

  Future<void> seed({required Map<String, dynamic> tracks}) async {
    await write(
      DeviceManifest.filename,
      utf8.encode(
        jsonEncode({
          'version': 3,
          'ownership_verified': true,
          'tracks': tracks,
          'playlists': [],
        }),
      ),
    );
  }

  for (final scenario in [
    'success',
    'manual edit',
    'publish failure',
    'unsupported GBK',
  ]) {
    test('offline LRC conversion: $scenario', () async {
      final edited = scenario == 'manual edit';
      final failPublish = scenario == 'publish failure';
      final unsupported = scenario == 'unsupported GBK';
      final encoding = unsupported ? LrcEncoding.gbk : LrcEncoding.utf16le;
      const audio = 'test.mp3';
      const name = 'test.lrc';
      final input = utf8.encode(unsupported ? '[00:01]中文🎧\n' : '[00:01]中文\n');
      final actual = edited ? utf8.encode('[00:01]修改\n') : input;
      await write(audio, _audio);
      await write(name, actual);
      adapter.playlists['1'] = [_track];
      await seed(
        tracks: {
          _track.uniqueKey: {
            ...trackRecord(audio),
            'metadata_complete': true,
            'metadata_schema': 1,
            'lyrics_file': {
              'filename': name,
              'size': input.length,
              'sha256': sha256.convert(input).toString(),
            },
          },
        },
      );
      final config = target(['1'])
          .copyWith(downloadLyrics: true, lrcEncoding: encoding);
      expect(SyncTarget.fromJson(config.toJson()).lrcEncoding, encoding);
      final plan = await sync.buildPlan(
        repoRoot: temporary.path,
        target: config,
      );
      expect(plan.needTransferCount, 0);
      expect(plan.lyricTracks, hasLength(1));
      final result = await sync.executeSync(
        repoRoot: temporary.path,
        plan: plan,
        masterQuality: AudioQuality.standard,
        allowNetworkAudio: (_) => false,
        storage: failPublish ? _RejectLyricsPublish(folder.location) : folder,
      );
      if (failPublish || unsupported) {
        expect(result.failedCount, 1);
        if (unsupported) {
          expect(result.failedTracks.single.reason, contains('GBK'));
        }
        expect(await folder.readBytes(name), input);
        expect(
          (await folder.list()).any((entry) => entry.name.endsWith('.tmp')),
          isFalse,
        );
        final retry = await sync.buildPlan(
          repoRoot: temporary.path,
          target: config,
        );
        expect(retry.lyricTracks, hasLength(1));
        return;
      }
      expect(result.failedTracks, isEmpty);
      expect(result.lyricsWrittenCount, edited ? 0 : 1);
      expect(await folder.readBytes(audio), _audio);
      final bytes = (await folder.readBytes(name))!;
      if (edited) {
        expect(bytes, actual);
      } else {
        expect(bytes.take(2), [255, 254]);
        expect(DeviceManifest.decodeText(bytes), '[00:01]中文\r\n');
        final doc = await DeviceManifest.load(folder);
        expect(
          sync.targetFromManifest(folder.location, doc).lrcEncoding,
          LrcEncoding.utf16le,
        );
        expect(
          doc.data['tracks'][_track.uniqueKey]['lyrics_file']['sha256'],
          sha256.convert(bytes).toString(),
        );
      }
      final next = await sync.buildPlan(
        repoRoot: temporary.path,
        target: config,
      );
      expect(next.lyricTracks, isEmpty);
    });
  }

  test('a saved cover remains available for sync checks', () async {
    adapter.playlists['1'] = [_track];
    final existing = await write('wrong-cover.mp3', _audio);
    await seed(tracks: {
      _track.uniqueKey: {
        ...trackRecord('wrong-cover.mp3'),
        'audio_source': {
          'platformId': 'netease',
          'songId': 'different-singer',
          'version': '${_track.title} (Live) · 其他歌手',
        },
      },
    });
    final plan = await sync.buildPlan(repoRoot: temporary.path, target: target(['1']));
    expect(plan.needTransferTracks, isEmpty);
    expect(plan.alreadySyncedCount, 1);
    expect(await existing.readAsBytes(), _audio);
  });

  test('full audit detects same-size replacement, missing file and preview without writing', () async {
    final original = Uint8List.fromList(_audio);
    original[original.length - 1] ^= 1;
    await write('changed.mp3', original);
    await write('clip.mp3', _audio);
    await write('manual.mp3', _audio);
    await seed(
      tracks: {
        'test:1': trackRecord('changed.mp3'),
        'soda:2': {...trackRecord('clip.mp3'), 'durationMs': 161803},
        'test:3': trackRecord('missing.mp3'),
      },
    );
    final doc = await DeviceManifest.load(folder);
    final probe = DownloadManager(
      registry: PlatformRegistry([adapter]),
      probeDuration: (_) async => 30000,
    );
    addTearDown(probe.dispose);
    final result = await inspectDeviceMusic(
      folder: folder,
      document: doc,
      downloads: probe,
      token: SyncCancelToken(),
      progress: (_) {},
      decode: (_) async => true,
    );
    expect(result.checked, 3);
    expect(result.issues['试听片段'], ['clip.mp3']);
    expect(result.issues['文件内容与同步记录不符'], ['changed.mp3']);
    expect(result.issues['文件丢失'], ['missing.mp3']);
    expect(result.replace, {'test:1', 'test:3', 'soda:2'});
    expect((await DeviceManifest.load(folder)).revision, doc.revision);
    expect(await File(folder.filePath('manual.mp3')).readAsBytes(), _audio);
  });

  test('recheck file changed after audit even when the original timestamp was trusted', () async {
    final file = await write('a.mp3', _audio);
    adapter.playlists['one'] = [_track];
    final stamp = (await file.stat()).modified.millisecondsSinceEpoch;
    await seed(
      tracks: {
        _track.uniqueKey: {...trackRecord('a.mp3'), 'verified_mtime_ms': stamp},
      },
    );
    final doc = await DeviceManifest.load(folder);
    final report = await inspectDeviceMusic(
      folder: folder,
      document: doc,
      downloads: downloads,
      token: SyncCancelToken(),
      progress: (_) {},
      decode: (_) async => true,
    );
    expect(report.verified[_track.uniqueKey], stamp);
    final other = Uint8List.fromList(_audio);
    other.last ^= 1;
    await file.writeAsBytes(other);
    await file.setLastModified(
      DateTime.fromMillisecondsSinceEpoch(stamp + 5000),
    );
    final plan = await sync.buildPlan(
      repoRoot: temporary.path,
      target: target(['one']),
      storage: folder,
      expectedManifest: doc,
      repair: report,
    );
    expect(plan.needTransferTracks, [_track]);
    expect(plan.missingMetadataTracks, isEmpty);
    expect(await file.readAsBytes(), other);
  });

  test('metadata caches misses until explicit retry and keeps trusted year and track number', () async {
    final sources = SongMetadataSources();
    var calls = 0;
    Future<String?> source() async {
      calls++;
      return null;
    }

    await sources.resolve(_track, originalLyrics: source, needLyrics: true);
    await sources.resolve(_track, originalLyrics: source, needLyrics: true);
    expect(calls, 1);
    sources.invalidate(_track);
    await sources.resolve(_track, originalLyrics: source, needLyrics: true);
    expect(calls, 2);
    final tagged = Track.fromJson({
      ..._track.toJson(),
      'extra': {'year': 1999, 'trackNumber': 4},
    });
    final file = await write('tags.mp3', _streamAudio);
    await MetadataTagger.embedMetadata(
      filePath: file.path,
      track: tagged,
      fillMissingOnly: true,
    );
    final first = await file.readAsBytes();
    expect(latin1.decode(first), contains('TYER'));
    expect(latin1.decode(first), contains('TRCK'));
    final conflicting = Track.fromJson({
      ..._track.toJson(),
      'extra': {'year': 2001, 'trackNumber': 7},
    });
    await MetadataTagger.embedMetadata(
      filePath: file.path,
      track: conflicting,
      fillMissingOnly: true,
    );
    expect(await file.readAsBytes(), first);
  });

  test(
    'queued playback overtakes directory reads without overlapping them',
    () async {
      final queue = DeviceReadQueue();
      final gate = Completer<void>();
      final order = <int>[];
      final first = queue.run(() async {
        await gate.future;
        order.add(1);
      });
      final second = queue.run(() async => order.add(2));
      final urgent = queue.run(() async => order.add(3), playback: true);
      expect(order, isEmpty);
      gate.complete();
      await Future.wait([first, second, urgent]);
      expect(order, [1, 3, 2]);
    },
  );

  test(
    'diagnostics exclude identifiable paths, session data and source URLs',
    () async {
      final file = File('${temporary.path}/session.log');
      final log = SyncLog(file, verbose: true);
      log.event('track.stage', {
        'phase': 'prepare',
        'track': 'private-song',
        'folder': 'private-folder',
        'cookie': 'private-cookie',
        'url': 'https://example.invalid/private',
        'elapsedMs': 42,
      });
      await log.close();
      for (final data in [jsonEncode(log.recent), await file.readAsString()]) {
        expect(data, isNot(contains('private')));
        expect(data, contains('42'));
      }
    },
  );

  test('diagnostic files rotate and close drains accepted events', () async {
    final file = File('${temporary.path}/bounded.jsonl');
    final log = SyncLog(file, verbose: true, maxFileBytes: 1024);
    for (var i = 0; i < 200; i++) {
      log.event('test.event', {'elapsedMs': i});
    }
    await log.close();
    expect(await file.length(), lessThanOrEqualTo(1024));
    final backup = File('${file.path}.1');
    expect(await backup.length(), lessThanOrEqualTo(1024));
    final rows = (await file.readAsLines())
        .map((line) => jsonDecode(line))
        .toList();
    expect(rows.last['elapsedMs'], 199);
    expect(log.recent.length, 200);
  });

  test('folder resume checks identity, format, binding and ignores refreshed snapshots', () {
    final data = {
      'target_id': 'one',
      'format': 'original',
      'playlists': [_playlist('demo').toJson()],
    };
    final doc = DeviceManifest(data, 'first');
    bool matches(Map<String, dynamic> change) =>
        sameFolderRules(doc, DeviceManifest({...data, ...change}, 'second'));
    expect(matches({'tracks': {}}), isTrue);
    expect(matches({'target_id': 'two'}), isFalse);
    expect(matches({'format': 'mp3_192'}), isFalse);
    expect(
      matches({
        'playlists': [_playlist('different').toJson()],
      }),
      isFalse,
    );
  });

  test(
    'batch pause does not block the other folder, stop wakes the waiting queue',
    () async {
      adapter.playlists['ok'] = [_track];
      await sync.saveFolderConfig(
        target(['ok']),
        const DeviceManifest({}, null),
        storage: folder,
      );
      final doc = await DeviceManifest.load(folder);
      final queue = FolderQueue();
      final cancel = SyncCancelToken();
      var paused = false;
      queue.addListener(() {
        if (queue.running && !paused) {
          paused = true;
          queue.setStateFor(queue.items.first, FolderJobState.paused);
        }
      });
      final other = DeviceFolder(
        (await Directory('${temporary.path}/other').create()).path,
      );
      await File(other.filePath(DeviceManifest.filename))
          .writeAsString(jsonEncode(doc.data));
      final results = await syncDeviceFolders(
        service: sync,
        selections: [
          (folder: folder, document: doc),
          (folder: other, document: await DeviceManifest.load(other)),
        ],
        settings: AppSettings(repositoryDirectory: temporary.path),
        token: cancel,
        queue: queue,
        planOnly: false,
        onProgress: (progress) {
          if (progress.stage == '任务已暂停') scheduleMicrotask(cancel.cancel);
        },
      ).timeout(const Duration(seconds: 5));
      expect(results.first.state, FolderJobState.stopped);
      expect(results.last.plan, isNotNull);
      expect(queue.running, isFalse);
    },
  );

  test(
    'metadata merge keeps original timestamp when translation is disabled',
    () {
      const sample = '[00:02.00]B\n[00:01.00]A\n[00:01.000]译文';
      expect(
        SongMetadataSources.combineLyrics(sample, translations: false),
        '[00:01.00]A\n[00:02.00]B',
      );
      expect(
        SongMetadataSources.combineLyrics(sample, translations: true),
        contains('A\n[00:01.000]译文'),
      );
    },
  );

  test(
    'batch checks multiple folders and keeps syncing when one cannot be read',
    () async {
      adapter.playlists['ok'] = [_track];
      final cache = await sync.mastersDir(temporary.path).create();
      final cached = await File('${cache.path}/原始 [test_1].mp3')
          .writeAsBytes(_streamAudio);
      Future<DeviceSyncSelection> makeFolder(
        String name,
        String playlist,
      ) async {
        final path = await Directory('${temporary.path}/$name').create();
        final storage = await DeviceFolder.openLocal(path.path);
        await File(storage.filePath(DeviceManifest.filename)).writeAsString(
          jsonEncode({
            'version': 3,
            'name': name,
            'format': 'original',
            'playlists': [_playlist(playlist).toJson()],
            'tracks': {},
          }),
        );
        return (folder: storage, document: await DeviceManifest.load(storage));
      }

      final selections = [
        await makeFolder('第一个', 'ok'),
        await makeFolder('无法读取', 'unavailable'),
        await makeFolder('第二个', 'ok'),
      ];
      final results = await syncDeviceFolders(
        service: sync,
        selections: selections,
        settings: AppSettings(repositoryDirectory: temporary.path),
        token: SyncCancelToken(),
        planOnly: false,
        onProgress: (_) {},
      );
      expect(results[0].result?.copiedCount, 1);
      expect(results[1].error, isNotNull);
      expect(
        results[2].result?.copiedCount,
        1,
        reason: results[2].result?.failedTracks.toString(),
      );
      expect(await cached.exists(), isTrue);
      expect(adapter.resolveTrackStreamCalls, 0);
    },
  );

  test(
    'stopping a check returns while the online playlist is still loading',
    () async {
      final loading = Completer<void>();
      adapter.playlistGate = loading.future;
      adapter.playlists['waiting'] = [_track];
      final checkingPlaylist = Completer<void>();
      final token = SyncCancelToken();
      final plan = sync.buildPlan(
        repoRoot: temporary.path,
        target: target(['waiting']),
        cancelToken: token,
        onProgress: (progress) {
          if (progress.currentItem == 'waiting' &&
              !checkingPlaylist.isCompleted) {
            expect(progress.phase, SyncProgressPhase.checking);
            checkingPlaylist.complete();
          }
        },
      );
      final stopped = expectLater(plan, throwsA(isA<SyncCancelledException>()));
      await checkingPlaylist.future;
      token.cancel();
      try {
        await stopped.timeout(const Duration(seconds: 2));
      } finally {
        loading.complete();
      }
      expect(await folder.size(DeviceManifest.filename), isNull);
    },
  );

  test('UTF-8 BOM and UTF-16 old manifests upgrade only when saved', () async {
    final json = jsonEncode({
      'version': 2,
      'name': '通勤 🚇',
      'target_id': 'old-id',
      'format': 'original',
      'playlists': [_playlist('1').toJson()],
      'tracks': {'test:1': trackRecord('旧 երգ.mp3')},
    });
    final utf16 = [
      0xff,
      0xfe,
      for (final unit in json.codeUnits) ...[unit & 255, unit >> 8],
    ];
    await write(DeviceManifest.filename, utf16);
    final old = await sync.readManifest(folder.location);
    expect(old.data['name'], '通勤 🚇');
    expect(await folder.readBytes(DeviceManifest.filename), utf16);
    await write('旧 երգ.mp3', _audio);
    adapter.playlists['1'] = [_track];
    final existing = sync.targetFromManifest(folder.location, old);
    final diff = await sync.buildPlan(
      repoRoot: temporary.path,
      target: existing,
    );
    expect(diff.needTransferCount, 0);
    await sync.executeSync(
      repoRoot: temporary.path,
      plan: diff,
      masterQuality: AudioQuality.standard,
    );
    final upgraded = await sync.readManifest(folder.location);
    expect(upgraded.schema, 3);
    expect(upgraded.data['target_id'], 'old-id');
    expect(upgraded.data['playlists'][0]['track_ids'], ['test:1']);
    expect(await folder.readBytes('${DeviceManifest.filename}.v2.bak'), utf16);
    await write(DeviceManifest.filename, [
      0xef,
      0xbb,
      0xbf,
      ...utf8.encode(json),
    ]);
    expect((await sync.readManifest(folder.location)).data['name'], '通勤 🚇');
  });

  test('recover reordered playlists with escaped titles and truncated track map', () async {
    const broken =
        r'{"version":3,"playlists":[{"title":"城市 \"夜\"","track_ids":["test:1"],"playlistId":"1","platformId":"test"}],"tracks":{"test:1":{"filename":"乐曲.mp3","size":400},"test:2":{"filename":"in';
    await write(DeviceManifest.filename, utf8.encode(broken));
    final document = await sync.readManifest(folder.location);
    expect(document.recovered, isTrue);
    expect(document.data['playlists'][0]['title'], '城市 "夜"');
    expect(document.data['tracks'].keys, ['test:1']);
    await sync.saveFolderConfig(
      sync.targetFromManifest(folder.location, document),
      document,
    );
    expect(
      utf8.decode(
        (await folder.readBytes('${DeviceManifest.filename}.damaged.bak'))!,
      ),
      broken,
    );
  });

  testWidgets(
    'device page scans the folder, displays playlists and bookmarks locally',
    (tester) async {
      late AppState app;
      await tester.runAsync(() async {
        app = AppState(
          configStore: ConfigStore(
            baseDirectory: await Directory('${temporary.path}/config').create(),
          ),
        );
        await app.init();
        await write('手动拖入.mp3', _audio);
        await write(
          DeviceManifest.filename,
          utf8.encode(
            jsonEncode({
              'version': 3,
              'name': '设备同步规则',
              'tracks': {'test:1': trackRecord('手动拖入.mp3')},
              'playlists': [
                {
                  'platformId': 'netease',
                  'playlistId': '123',
                  'title': '盘上歌单',
                  'track_ids': ['test:1'],
                },
              ],
            }),
          ),
        );
      });
      await tester.runAsync(() async {
        await tester.pumpWidget(MusicSyncApp(appState: app));
        Navigator.of(tester.element(find.byType(HomeShell))).push<void>(
          MaterialPageRoute<void>(
            builder: (_) => SyncManagerScreen(
              appState: app,
              pickDevice: (_) async => (root: folder, name: '测试随身听'),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 450));
        final screen = find.byType(SyncManagerScreen).last;
        final route = ModalRoute.of(tester.element(screen));
        await tester.tap(find.text('打开随身听').last);
        await tester.pump();
        expect(route?.isCurrent, isTrue);
        expect(
          find.descendant(of: screen, matching: find.byType(DeviceLibraryView)),
          findsOneWidget,
        );
        for (
          var attempt = 0;
          attempt < 30 && find.text('盘上歌单').evaluate().isEmpty;
          attempt++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
          await tester.pump();
        }
      });
      expect(find.text('盘上歌单'), findsOneWidget);
      expect(find.text('设备已有 1 / 1 首'), findsOneWidget);
      app.setSyncChecking('fixture', '正在检查歌单和设备文件');
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      expect(find.byTooltip('停止检查'), findsOneWidget);
      expect(
        tester
            .widget<ButtonM3E>(
              find.ancestor(
                of: find.text('切换设备'),
                matching: find.byType(ButtonM3E),
              ),
            )
            .onPressed,
        isNull,
      );
      expect(find.text('添加歌单'), findsNothing);
      expect(find.byIcon(Icons.manage_search_rounded), findsOneWidget);
      expect(find.textContaining('0 / 1'), findsNothing);
      app.updateSyncProgress(
        const SyncProgress(
          stage: '正在写入随身听',
          completed: 1,
          total: 3,
          currentItem: '短歌名',
          downloadBytesPerSecond: 1024,
          transferBytesPerSecond: 2048,
          itemProgress: .4,
        ),
      );
      await tester.pump();
      final playlistTop = tester.getTopLeft(find.text('盘上歌单')).dy;
      expect(find.text('下载 1.0 KB/s'), findsOneWidget);
      expect(find.text('写入 2.0 KB/s'), findsOneWidget);
      expect(find.text('当前歌曲 40%'), findsOneWidget);
      app.updateSyncProgress(
        SyncProgress(
          stage: '正在校验设备文件',
          completed: 2,
          total: 3,
          currentItem: '非常长的歌曲名称' * 12,
        ),
      );
      await tester.pump();
      expect(tester.getTopLeft(find.text('盘上歌单')).dy, playlistTop);
      app.hideSyncCheckProgress();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('正在检查歌单和设备文件'), findsNothing);
      expect(app.isSyncing, isTrue);
      app.clearSyncChecking();
      await tester.pump();

      await tester.tap(find.byTooltip('随身听同步使用说明'));
      await tester.pumpAndSettle();
      expect(find.text('随身听同步 · 使用说明'), findsOneWidget);
      expect(find.text('请保留同步清单'), findsOneWidget);
      await tester.tap(find.text('明白了'));
      await tester.pumpAndSettle();

      await tester.runAsync(() async {
        await tester.tap(find.byTooltip('收藏在线歌单'));
        final bookmarks = File(
          '${temporary.path}/config/bookmarked_playlists.json',
        );
        for (
          var attempt = 0;
          attempt < 50 && !await bookmarks.exists();
          attempt++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
      });
      expect(app.bookmarkedPlaylists.single.title, '盘上歌单');
      expect(find.byTooltip('检查并同步'), findsOneWidget);
      await tester.tap(find.text('添加歌单'));
      await tester.pumpAndSettle();
      final destination = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('设备同步规则'),
      );
      expect(destination, findsOneWidget);
      expect(find.text('选择其他文件夹'), findsOneWidget);
      await tester.runAsync(() async {
        await tester.tap(destination);
        for (
          var attempt = 0;
          attempt < 40 && find.text('选择要同步的歌单').evaluate().isEmpty;
          attempt++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
          await tester.pump(const Duration(milliseconds: 20));
        }
      });
      expect(find.text('选择要同步的歌单'), findsOneWidget);
      await tester.tap(find.text('取消').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('选择要同步的歌单'), findsNothing);
      await tester.tap(find.text('设备音乐'));
      await tester.pumpAndSettle();
      expect(find.text('手动拖入'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      app.dispose();
    },
  );

  testWidgets('desktop opens the built-in chooser before the system picker', (
    tester,
  ) async {
    late AppState app;
    await tester.runAsync(() async {
      app = AppState(
        configStore: ConfigStore(
          baseDirectory: await Directory('${temporary.path}/picker-config')
              .create(),
        ),
      );
      await app.init();
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: SyncManagerScreen(appState: app)),
      ),
    );
    await tester.tap(find.text('打开随身听'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('选择设备'), findsOneWidget);
    expect(find.text('使用系统文件选择器'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('打开随身听'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    app.dispose();
  });

  testWidgets(
    'migrated playlists show recorded audio and empty playlists offer sync',
    (tester) async {
      late AppState app;
      late List<int> original;
      await tester.runAsync(() async {
        app = AppState(
          configStore: ConfigStore(
            baseDirectory: await Directory('${temporary.path}/legacy-playback')
                .create(),
          ),
        );
        await app.init();
        await write('旧歌曲.mp3', _audio);
        await write('手动拖入.mp3', _audio);
        original = utf8.encode(
          jsonEncode({
            'version': 3,
            'name': '旧目录',
            'playlists': [
              {'platformId': 'netease', 'playlistId': '1', 'title': '迁移歌单'},
            ],
            'tracks': {
              'netease:1': {...trackRecord('旧歌曲.mp3'), 'title': '清单里的旧歌曲'},
              'netease:2': trackRecord('已移除的文件.mp3'),
            },
          }),
        );
        await write(DeviceManifest.filename, original);
        final empty = await Directory('${folder.location}/empty').create();
        await File('${empty.path}/${DeviceManifest.filename}').writeAsString(
          jsonEncode({
            'version': 3,
            'name': '新目录',
            'playlists': [
              {'platformId': 'netease', 'playlistId': '2', 'title': '新歌单'},
            ],
            'tracks': {},
          }),
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: DeviceLibraryView(
                app: app,
                root: folder,
                name: '测试随身听',
                editConfig: (_, _, _, {required addPlaylist}) async => false,
                onSwitchDevice: () {},
                onHelp: () {},
                onScanComplete: (_) async => [],
              ),
            ),
          ),
        );
        for (
          var tries = 0;
          tries < 45 && find.text('新歌单').evaluate().isEmpty;
          tries++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
          await tester.pump(const Duration(milliseconds: 20));
        }
      });

      expect(find.text('文件夹已同步 1 首 · 待补歌单顺序'), findsOneWidget);
      await tester.tap(find.text('迁移歌单'));
      await tester.pumpAndSettle();
      expect(find.text('清单里的旧歌曲'), findsOneWidget);
      expect(find.text('手动拖入'), findsNothing);
      expect(find.text('播放文件夹歌曲'), findsOneWidget);
      expect(find.text('播放歌单'), findsNothing);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('新歌单'));
      await tester.pumpAndSettle();
      expect(find.textContaining('这份歌单还没有可播放的设备曲目'), findsOneWidget);
      expect(find.text('检查并同步'), findsOneWidget);
      await tester.runAsync(
        () async =>
            expect(await folder.readBytes(DeviceManifest.filename), original),
      );
      await tester.pumpWidget(const SizedBox());
      app.dispose();
    },
  );

  testWidgets('partial scan keeps songs and config and exposes its errors', (
    tester,
  ) async {
    late AppState app;
    await tester.runAsync(() async {
      app = AppState(
        configStore: ConfigStore(
          baseDirectory: await Directory('${temporary.path}/partial-scan')
              .create(),
        ),
      );
      await app.init();
      for (final path in ['Android/data/应用私有.mp3', 'Android/media/公开音乐.mp3']) {
        final file = File('${folder.location}/$path');
        await file.parent.create(recursive: true);
        await file.writeAsBytes(_audio);
      }
      await write(
        DeviceManifest.filename,
        utf8.encode(
          jsonEncode({
            'version': 3,
            'name': '从路径读取的配置',
            'tracks': {},
            'playlists': [
              {'platformId': 'netease', 'playlistId': '1', 'title': '仍可浏览的歌单'},
            ],
          }),
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DeviceLibraryView(
              app: app,
              root: _PartialScanFolder(folder.location),
              name: '部分可读设备',
              editConfig: (_, _, _, {required addPlaylist}) async => false,
              onSwitchDevice: () {},
              onHelp: () {},
              onScanComplete: (_) async => [],
            ),
          ),
        ),
      );
      for (
        var attempt = 0;
        attempt < 80 && find.byTooltip('重新扫描').evaluate().isEmpty;
        attempt++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
        await tester.pump(const Duration(milliseconds: 20));
      }
    });
    expect(find.byTooltip('重新扫描'), findsOneWidget);
    expect(find.text('仍可浏览的歌单'), findsOneWidget);
    expect(find.text('目录未完整读取 · 暂无法确认设备曲目'), findsOneWidget);
    expect(find.byTooltip('检查并同步'), findsNothing);
    await tester.tap(find.text('1 个文件夹未完整读取'));
    await tester.pumpAndSettle();
    expect(find.textContaining('不可读.mp3'), findsOneWidget);
    expect(find.textContaining('目录列表'), findsOneWidget);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('设备音乐'));
    await tester.pumpAndSettle();
    expect(find.text('可读歌曲'), findsOneWidget);
    expect(find.text('公开音乐'), findsOneWidget);
    expect(find.text('应用私有'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    app.dispose();
  });

  testWidgets('device music appears before the scan completes', (tester) async {
    final staged = _StagedScanFolder(folder.location);
    late AppState app;
    await tester.runAsync(() async {
      app = AppState(
        configStore: ConfigStore(
          baseDirectory: await Directory('${temporary.path}/streaming-scan')
              .create(),
        ),
      );
      await app.init();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DeviceLibraryView(
              app: app,
              root: staged,
              name: '扫描设备',
              editConfig: (_, _, _, {required addPlaylist}) async => false,
              onSwitchDevice: () {},
              onHelp: () {},
              onScanComplete: (_) async => [],
            ),
          ),
        ),
      );
      await tester.tap(find.text('设备音乐'));
      for (
        var attempt = 0;
        attempt < 45 && find.text('扫描歌曲 0').evaluate().isEmpty;
        attempt++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(find.text('扫描歌曲 0'), findsOneWidget);
      expect(find.byTooltip('停止扫描'), findsOneWidget);
      expect(find.text('最后一首'), findsNothing);
      staged.allowFinish.complete();
      for (
        var attempt = 0;
        attempt < 45 && find.byTooltip('重新扫描').evaluate().isEmpty;
        attempt++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
        await tester.pump(const Duration(milliseconds: 20));
      }
    });
    expect(find.byTooltip('重新扫描'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    app.dispose();
  });

  testWidgets('sync can stop an unfinished scan before touching the device', (
    tester,
  ) async {
    final slow = _StagedScanFolder('${folder.location}/slow');
    final root = _StagedScanFolder(folder.location, blockedChild: slow);
    await tester.runAsync(() async {
      final app = AppState(
        configStore: ConfigStore(
          baseDirectory: await Directory('${temporary.path}/scan-handoff')
              .create(),
        ),
      );
      await app.init();
      await write(
        DeviceManifest.filename,
        utf8.encode(
          jsonEncode({
            'version': 3,
            'name': '已读完的文件夹',
            'tracks': {},
            'playlists': [
              {'platformId': 'netease', 'playlistId': '1', 'title': '已找到的歌单'},
            ],
          }),
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DeviceLibraryView(
              app: app,
              root: root,
              name: '扫描设备',
              editConfig: (_, _, _, {required addPlaylist}) async => false,
              onSwitchDevice: () {},
              onHelp: () {},
              onScanComplete: (_) async => [],
            ),
          ),
        ),
      );
      try {
        for (
          var attempt = 0;
          attempt < 45 && find.text('已找到的歌单').evaluate().isEmpty;
          attempt++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
          await tester.pump(const Duration(milliseconds: 20));
        }
        expect(find.textContaining('已找到 1 个歌单'), findsOneWidget);
        expect(find.byTooltip('停止扫描'), findsOneWidget);
        await tester.tap(find.byTooltip('检查并同步'));
        await tester.pump();
        expect(find.text('正在结束设备扫描'), findsOneWidget);
        await tester.tap(find.text('停止'));
        await tester.pump();
        expect(find.text('等待当前设备操作结束'), findsOneWidget);
        expect(app.isSyncing, isTrue);
      } finally {
        slow.allowFinish.complete();
        for (var attempt = 0; attempt < 45 && app.isSyncing; attempt++) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
          await tester.pump(const Duration(milliseconds: 20));
        }
        expect(app.isSyncing, isFalse);
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.textContaining('扫描已停止'), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
        app.dispose();
      }
    });
  });

  testWidgets('startup does not migrate old rules before a device is opened', (
    tester,
  ) async {
    late AppState app;
    final ready = target(['1']);
    const missing = SyncTarget(
      id: 'pending',
      name: '未连接的设备',
      targetPath: 'usb://1234:5678:0/Music',
      format: DeviceTranscodeFormat.original,
    );
    await tester.runAsync(() async {
      final config = ConfigStore(
        baseDirectory: await Directory('${temporary.path}/startup-config')
            .create(),
      );
      await config.saveSyncTargets([ready, missing]);
      app = AppState(configStore: config);
      await app.init();
      await tester.pumpWidget(MusicSyncApp(appState: app));
    });
    await tester.pump(const Duration(milliseconds: 320));
    expect(find.text('迁移旧版随身听规则'), findsNothing);
    expect(find.text('已自动迁移 1 条规则'), findsNothing);
    expect(
      app.targets.map((target) => target.id),
      containsAll(['folder-id', 'pending']),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 500)),
    );
    await tester.pumpWidget(const SizedBox());
    app.dispose();
  });

  test(
    'opening a device retries an old rule whose saved location disappeared',
    () async {
      final config = ConfigStore(
        baseDirectory: await Directory('${temporary.path}/retry-config')
            .create(),
      );
      final app = AppState(configStore: config);
      addTearDown(app.dispose);
      final legacy = target(['1'])
          .copyWith(targetPath: '${temporary.path}/missing');
      await config.saveSyncTargets([legacy]);
      await app.init();
      final missing = await app.autoMigrateLegacyTargets();
      expect(missing.migrated, isEmpty);
      expect(app.targets.single.id, legacy.id);
      await write(
        DeviceManifest.filename,
        utf8.encode(
          jsonEncode({
            'version': 2,
            'target_id': legacy.id,
            'name': legacy.name,
            'playlists': [_playlist('1').toJson()],
            'tracks': {},
          }),
        ),
      );
      final result = await app.autoMigrateLegacyTargets(
        folders: {folder: await DeviceManifest.load(folder)},
      );
      expect(result.migrated.single.name, legacy.name);
      expect(
        (await DeviceManifest.load(folder)).schema,
        DeviceManifest.version,
      );
      expect(app.targets, isEmpty);
    },
  );

  test(
    'a zero-transfer check saves missing playlist order without touching songs',
    () async {
      final taggedSource = File('${temporary.path}/tagged.mp3');
      await taggedSource.writeAsBytes([
        0x49,
        0x44,
        0x33,
        0x03,
        0x00,
        0x00,
        0x00,
        0x00,
        0x00,
        0x00,
        ..._audio.skip(10),
      ]);
      await MetadataTagger.embedMetadata(
        filePath: taggedSource.path,
        track: _track,
      );
      final taggedAudio = await taggedSource.readAsBytes();
      final audioFile = await write('已同步.mp3', taggedAudio);
      final modified = await audioFile.lastModified();
      final beforeTracks = {
        'test:1': {
          ...trackRecord('已同步.mp3'),
          'size': taggedAudio.length,
          'sha256': sha256.convert(taggedAudio).toString(),
        },
      };
      await write(
        DeviceManifest.filename,
        utf8.encode(
          jsonEncode({
            'version': 3,
            'name': '迁移歌单',
            'ownership_verified': false,
            'playlists': [_playlist('1').toJson()],
            'tracks': beforeTracks,
          }),
        ),
      );
      adapter.playlists['1'] = [_track];
      final config = target(['1']);
      final document = await DeviceManifest.load(folder);
      final plan = await sync.buildPlan(
        repoRoot: temporary.path,
        target: config,
      );
      expect(plan.alreadySyncedCount, 1);
      expect(plan.needTransferCount, 0);
      expect(plan.canFinishAtCheck(document), isTrue);
      expect(await sync.finishPlaylistCheck(plan, folder), isTrue);
      final after = await DeviceManifest.load(folder);
      expect(after.data['tracks'], {
        'test:1': {
          ...beforeTracks['test:1'] as Map,
          'metadata_complete': true,
          'metadata_schema': 1,
        },
      });
      expect(after.data['playlists'][0]['track_ids'], ['test:1']);
      expect(after.data['ownership_verified'], isTrue);
      expect(await audioFile.readAsBytes(), taggedAudio);
      expect(await audioFile.lastModified(), modified);

      final second = await sync.buildPlan(
        repoRoot: temporary.path,
        target: config,
      );
      expect(await sync.finishPlaylistCheck(second, folder), isFalse);
      expect((await DeviceManifest.load(folder)).revision, after.revision);
    },
  );

  test(
    'migration writes the device rule before removing the local rule',
    () async {
      final config = ConfigStore(
        baseDirectory: await Directory('${temporary.path}/migration-config')
            .create(),
      );
      final app = AppState(configStore: config);
      addTearDown(app.dispose);
      final legacy = target(['1'], cleanup: true);
      await config.saveSyncTargets([legacy]);
      await app.init();
      final empty = await DeviceManifest.load(folder);
      await write(
        DeviceManifest.filename,
        utf8.encode(
          jsonEncode({
            'version': 3,
            'target_id': 'other',
            'playlists': [_playlist('other').toJson()],
            'tracks': {},
          }),
        ),
      );
      await expectLater(
        app.migrateLegacyTarget(legacy, folder, empty),
        throwsStateError,
      );
      final unrelated = await DeviceManifest.load(folder);
      await expectLater(
        app.migrateLegacyTarget(legacy, folder, unrelated),
        throwsStateError,
      );
      expect((await config.loadSyncTargets()).single.id, legacy.id);

      await folder.delete(DeviceManifest.filename);
      await app.migrateLegacyTarget(
        legacy,
        folder,
        await DeviceManifest.load(folder),
      );
      final migrated = await DeviceManifest.load(folder);
      expect(migrated.data['target_id'], legacy.id);
      expect(migrated.data['delete_orphaned'], true);
      expect(await config.loadSyncTargets(), isEmpty);
      expect(app.targets, isEmpty);
    },
  );

  test('an existing matching device rule is retained when removing the old local copy', () async {
    final config = ConfigStore(
      baseDirectory: await Directory('${temporary.path}/matching-config')
          .create(),
    );
    final app = AppState(configStore: config);
    addTearDown(app.dispose);
    final legacy = target(['1']);
    await config.saveSyncTargets([legacy]);
    await app.init();
    final deviceBytes = utf8.encode(
      jsonEncode({
        'version': 3,
        'target_id': legacy.id,
        'name': '设备上的新名字',
        'playlists': [_playlist('2').toJson()],
        'tracks': {},
      }),
    );
    await write(DeviceManifest.filename, deviceBytes);
    await app.migrateLegacyTarget(
      legacy,
      folder,
      await DeviceManifest.load(folder),
    );
    expect(await folder.readBytes(DeviceManifest.filename), deviceBytes);
    expect(await config.loadSyncTargets(), isEmpty);
  });

  test('unknown versions stay read-only and stale edits cannot replace newer bytes', () async {
    final absent = await sync.readManifest(folder.location);
    await write(
      DeviceManifest.filename,
      utf8.encode('{"version":9,"playlists":[],"tracks":{}}'),
    );
    await expectLater(
      sync.saveFolderConfig(target(['1']), absent),
      throwsStateError,
    );
    final future = await sync.readManifest(folder.location);
    expect(future.readOnly, isTrue);
    expect(future.readOnlyReason, DeviceManifestReadOnlyReason.newerVersion);
    expect(future.readOnlyMessage, '配置来自更高版本，暂不能修改');
  });

  test('empty damaged manifest is read-only with a clear reason', () async {
    await write(DeviceManifest.filename, utf8.encode('not a valid manifest'));
    final damaged = await sync.readManifest(folder.location);
    expect(damaged.readOnly, isTrue);
    expect(damaged.readOnlyReason, DeviceManifestReadOnlyReason.damaged);
    expect(damaged.readOnlyMessage, '配置损坏，暂不能修改');
  });

  test(
    'storage refuses escaping paths and excludes outside symlinks',
    () async {
      if (!Platform.isWindows) {
        final outside = await File('${temporary.path}/outside.mp3')
            .writeAsBytes(_audio);
        await Link(folder.filePath('linked.mp3')).create(outside.path);
        expect(
          (await folder.list()).map((entry) => entry.name),
          isNot(contains('linked.mp3')),
        );
        expect(await folder.delete('linked.mp3'), isFalse);
        expect(await outside.exists(), isTrue);
      }
      await expectLater(
        folder.readRange('../outside.mp3', 0, 1),
        throwsFormatException,
      );
      expect(DeviceFolder.validName('C:\\music.mp3'), isFalse);
    },
  );

  test('a failed or incomplete playlist leaves deletion blocked', () async {
    await write('旧歌.mp3', _audio);
    await seed(tracks: {'test:stale': trackRecord('旧歌.mp3')});
    adapter.playlists['ok'] = [];
    var diff = await sync.buildPlan(
      repoRoot: temporary.path,
      target: target(['ok', 'private'], cleanup: true),
    );
    expect(diff.failedPlaylists.single, contains('private'));
    expect(diff.orphanedTracks, isEmpty);

    adapter.playlists['private'] = [_track];
    adapter.incomplete.add('private');
    diff = await sync.buildPlan(
      repoRoot: temporary.path,
      target: target(['ok', 'private'], cleanup: true),
    );
    expect(diff.needTransferCount, 1);
    expect(diff.failedPlaylists, isNotEmpty);
    expect(diff.orphanedTracks, isEmpty);
  });

  test('an incomplete playlist keeps the sync result incomplete', () async {
    await write('已有.mp3', _audio);
    await seed(tracks: {'test:1': trackRecord('已有.mp3')});
    adapter.playlists['partial'] = [_track];
    adapter.incomplete.add('partial');
    final plan = await sync.buildPlan(
      repoRoot: temporary.path,
      target: target(['partial']),
    );
    expect(plan.needTransferCount, 0);
    final result = await sync.executeSync(
      repoRoot: temporary.path,
      plan: plan,
      masterQuality: AudioQuality.standard,
    );
    expect(result.stage, '同步未完成');
    expect(result.incompletePlaylistCount, 1);
  });

  test('checking stops when the uncached manifest differs', () async {
    await seed(tracks: {});
    final original = await folder.readBytes(DeviceManifest.filename);
    await expectLater(
      sync.buildPlan(
        repoRoot: temporary.path,
        target: target(['1']),
        storage: _UnstableReadFolder(folder.location, DeviceManifest.filename),
      ),
      throwsA(isA<DeviceVerificationException>()),
    );
    expect(await folder.readBytes(DeviceManifest.filename), original);
    expect(await folder.size('${DeviceManifest.filename}.bak'), isNull);
  });

  test('keep shared and hand-copied files and require approval to clean all old records', () async {
    await write('留存.mp3', _audio);
    await write('手抄.mp3', _audio);
    await seed(
      tracks: {
        'test:1': trackRecord('留存.mp3'),
        'test:old': trackRecord('留存.mp3'),
      },
    );
    adapter.playlists['1'] = [_track];
    adapter.playlists['2'] = [_track];
    final shared = await sync.buildPlan(
      repoRoot: temporary.path,
      target: target(['1', '2'], cleanup: true),
    );
    expect(shared.uniqueTracks, [_track]);
    expect(shared.orphanedTracks, isEmpty);
    await seed(tracks: {'test:old': trackRecord('留存.mp3')});
    adapter.playlists['1'] = [];
    final empty = await sync.buildPlan(
      repoRoot: temporary.path,
      target: target(['1'], cleanup: true),
    );
    expect(empty.requiresDeletionConfirmation, isTrue);
    await sync.executeSync(
      repoRoot: temporary.path,
      plan: empty,
      masterQuality: AudioQuality.standard,
    );
    expect(await folder.size('留存.mp3'), _audio.length);
    expect(await folder.size('手抄.mp3'), _audio.length);
  });

  test('adopt a verified journal after interruption and retire it on commit', () async {
    await seed(tracks: {});
    await write('刚写完.mp3', _audio);
    final journal =
        '.music-sync-pending-${sha256.convert(utf8.encode(_track.uniqueKey))}.json';
    await write(journal, utf8.encode(jsonEncode(trackRecord('刚写完.mp3'))));
    adapter.playlists['1'] = [_track];
    final diff = await sync.buildPlan(
      repoRoot: temporary.path,
      target: target(['1']),
    );
    expect(diff.recoveredTracks.keys, [_track.uniqueKey]);
    expect(diff.needTransferCount, 0);
    await sync.executeSync(
      repoRoot: temporary.path,
      plan: diff,
      masterQuality: AudioQuality.standard,
    );
    expect(await folder.size(journal), isNull);
    expect(
      (await sync.readManifest(folder.location))
          .data['tracks']['test:1']['filename'],
      '刚写完.mp3',
    );
  });

  test('transfer from an existing cached artifact verifies bytes and never replaces a manual file', () async {
    final cache = await sync.mastersDir(temporary.path).create();
    await File('${cache.path}/原始 [test_1].mp3').writeAsBytes(_audio);
    final manual = Uint8List.fromList([..._audio, 13]);
    await write('歌手 - 歌.mp3', manual);
    adapter.playlists['1'] = [_track];
    final diff = await sync.buildPlan(
      repoRoot: temporary.path,
      target: target(['1']),
    );
    final result = await sync.executeSync(
      repoRoot: temporary.path,
      plan: diff,
      masterQuality: AudioQuality.standard,
      keepLocalCache: true,
    );
    expect(result.copiedCount, 1, reason: result.failedTracks.toString());
    expect(await folder.readBytes('歌手 - 歌.mp3'), manual);
    final syncedAudio = await folder.readBytes('歌手 - 歌 (2).mp3');
    expect(syncedAudio, isNotNull);
    expect(MetadataTagger.missingMp3Fields(syncedAudio!, _track), isEmpty);
    expect(
      (await sync.readManifest(folder.location))
          .data['tracks']['test:1']['sha256'],
      sha256.convert(syncedAudio).toString(),
    );
  });

  test('retry one song retains full playlist snapshots and never deletes other songs', () async {
    const other = Track(
      platformId: 'test',
      songId: '2',
      title: '另一首',
      artists: ['歌手'],
    );
    adapter.playlists['1'] = [_track, other];
    await write('旧歌.mp3', _audio);
    await seed(tracks: {'test:old': trackRecord('旧歌.mp3')});
    final cache = await sync.mastersDir(temporary.path).create();
    await File('${cache.path}/原始 [test_1].mp3').writeAsBytes(_audio);
    final full = await sync.buildPlan(
      repoRoot: temporary.path,
      target: target(['1'], cleanup: true),
    );
    expect(full.orphanedTracks, isNotEmpty);
    final selected = full.forTracks({_track.uniqueKey});
    expect(selected.uniqueTracks, [_track]);
    expect(selected.orphanedTracks, isEmpty);
    expect(selected.playlistRecords.single['track_ids'], ['test:1', 'test:2']);
    final result = await sync.executeSync(
      repoRoot: temporary.path,
      plan: selected,
      masterQuality: AudioQuality.standard,
      keepLocalCache: true,
      approveLargeDeletion: true,
    );
    expect(result.failedCount, 0);
    expect(result.copiedCount, 1);
    final saved = await DeviceManifest.load(folder);
    expect(saved.data['playlists'].single['track_ids'], ['test:1', 'test:2']);
    expect(saved.data['tracks'].containsKey('test:2'), isFalse);
    expect(saved.data['tracks']['test:old'], trackRecord('旧歌.mp3'));
    expect(await folder.readBytes('旧歌.mp3'), _audio);
  });

  test('published audio that fails readback is uncommitted and keeps its cache', () async {
    await seed(tracks: {});
    final cache = await sync.mastersDir(temporary.path).create();
    final original = await File('${cache.path}/原始 [test_1].mp3')
        .writeAsBytes(_audio);
    adapter.playlists['1'] = [_track];
    final plan = await sync.buildPlan(
      repoRoot: temporary.path,
      target: target(['1']),
    );
    await expectLater(
      sync.executeSync(
        repoRoot: temporary.path,
        plan: plan,
        masterQuality: AudioQuality.standard,
        storage: _UnstableReadFolder(folder.location, '歌手 - 歌.mp3'),
      ),
      throwsA(isA<DeviceVerificationException>()),
    );
    expect(await original.exists(), isTrue);
    expect((await DeviceManifest.load(folder)).data['tracks'], isEmpty);
    final journal =
        '.music-sync-pending-${sha256.convert(utf8.encode(_track.uniqueKey))}.json';
    expect(await folder.size(journal), isNotNull);
  });

  test('sync writes an MP3 staged under an alias of the local cache', () async {
    final storage = await folder.createFolder('导歌');
    final cache = await sync.mastersDir(temporary.path).create();
    await File('${cache.path}/原始 [test_1].mp3').writeAsBytes(_audio);
    final alias = await Link('${temporary.path}/cache-alias')
        .create(temporary.path);
    adapter.playlists['1'] = [_track];
    final config = target(['1']).copyWith(targetPath: storage.location);
    final plan = await sync.buildPlan(repoRoot: alias.path, target: config);
    final result = await sync.executeSync(
      repoRoot: alias.path,
      plan: plan,
      masterQuality: AudioQuality.standard,
      keepLocalCache: true,
      storage: storage,
    );
    expect(result.copiedCount, 1, reason: result.failedTracks.toString());
    expect(await storage.size('歌手 - 歌.mp3'), isNotNull);
  }, skip: Platform.isWindows);

  test(
    'low free space keeps existing files and reports the missing bytes',
    () async {
      final cache = await sync.mastersDir(temporary.path).create();
      await File('${cache.path}/原始 [test_1].mp3').writeAsBytes(_audio);
      await write('手动.mp3', _audio);
      adapter.playlists['1'] = [_track];
      final diff = await sync.buildPlan(
        repoRoot: temporary.path,
        target: target(['1']),
      );
      final result = await sync.executeSync(
        repoRoot: temporary.path,
        plan: diff,
        masterQuality: AudioQuality.standard,
        keepLocalCache: true,
        storage: _FullFolder(folder.location),
      );
      expect(result.copiedCount, 0);
      expect(result.failedTracks.single.reason, contains('设备空间不足'));
      expect(result.failedTracks.single.reason, contains('还差'));
      expect(await folder.readBytes('手动.mp3'), _audio);
    },
  );

  test(
    'space-saving sync reuses completed music from the download directory',
    () async {
      final repoRoot = '${temporary.path}/repo';
      final localDir = await Directory('${temporary.path}/downloads/playlist')
          .create(recursive: true);
      final filename = _track.formatFilename('{artist} - {title}', '.mp3');
      final existing = File('${localDir.path}/$filename');
      await existing.writeAsBytes(_streamAudio);
      adapter.playlists['1'] = [_track];

      final plan = await sync.buildPlan(
        repoRoot: repoRoot,
        target: target(['1']),
      );
      final result = await sync.executeSync(
        repoRoot: repoRoot,
        plan: plan,
        masterQuality: AudioQuality.high,
        keepLocalCache: false,
        localDownloadDirectory: '${temporary.path}/downloads',
        localFilenameTemplate: '{artist} - {title}',
      );

      expect(result.copiedCount, 1, reason: result.failedTracks.toString());
      expect(adapter.resolveTrackStreamCalls, 0);
      expect(await existing.exists(), isTrue);
      expect(await folder.size(filename), isNotNull);
    },
  );

  test('failed space-saving sync retains downloaded music for retry', () async {
    final network = _AudioResponseAdapter(_streamAudio);
    final networkDio = Dio()..httpClientAdapter = network;
    final countedDownloads = DownloadManager(
      registry: PlatformRegistry([adapter]),
      dio: networkDio,
    );
    final countedSync = DeviceSyncService(
      registry: PlatformRegistry([adapter]),
      downloadManager: countedDownloads,
    );
    try {
      final repoRoot = '${temporary.path}/repo';
      adapter.mediaStream = ResolvedMediaStream(
        url: 'https://test.invalid/track.mp3',
        extension: 'mp3',
        actualQuality: AudioQuality.standard,
        expectedSize: _streamAudio.length,
      );
      adapter.playlists['1'] = [_track];
      final config = target(['1']);

      final firstPlan = await countedSync.buildPlan(
        repoRoot: repoRoot,
        target: config,
      );
      final first = await countedSync.executeSync(
        repoRoot: repoRoot,
        plan: firstPlan,
        masterQuality: AudioQuality.high,
        keepLocalCache: false,
        storage: _FullFolder(folder.location),
      );
      expect(first.failedCount, 1);
      expect(first.failedTracks.single.reason, contains('设备空间不足'));
      final retained = (await countedSync.mastersDir(repoRoot).list().toList())
          .whereType<File>()
          .toList();
      expect(retained, isNotEmpty);

      final secondPlan = await countedSync.buildPlan(
        repoRoot: repoRoot,
        target: config,
      );
      final second = await countedSync.executeSync(
        repoRoot: repoRoot,
        plan: secondPlan,
        masterQuality: AudioQuality.high,
        keepLocalCache: false,
      );
      expect(second.copiedCount, 1, reason: second.failedTracks.toString());
      expect(adapter.resolveTrackStreamCalls, 1);
      expect(network.requestCount, 1);
      expect(
        (await countedSync.mastersDir(repoRoot).list().toList())
            .whereType<File>(),
        isEmpty,
      );
    } finally {
      countedDownloads.dispose();
    }
  });

  test('Soda excerpt uses the real playback length and a short full song stays full', () {
    const track = Track(
      platformId: 'soda',
      songId: '1',
      title: '整首歌曲',
      artists: ['歌手'],
      durationMs: 240000,
    );
    const shortSong = Track(
      platformId: 'soda',
      songId: '2',
      title: '短歌',
      artists: ['歌手'],
      durationMs: 60300,
    );
    expect(classifyAudio(track, 60000), AudioLength.preview);
    expect(classifyAudio(track, 0), AudioLength.unknown);
    expect(classifyAudio(shortSong, 60000), AudioLength.full);
    final player = PlayerService(registry: PlatformRegistry([]));
    addTearDown(player.dispose);
    player.restoreState({
      'queue': [track.toJson()],
      'mediaDurationKnown': true,
      'durationMs': 60000,
    });
    expect(player.excerptLabel, '试听片段 · 01:00');
    player.restoreState({
      'queue': [shortSong.toJson()],
      'mediaDurationKnown': true,
      'durationMs': 60000,
    });
    expect(player.excerptLabel, isNull);
  });

  test('legacy Soda clip is not counted as synced and a full local export replaces it', () async {
    const song = Track(
      platformId: 'soda',
      songId: '1',
      title: '整首歌曲',
      artists: ['歌手'],
      durationMs: 240000,
    );
    const playlist = PlaylistSummary(
      platformId: 'soda',
      playlistId: '1',
      title: '测试歌单',
    );
    const name = '歌手 - 整首歌曲.mp3';
    final localRoot = await Directory('${temporary.path}/exports').create();
    final clips = await Directory('${localRoot.path}/old').create();
    final exports = await Directory('${localRoot.path}/kugou').create();
    final preview = [..._streamAudio, 60];
    final full = [..._streamAudio, 240];
    await write(name, preview);
    await File('${clips.path}/$name').writeAsBytes(preview);
    await File('${exports.path}/$name').writeAsBytes(full);
    await seed(
      tracks: {
        song.uniqueKey: {
          ...trackRecord(name),
          'size': preview.length,
          'sha256': sha256.convert(preview).toString(),
          'metadata_complete': true,
        },
      },
    );
    final platform = _SodaCatalogueOnly()..playlists['1'] = [song];
    final registry = PlatformRegistry([platform]);
    final metadata = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            handler.reject(
              DioException(
                requestOptions: options,
                response: Response<dynamic>(
                  requestOptions: options,
                  statusCode: 404,
                ),
              ),
            );
          },
        ),
      );
    addTearDown(metadata.close);
    final manager = DownloadManager(
      registry: registry,
      metadataSources: SongMetadataSources(dio: metadata),
      probeDuration: (file) async => (await file.readAsBytes()).last * 1000,
    );
    addTearDown(manager.dispose);
    final service = DeviceSyncService(
      registry: registry,
      downloadManager: manager,
    );
    final config = target(['1']).copyWith(boundPlaylists: [playlist]);
    final plan = await service.buildPlan(
      repoRoot: temporary.path,
      target: config,
    );
    expect(plan.alreadySyncedCount, 0);
    expect(plan.needTransferTracks.single.uniqueKey, song.uniqueKey);
    final result = await service.executeSync(
      repoRoot: temporary.path,
      plan: plan,
      masterQuality: AudioQuality.standard,
      localDownloadDirectory: localRoot.path,
    );
    expect(result.copiedCount, 1, reason: result.failedTracks.toString());
    expect(platform.downloadUrls, isEmpty);
    final record =
        (await DeviceManifest.load(folder)).data['tracks'][song.uniqueKey]
            as Map;
    expect(record['verified_duration_ms'], 240000);
    expect((await folder.readBytes(record['filename'] as String))!.last, 240);
    expect(await folder.readBytes(name), preview);
  });

  for (final (trial, enabled) in [(false, true), (true, true), (true, false)]) {
    test(
      'sync validates replacement sources and honors the setting: trial=$trial enabled=$enabled',
      () async {
        const origin = Track(
          platformId: 'test',
          songId: '123',
          title: '测试・歌曲',
          artists: ['演唱者'],
          album: '录音室专辑',
          durationMs: 200000,
        );
        Track alternate(String id, String album, int ms) => Track(
          platformId: 'alternate',
          songId: id,
          title: '测试歌曲',
          artists: ['演唱者'],
          album: album,
          durationMs: ms,
        );
        final other = _DownloadCatalog('alternate')
          ..songs.addAll([
            alternate('live', '演唱会', 200000),
            alternate('clip', origin.album, 200000),
            alternate('full', origin.album, 220000),
          ]);
        expect(
          DownloadSources.matchScore(origin, other.songs.first),
          4,
        );
        adapter.mediaStream = ResolvedMediaStream(
          url: 'https://original.invalid/song.mp3',
          extension: '.mp3',
          actualQuality: AudioQuality.standard,
          isTrial: trial,
        );
        final requested = <String>[];
        final network = Dio()
          ..interceptors.add(
            InterceptorsWrapper(
              onRequest: (options, handler) {
                final path = options.uri.path;
                requested.add(path);
                final bytes = Uint8List.fromList([
                  ..._streamAudio,
                  switch (path) {'/clip.mp3' => 22, '/full.mp3' => 220, _ => 200},
                ]);
                handler.resolve(
                  Response<ResponseBody>(
                    requestOptions: options,
                    statusCode: 200,
                    data: ResponseBody.fromBytes(bytes, 200),
                  ),
                );
              },
            ),
          );
        final publicMetadata = Dio()
          ..interceptors.add(
            InterceptorsWrapper(
              onRequest: (options, handler) {
                handler.reject(
                  DioException(
                    requestOptions: options,
                    response: Response<dynamic>(
                      requestOptions: options,
                      statusCode: 404,
                    ),
                  ),
                );
              },
            ),
          );
        addTearDown(network.close);
        addTearDown(publicMetadata.close);
        final registry = PlatformRegistry([adapter, other]);
        final manager = DownloadManager(
          registry: registry,
          dio: network,
          autoReplaceAudioSource: enabled,
          metadataSources: SongMetadataSources(dio: publicMetadata),
          probeDuration: (file) async => (await file.readAsBytes()).last * 1000,
        );
        addTearDown(manager.dispose);
        final service = DeviceSyncService(
          registry: registry,
          downloadManager: manager,
        );
        adapter.playlists['1'] = [origin];
        final config = target(['1']);
        final plan = await service.buildPlan(
          repoRoot: temporary.path,
          target: config,
        );
        final result = await service.executeSync(
          repoRoot: temporary.path,
          plan: plan,
          masterQuality: AudioQuality.standard,
        );
        if (!enabled) {
          expect(result.copiedCount, 0);
          expect(result.failedTracks.single.reason, contains('自动换音源'));
          expect(result.audioReplacements, isEmpty);
          expect(requested, isEmpty);
          expect(other.searches, 0);
          expect(other.downloadUrls, isEmpty);
          return;
        }
        expect(
          result.copiedCount,
          1,
          reason:
              '${result.failedTracks} ${manager.tasks.map((task) => task.errorMessage)} $requested',
        );
        expect(requested, trial ? ['/clip.mp3', '/full.mp3'] : ['/song.mp3']);
        expect(other.searches, trial ? 1 : 0);
        expect(other.downloadUrls, trial ? ['clip', 'full'] : isEmpty);
        expect(
          result.audioReplacements.map((item) => item.platformId),
          trial ? ['alternate'] : isEmpty,
        );
        final record =
            (await DeviceManifest.load(folder)).data['tracks'][origin.uniqueKey]
                as Map;
        expect(record['audio_source'], {
          'platformId': trial ? 'alternate' : 'test',
          'songId': trial ? 'full' : '123',
        });
        expect(record['title'], origin.title);
        expect(record['filename'], contains('测试'));
      },
    );
  }

  test('a cover previously flagged by the app is restored without modifying its file', () async {
    final file = await File('${temporary.path}/cover.mp3').writeAsBytes(_streamAudio);
    final manager = DownloadManager(registry: PlatformRegistry([adapter]));
    addTearDown(manager.dispose);
    final task = DownloadTask(
      id: 'flagged-cover',
      track: _track,
      status: DownloadStatus.failed,
      requestedQuality: AudioQuality.high,
      targetDirectory: temporary.path,
      receivedBytes: _streamAudio.length,
      rejectedSourcePath: file.path,
      audioSourceVersion: '测试歌曲 (Live) · 其他歌手',
      errorMessage: '之前下载的是其他歌手的版本。已保留原文件，可重试。',
    );
    manager.restoreTasks([task]);
    expect(task.status, DownloadStatus.completed);
    expect(task.outputPath, file.path);
    expect(task.rejectedSourcePath, isNull);
    expect(await file.readAsBytes(), _streamAudio);
  });

  test('a failed download with no duration reuses a verified local recording', () async {
    const original = Track(
      platformId: 'kugou',
      songId: 'OLD',
      title: '测试歌曲',
      artists: ['甲', '乙'],
      album: '另一张合辑',
    );
    const localTrack = Track(
      platformId: 'netease',
      songId: '2',
      title: '测试歌曲',
      artists: ['乙', '甲'],
      album: '录音室专辑',
      durationMs: 200000,
    );
    final local = await File('${temporary.path}/原曲.mp3').writeAsBytes(_streamAudio);
    final dest = await Directory('${temporary.path}/destination').create();
    final existing = await File(
      '${dest.path}/${original.formatFilename('{artist} - {title}', '.mp3')}',
    ).writeAsString('保留同名文件');
    final originalAdapter = _DownloadCatalog('kugou')..allowDownloads = false;
    final other = _DownloadCatalog('netease');
    final registry = PlatformRegistry([originalAdapter, other]);
    final manager = DownloadManager(
      registry: registry,
      autoReplaceAudioSource: true,
      probeDuration: (_) async => 200000,
    );
    addTearDown(manager.dispose);
    final oldTask = DownloadTask(
      id: 'old-task',
      status: DownloadStatus.failed,
      track: original,
      targetDirectory: dest.path,
      requestedQuality: AudioQuality.high,
    );
    manager.restoreTasks([
      oldTask,
      DownloadTask(
        id: 'local-copy',
        status: DownloadStatus.completed,
        track: localTrack,
        targetDirectory: temporary.path,
        outputPath: local.path,
        requestedQuality: AudioQuality.lossless,
        actualQuality: AudioQuality.lossless,
      ),
    ]);
    manager.retry(oldTask.id);
    final finished = Completer<void>();
    manager.addListener(() {
      if (!oldTask.isActive && !finished.isCompleted) finished.complete();
    });
    await finished.future;
    expect(oldTask.status, DownloadStatus.skipped);
    expect(oldTask.audioSourcePlatformId, 'netease');
    expect(oldTask.audioSourceSongId, '2');
    expect(await File(oldTask.outputPath!).readAsBytes(), _streamAudio);
    expect(await existing.readAsString(), '保留同名文件');
    expect(await local.readAsBytes(), _streamAudio);
    expect(originalAdapter.searches + other.searches, 0);
    expect(other.downloadUrls, isEmpty);
  });

  test('matching titles and singers can replace a source without checking missing original duration', () async {
    const original = Track(
      platformId: 'kugou',
      songId: 'AABB',
      title: '测试歌曲',
      artists: ['甲'],
      album: '旧专辑',
    );
    final first = _DownloadCatalog('kugou')..allowDownloads = false;
    final other = _DownloadCatalog('alternate')
      ..songs.addAll(const [
        Track(platformId: 'alternate', songId: 'wrong-singer', title: '测试歌曲', artists: ['乙'], album: '旧专辑', durationMs: 200000),
        Track(platformId: 'alternate', songId: 'same-song', title: '测试歌曲', artists: ['甲'], album: '其他专辑', durationMs: 200000),
      ]);
    final source = await DownloadSources(PlatformRegistry([first, other]))
        .candidates(original, AudioQuality.high, CancelToken(), allowAlternateSources: true)
        .first;
    expect(source.reference.durationMs, 200000);
    expect(source.track.songId, 'same-song');
    expect(first.searches, 0);
    expect(other.downloadUrls, ['same-song']);
  });

  test('a title-only search uses a cover when closer sources are unavailable', () async {
    const original = Track(
      platformId: 'kugou',
      songId: 'original',
      title: '测试歌曲',
      artists: ['甲', '丙'],
    );
    final first = _DownloadCatalog('kugou')..allowDownloads = false;
    const closest = Track(
      platformId: 'alternate',
      songId: 'closest',
      title: '测试歌曲',
      artists: ['甲'],
    );
    const cover = Track(
      platformId: 'alternate',
      songId: 'cover',
      title: '测试歌曲（翻唱版）',
      artists: ['乙'],
      durationMs: 210000,
    );
    final other = _DownloadCatalog('alternate')
      ..unavailableSongs.add('closest')
      ..songsByKeyword.addAll({
        '测试歌曲 甲': [closest],
        '测试歌曲': [
          closest,
          const Track(
            platformId: 'alternate',
            songId: 'trial',
            title: '测试歌曲',
            artists: ['甲', '丙'],
            isTrialOnly: true,
          ),
          const Track(
            platformId: 'alternate',
            songId: 'unrelated',
            title: '另外一首歌',
            artists: ['甲', '丙'],
          ),
          cover,
        ],
      });
    final source = await DownloadSources(PlatformRegistry([first, other]))
        .candidates(original, AudioQuality.high, CancelToken(), allowAlternateSources: true)
        .first;
    expect(source.track, cover);
    expect(source.reference.durationMs, 210000);
    expect(other.searchKeywords, ['测试歌曲 甲', '测试歌曲']);
    expect(other.downloadUrls, ['closest', 'cover']);
  });

  test('custom fallback order exhausts the preferred platform before searching a closer match elsewhere', () async {
    const original = Track(
      platformId: 'kugou',
      songId: 'original',
      title: '测试歌曲',
      artists: ['甲'],
      album: '原专辑',
      durationMs: 180000,
    );
    final first = _DownloadCatalog('kugou')..allowDownloads = false;
    _DownloadCatalog provider(String id, String album) => _DownloadCatalog(id)
      ..songs.add(Track(
        platformId: id,
        songId: '$id-song',
        title: original.title,
        artists: original.artists,
        album: album,
        durationMs: 180000,
      ));
    final one = provider('one', '原专辑');
    final two = _DownloadCatalog('two')
      ..songsByKeyword[original.title] = [
        Track(
          platformId: 'two',
          songId: 'two-song',
          title: '${original.title} (Live)',
          artists: ['乙'],
          durationMs: 190000,
        ),
      ];
    final excluded = provider('excluded', '原专辑');
    final resolver = DownloadSources(PlatformRegistry([first, one, two, excluded]));
    final skipped = <String, String>{};
    Future<DownloadSource> resolve() => resolver.candidates(
      original,
      AudioQuality.high,
      CancelToken(),
      allowAlternateSources: true,
      fallbackSourceIds: ['two', 'one'],
      onFallbackReason: (platform, reason) => skipped[platform] = reason,
    ).first;

    expect((await resolve()).track.platformId, 'two');
    expect(two.searchKeywords, ['测试歌曲 甲', '测试歌曲']);
    expect(one.searches, 0);
    expect(one.downloadUrls, isEmpty);
    two.unavailableSongs.add('two-song');
    expect((await resolve()).track.platformId, 'one');
    expect(skipped['two'], '没有完整音源');
    expect(excluded.searches, 0);
    expect(excluded.downloadUrls, isEmpty);
    await expectLater(
      resolver.candidates(
        original, AudioQuality.high, CancelToken(),
        allowAlternateSources: true, fallbackSourceIds: [],
      ).toList(),
      throwsA(isA<DownloadSourceUnavailable>()),
    );
  });

  test('metadata retry uses the downloaded source to fill album and lyrics', () async {
    final file = await File('${temporary.path}/alternate.mp3').writeAsBytes(_streamAudio);
    final original = _DownloadCatalog('kugou');
    final selected = _DownloadCatalog('netease')..lyricResult = '[00:01.00]测试歌词';
    final metadata = Dio()..interceptors.add(
      InterceptorsWrapper(onRequest: (options, handler) {
        handler.resolve(Response<dynamic>(requestOptions: options, data: const {}));
      }),
    );
    addTearDown(metadata.close);
    final downloads = DownloadManager(
      registry: PlatformRegistry([original, selected]),
      metadataSources: SongMetadataSources(dio: metadata),
    );
    addTearDown(downloads.dispose);
    final task = DownloadTask(
      id: 'alternate',
      track: const Track(
        platformId: 'kugou', songId: 'original', title: '测试歌', artists: ['歌手'],
      ),
      status: DownloadStatus.completed,
      requestedQuality: AudioQuality.standard,
      targetDirectory: temporary.path,
      outputPath: file.path,
      audioSourcePlatformId: 'netease',
      audioSourceSongId: 'actual',
      audioSourceTrack: const Track(
        platformId: 'netease', songId: 'actual', title: '测试歌', artists: ['歌手'],
        album: '实际专辑', durationMs: 180000,
      ),
    );
    downloads.restoreTasks([task]);
    await downloads.retryMetadata(task);
    expect(selected.lyricRequests, ['actual']);
    expect(original.lyricRequests, isEmpty);
    expect(await MetadataTagger.missingFileFields(file), {'cover'});
    expect(task.status, DownloadStatus.completed);
  });

  test('primary stream download handles platforms without a download endpoint', () async {
    const original = Track(
      platformId: 'soda', songId: 'stream-1', title: '汽水歌曲', artists: ['歌手'], durationMs: 180000,
    );
    final primary = _StreamOnlyCatalog('soda');
    final alternate = _DownloadCatalog('netease')
      ..songs.add(const Track(
        platformId: 'netease', songId: 'alt-1', title: '汽水歌曲', artists: ['歌手'], durationMs: 180000,
      ));
    final source = await DownloadSources(PlatformRegistry([primary, alternate]))
        .candidates(original, AudioQuality.high, CancelToken(), allowAlternateSources: true)
        .first;
    expect(source.track.platformId, 'soda');
    expect(source.stream.url, 'https://stream.invalid/stream-1.m4a');
    expect(source.stream.decryptKey, 'stream-auth');
    expect(primary.lookups, 1);
    expect(alternate.searches, 0);
    expect(alternate.downloadUrls, isEmpty);
  });

  test('automatic source replacement stays behind a failed primary stream', () async {
    const original = Track(
      platformId: 'soda', songId: 'missing-stream', title: '汽水歌曲', artists: ['歌手'], durationMs: 180000,
    );
    final primary = _StreamOnlyCatalog('soda')..failLookup = true;
    final alternate = _DownloadCatalog('netease')
      ..songs.add(const Track(
        platformId: 'netease', songId: 'alt-1', title: '汽水歌曲', artists: ['歌手'], durationMs: 180000,
      ));
    final source = await DownloadSources(PlatformRegistry([primary, alternate]))
        .candidates(original, AudioQuality.high, CancelToken(), allowAlternateSources: true)
        .first;
    expect(primary.lookups, 1);
    expect(source.track.platformId, 'netease');
    expect(alternate.searches, 1);
  });

  test('a Kuwo-only request retries Kuwo playback before reporting failure', () async {
    const track = Track(
      platformId: 'kuwo',
      songId: 'kuwo-1',
      title: '测试歌',
      artists: ['歌手'],
      durationMs: 180000,
      extra: {'freeDownload': false},
    );
    final requests = <String>[];
    final http = Dio()..interceptors.add(
      InterceptorsWrapper(onRequest: (options, handler) {
        requests.add(options.uri.host);
        handler.resolve(Response<dynamic>(requestOptions: options, data: const {}));
      }),
    );
    addTearDown(http.close);
    final other = _DownloadCatalog('netease');
    final manager = DownloadManager(
      registry: PlatformRegistry([KuwoPlatform(dio: http), other]),
      autoReplaceAudioSource: true,
      probeDuration: (_) async => 180000,
    );
    addTearDown(manager.dispose);
    final previous = await File(
      '${temporary.path}/${track.formatFilename('{artist} - {title}', '.mp3')}',
    ).writeAsBytes(_streamAudio);
    manager.restoreTasks([
      DownloadTask(
        id: 'downloaded-from-netease',
        track: track,
        targetDirectory: temporary.path,
        requestedQuality: AudioQuality.standard,
        actualQuality: AudioQuality.standard,
        outputPath: previous.path,
        status: DownloadStatus.completed,
        audioSourcePlatformId: 'netease',
        audioSourceSongId: 'other-1',
      ),
    ]);
    final task = manager.enqueue(
      track: track,
      targetDirectory: temporary.path,
      quality: AudioQuality.standard,
      filenameTemplate: '{artist} - {title}',
      allowSourceFallback: false,
    );
    final finished = Completer<void>();
    manager.addListener(() {
      if (!task.isActive && !finished.isCompleted) finished.complete();
    });
    await finished.future;

    expect(task.status, DownloadStatus.failed);
    expect(task.errorMessage, contains('本次仅从酷我'));
    expect(task.outputPath, isNull);
    expect(requests.first, 'mobi.kuwo.cn');
    expect(requests, contains('nmobi.kuwo.cn'));
    expect(other.searches, 0);
    expect(DownloadTask.fromJson(task.toJson()).allowSourceFallback, isFalse);
    expect(await previous.readAsBytes(), _streamAudio);
  });

  test('Kuwo downloads fall back to the player stream when public download is unavailable', () async {
    final network = Dio();
    addTearDown(network.close);
    final calls = <String>[];
    network.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          calls.add('${options.uri.host}${options.uri.path}');
          final dynamic payload;
          if (options.uri.path.contains('search')) {
            payload = {
              'abslist': [
                {
                  'MUSICRID': 'MUSIC_1',
                  'SONGNAME': '免费歌曲',
                  'ARTIST': '歌手',
                  'DURATION': '200',
                  'payInfo': {'play': 0, 'download': 0},
                },
                {
                  'MUSICRID': 'MUSIC_2',
                  'SONGNAME': '付费歌曲',
                  'ARTIST': '歌手',
                  'DURATION': '200',
                  'payInfo': {'play': 1100, 'download': 1100},
                },
              ],
            };
          } else if (options.uri.host == 'mobi.kuwo.cn') {
            expect(options.uri.queryParameters['br'], '320kmp3');
            payload = {
              'code': 200,
              'data': {
                'url': 'https://cdn.kuwo.cn/legacy-playable.mp3',
                'bitrate': 320,
                'duration': 215,
                'format': 'mp3',
              },
            };
          } else if (options.uri.host == 'nmobi.kuwo.cn') {
            payload = {
              'code': 200,
              'data': {
                'url': 'https://cdn.kuwo.cn/new-playable.mp3',
                'bitrate': 320,
                'duration': 215,
                'format': 'mp3',
              },
            };
          } else if (options.uri.queryParameters['mid'] == '1') {
            payload = {
              'code': 200,
              'data': {
                'url': 'https://cdn.kuwo.cn/free',
                'format': 'mp3',
              },
            };
          } else {
            payload = {
              'code': 200,
              'data': {
                'isTrial': true,
                'freeTrialInfo': {'start': 0, 'end': 30},
              },
            };
          }
          handler.resolve(
            Response<dynamic>(
              requestOptions: options,
              statusCode: 200,
              data: payload,
            ),
          );
        },
      ),
    );
    final kuwo = KuwoPlatform(dio: network);
    final songs = await kuwo.searchTracks('歌曲');
    final free = await kuwo.resolveDownloadStream(
      songs.first,
      AudioQuality.standard,
    );
    expect(free.url, 'https://cdn.kuwo.cn/free');
    expect(free.extension, '.mp3');
    final playable = await kuwo.resolveDownloadStream(
      songs.last,
      AudioQuality.standard,
    );
    expect(playable.url, 'https://cdn.kuwo.cn/legacy-playable.mp3');
    expect(playable.actualQuality, AudioQuality.high);
    expect(
      calls.where((url) => url.endsWith('/playUrl')),
      hasLength(2),
    );
    expect(calls.where((url) => url == 'mobi.kuwo.cn/mobi.s'), hasLength(1));
    expect(calls.where((url) => url == 'nmobi.kuwo.cn/mobi.s'), isEmpty);
  });

  test(
    'public metadata sources reject alternate recordings before choosing art',
    () async {
      const song = Track(
        platformId: 'test',
        songId: '1',
        title: '歌',
        artists: ['歌手'],
        album: '唱片',
        durationMs: 200000,
      );
      const releaseId = '016bdc5d-3382-4f88-9d91-87bdd44e39a8';
      final http = Dio();
      addTearDown(http.close);
      http.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            handler.resolve(
              Response<Map<String, dynamic>>(
                requestOptions: options,
                statusCode: 200,
                data: options.uri.host == 'lrclib.net'
                    ? {
                        'trackName': song.title,
                        'artistName': song.artistDisplay,
                        'albumName': song.album,
                        'duration': 210,
                        'syncedLyrics': '[00:02.00] 别的版本',
                      }
                    : {
                        'recordings': [
                          {
                            'title': '歌 (Live)',
                            'length': 200000,
                            'artist-credit': [
                              {'name': '歌手'},
                            ],
                            'releases': [
                              {
                                'title': '唱片',
                                'status': 'Official',
                                'id': '20313715-f990-4872-8b6c-bf03b2d31872',
                              },
                            ],
                          },
                          {
                            'title': song.title,
                            'length': 200900,
                            'artist-credit': [
                              {'name': '歌手'},
                            ],
                            'releases': [
                              {
                                'title': '唱片',
                                'status': 'Official',
                                'id': releaseId,
                              },
                            ],
                          },
                        ],
                      },
              ),
            );
          },
        ),
      );
      final result = await SongMetadataSources(dio: http)
          .resolve(song, needCover: true);
      expect(result.lyrics, isNull);
      expect(
        result.track.coverUrl,
        'https://coverartarchive.org/release/$releaseId/front-500',
      );
    },
  );

  for (final removal in ['linked', 'manualEdit', 'externallyDeleted']) {
    test('LRC backfill and cleanup: $removal', () async {
      const song = Track(
        platformId: 'test',
        songId: '1',
        title: '歌',
        artists: ['歌手'],
        album: '唱片',
        durationMs: 200000,
      );
      const timed = '[00:02.00] 测试歌词';
      final http = Dio();
      http.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            expect(options.uri.host, 'lrclib.net');
            handler.resolve(
              Response<Map<String, dynamic>>(
                requestOptions: options,
                statusCode: 200,
                data: {
                  'trackName': song.title,
                  'artistName': song.artistDisplay,
                  'albumName': song.album,
                  'duration': 200,
                  'syncedLyrics': timed,
                },
              ),
            );
          },
        ),
      );
      addTearDown(http.close);
      final registry = PlatformRegistry([adapter]);
      final manager = DownloadManager(
        registry: registry,
        metadataSources: SongMetadataSources(dio: http),
      );
      addTearDown(manager.dispose);
      final service = DeviceSyncService(
        registry: registry,
        downloadManager: manager,
      );
      const audio = '歌手 - 歌.mp3';
      const lyrics = '歌手 - 歌.lrc';
      await write(audio, _audio);
      adapter.playlists['1'] = [song];
      await seed(
        tracks: {
          song.uniqueKey: {
            ...trackRecord(audio),
            'metadata_complete': true,
            'metadata_schema': 1,
          },
        },
      );
      final config = target(['1']).copyWith(downloadLyrics: true);
      final plan = await service.buildPlan(
        repoRoot: temporary.path,
        target: config,
      );
      expect(plan.needTransferCount, 0);
      expect(plan.lyricTracks.single.uniqueKey, song.uniqueKey);
      final result = await service.executeSync(
        repoRoot: temporary.path,
        plan: plan,
        masterQuality: AudioQuality.standard,
      );
      expect(result.lyricsWrittenCount, 1);
      expect(await folder.readBytes(audio), _audio);
      expect(await folder.readBytes(lyrics), utf8.encode('\uFEFF$timed\r\n'));
      final document = await DeviceManifest.load(folder);
      expect(
        service.targetFromManifest(folder.location, document).downloadLyrics,
        true,
      );
      final next = await service.buildPlan(
        repoRoot: temporary.path,
        target: config,
      );
      expect(next.lyricTracks, isEmpty);
      if (removal == 'externallyDeleted') {
        await folder.delete(audio);
        adapter.playlists['1'] = [];
        final stale = await service.buildPlan(
          repoRoot: temporary.path,
          target: config,
        );
        expect(stale.orphanedLyrics, [song.uniqueKey]);
        await service.executeSync(
          repoRoot: temporary.path,
          plan: stale,
          masterQuality: AudioQuality.standard,
        );
      } else {
        if (removal == 'manualEdit') {
          await write(lyrics, utf8.encode('[00:02.00] 手动修改'));
        }
        await service.removePlaylistBinding(
          folder,
          document,
          'test:1',
          deleteUnreferencedAudio: true,
        );
      }
      expect(await folder.size(audio), isNull);
      expect(await folder.size(lyrics) != null, removal == 'manualEdit');
    });
  }

  for (final failPublish in [false, true]) {
    test(
      'device metadata repair ${failPublish ? 'restores the original on failure' : 'commits corrected labels once'}',
      () async {
        final original = Uint8List.fromList([
          0x49,
          0x44,
          0x33,
          3,
          0,
          0,
          0,
          0,
          0,
          0,
          ..._audio.skip(10),
        ]);
        const filename = '待补标签.mp3';
        await write(filename, original);
        await seed(
          tracks: {
            _track.uniqueKey: {
              ...trackRecord(filename),
              'size': original.length,
              'sha256': sha256.convert(original).toString(),
            },
          },
        );
        adapter.playlists['1'] = [_track];
        final config = target(['1']);
        final plan = await sync.buildPlan(
          repoRoot: temporary.path,
          target: config,
        );
        expect(plan.missingMetadataTracks.single.uniqueKey, _track.uniqueKey);

        final progress = <SyncProgress>[];
        final result = await sync.executeSync(
          repoRoot: temporary.path,
          plan: plan,
          masterQuality: AudioQuality.standard,
          storage: failPublish
              ? _RejectMetadataPublish(folder.location)
              : folder,
          onProgress: progress.add,
        );
        expect(
          progress.any((update) => update.transferBytesPerSecond > 0),
          isTrue,
        );
        final bytes = (await folder.readBytes(filename))!;
        if (failPublish) {
          expect(result.failedCount, 1);
          expect(bytes, original);
        } else {
          expect(result.failedCount, 0);
          expect(result.metadataUpdatedCount, 1);
          expect(MetadataTagger.missingMp3Fields(bytes, _track), isEmpty);
          final next = await sync.buildPlan(
            repoRoot: temporary.path,
            target: config,
          );
          expect(next.missingMetadataTracks, isEmpty);
          expect(next.needTransferTracks, isEmpty);
        }
        expect(
          (await folder.list()).where(
            (entry) => entry.name.startsWith('.music-sync-meta-'),
          ),
          isEmpty,
        );
      },
    );
  }

  test(
    'MP3 metadata audit detects missing tags and tagging fills them',
    () async {
      final untagged = Uint8List.fromList([
        0x49,
        0x44,
        0x33,
        0x03,
        0x00,
        0x00,
        0x00,
        0x00,
        0x00,
        0x00,
        ..._audio.skip(10),
      ]);
      expect(
        MetadataTagger.missingMp3Fields(untagged, _track),
        containsAll(['title', 'artist']),
      );
      final file = File('${temporary.path}/metadata-audit.mp3');
      await file.writeAsBytes(untagged);
      await MetadataTagger.embedMetadata(filePath: file.path, track: _track);
      expect(
        MetadataTagger.missingMp3Fields(await file.readAsBytes(), _track),
        isEmpty,
      );
    },
  );

  test(
    'remove folder sync deletes verified managed songs and keeps manual files',
    () async {
      final managed = await write('同步歌曲.mp3', _audio);
      await write('手动歌曲.mp3', _audio);
      await write(
        DeviceManifest.filename,
        utf8.encode(
          jsonEncode({
            'version': 3,
            'ownership_verified': true,
            'playlists': [],
            'tracks': {
              'test:1': {
                'filename': '同步歌曲.mp3',
                'size': _audio.length,
                'sha256': sha256.convert(_audio).toString(),
              },
            },
          }),
        ),
      );
      final deleted = await sync.removeFolderSync(
        folder,
        await DeviceManifest.load(folder),
        deleteAudio: true,
      );
      expect(deleted, 1);
      expect(await managed.exists(), isFalse);
      expect(await folder.size('手动歌曲.mp3'), _audio.length);
      expect(await folder.size(DeviceManifest.filename), isNull);
    },
  );

  test(
    'removing a playlist deletes only verified songs no other playlist uses',
    () async {
      await write('独占歌曲.mp3', _audio);
      await write('共享歌曲.mp3', _audio);
      await write(
        DeviceManifest.filename,
        utf8.encode(
          jsonEncode({
            'version': 3,
            'target_id': 'device-rule',
            'name': '通勤',
            'format': 'original',
            'ownership_verified': true,
            'playlists': [
              {
                ..._playlist('1').toJson(),
                'track_ids': ['test:1', 'test:2'],
              },
              {
                ..._playlist('2').toJson(),
                'track_ids': ['test:2'],
              },
            ],
            'tracks': {
              'test:1': {
                'filename': '独占歌曲.mp3',
                'size': _audio.length,
                'sha256': sha256.convert(_audio).toString(),
              },
              'test:2': {
                'filename': '共享歌曲.mp3',
                'size': _audio.length,
                'sha256': sha256.convert(_audio).toString(),
              },
            },
          }),
        ),
      );
      await sync.removePlaylistBinding(
        folder,
        await DeviceManifest.load(folder),
        'test:1',
        deleteUnreferencedAudio: true,
      );
      final updated = await DeviceManifest.load(folder);
      expect(await folder.size('独占歌曲.mp3'), isNull);
      expect(await folder.size('共享歌曲.mp3'), _audio.length);
      expect(updated.data['tracks'].keys, ['test:2']);
      expect(updated.data['playlists'].single['playlistId'], '2');
    },
  );
}
