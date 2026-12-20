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
import 'package:music_sync/core/models/playlist.dart';
import 'package:music_sync/core/models/sync_target.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/platform/music_platform.dart';
import 'package:music_sync/core/platform/platform_registry.dart';
import 'package:music_sync/core/services/device_manifest.dart';
import 'package:music_sync/core/services/device_storage.dart';
import 'package:music_sync/core/services/device_sync_service.dart';
import 'package:music_sync/core/services/download_manager.dart';
import 'package:music_sync/core/services/metadata_tagger.dart';

class _Adapter implements MusicPlatformAdapter {
  @override
  String get id => 'test';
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
        'test:1': {...beforeTracks['test:1'] as Map, 'metadata_complete': true},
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
