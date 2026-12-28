import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/app/app_state.dart';
import 'package:music_sync/app/theme.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/models/audio_quality.dart';
import 'package:music_sync/core/platform/music_platform.dart' as music;
import 'package:music_sync/core/platform/platform_registry.dart';
import 'package:music_sync/core/services/config_store.dart';
import 'package:music_sync/ui/screens/player_page.dart';
import 'package:music_sync/ui/widgets/expressive_shapes.dart';
import 'package:music_sync/ui/widgets/folder_queue_sheet.dart';
import 'package:music_sync/core/services/device_sync_batch.dart';
import 'package:music_sync/core/services/device_storage.dart';
import 'package:music_sync/core/services/device_manifest.dart';
import 'package:music_sync/ui/widgets/md3_pill_switcher.dart';

Track _track() => const Track(
  platformId: 'test',
  songId: '1',
  title: '切换动画测试',
  artists: ['测试歌手'],
  durationMs: 180000,
);

class _UnavailableSource implements music.MusicPlatformAdapter {
  _UnavailableSource({this.lyrics});

  final String? lyrics;
  Future<void>? waitForRetry;

  @override
  bool get isLoggedIn => false;

  @override
  Future<void> restoreSession(Map<String, dynamic>? saved) async {}

  @override
  Future<String?> fetchLyrics(Track track) async => lyrics;
  @override
  String get id => 'test';
  @override
  String get displayName => '测试音乐';
  @override
  get currentAccount => null;
  @override
  Future<music.ResolvedMediaStream> resolveTrackStream(
    Track track,
    AudioQuality requestedQuality,
  ) async {
    await waitForRetry;
    throw music.PlatformException('没有 VIP 权限：这首歌需要会员');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<AppState> _createPlayerState(
  WidgetTester tester, {
  String? lyrics,
}) async {
  final tempDir = Directory.systemTemp.createTempSync('player_transition_');
  addTearDown(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });
  final state = AppState(
    configStore: ConfigStore(baseDirectory: tempDir),
    registry: lyrics == null
        ? null
        : PlatformRegistry([_UnavailableSource(lyrics: lyrics)]),
  );
  addTearDown(state.dispose);
  await tester.runAsync(() async {
    await state.init();
    state.playerService.restoreState({
      'queue': [_track().toJson()],
      'queueIndex': 0,
      'durationMs': 180000,
      'positionMs': 0,
    });
  });
  return state;
}

void main() {
  testWidgets(
    'playback failure keeps source and retry together on a narrow player',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 568);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        const MethodChannel('xyz.luan/audioplayers.global'),
        (_) async => null,
      );
      messenger.setMockMethodCallHandler(
        const MethodChannel('xyz.luan/audioplayers.global/events'),
        (_) async => null,
      );
      messenger.setMockMethodCallHandler(
        const MethodChannel('xyz.luan/audioplayers'),
        (call) async {
          if (call.method == 'create') {
            final id = (call.arguments as Map)['playerId'];
            messenger.setMockMethodCallHandler(
              MethodChannel('xyz.luan/audioplayers/events/$id'),
              (_) async => null,
            );
          }
          return null;
        },
      );
      final temp = Directory.systemTemp.createTempSync('player_issue_');
      addTearDown(() => temp.deleteSync(recursive: true));
      final source = _UnavailableSource();
      final state = AppState(
        configStore: ConfigStore(baseDirectory: temp),
        registry: PlatformRegistry([source]),
      );
      addTearDown(state.dispose);
      await tester.runAsync(() => state.playerService.playTrack(_track()));
      await tester.pumpWidget(MaterialApp(home: PlayerPage(appState: state)));
      await tester.pumpAndSettle();
      expect(find.text('这首歌需要会员'), findsOneWidget);
      expect(find.textContaining('测试音乐 ·'), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);
      expect(find.byType(WavySeekSlider), findsNothing);
      await tester.ensureVisible(find.text('重试'));
      final before = tester.getTopLeft(find.text('这首歌需要会员'));
      final waiting = Completer<void>();
      source.waitForRetry = waiting.future;
      await tester.tap(find.text('重试'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(state.playerService.isLoading, isTrue);
      expect(find.byType(WavySeekSlider), findsNothing);
      expect(tester.getTopLeft(find.text('这首歌需要会员')), before);
      waiting.complete();
      for (var i = 0; i < 20 && state.playerService.isLoading; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 15)),
        );
        await tester.pump();
      }
      expect(state.playerService.isLoading, isFalse);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('这首歌需要会员'));
      await tester.tap(find.text('这首歌需要会员'));
      await tester.pumpAndSettle();
      expect(find.text('播放失败原因'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('compact queue keeps controls reachable and changes order', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 568);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final queue = FolderQueue()..running = true;
    for (final name in ['示例文件夹很长很长的名称', '第二个文件夹']) {
      queue.items.add(
        DeviceSyncBatchItem((
          folder: DeviceFolder('/tmp/$name'),
          document: DeviceManifest({'name': name}, 'v1'),
        )),
      );
    }
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showFolderQueue(context, queue, (_) async {}),
              child: const Text('queue'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('queue'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final first = queue.items.first;
    await tester.tap(find.byTooltip('下移').first);
    await tester.pumpAndSettle();
    expect(queue.items.last, first);
    await tester.tap(find.byTooltip('暂停').first);
    await tester.pumpAndSettle();
    expect(queue.items.first.state, FolderJobState.paused);
    expect(find.byTooltip('继续'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'play control remains polygonal during state changes and honors reduced motion',
    (tester) async {
      for (final playing in [false, true, false, true]) {
        await tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: const MediaQueryData(disableAnimations: true),
              child: Center(
                child: ExpressivePolygonPlayButton(
                  size: 64,
                  isPlaying: playing,
                  onPressed: () {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final shape = tester
            .widget<Material>(
              find.descendant(
                of: find.byType(ExpressivePolygonPlayButton),
                matching: find.byType(Material),
              ),
            )
            .shape;
        expect(shape, isA<ExpressivePolygonShapeBorder>());
        expect(
          (shape as ExpressivePolygonShapeBorder).progress,
          playing ? 1 : 0,
        );
      }
    },
  );

  testWidgets(
    'clock updates only the seek bar across compact and wide layouts',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final state = await _createPlayerState(tester);
      var notifications = 0;
      state.playerService.addListener(() => notifications++);
      for (final size in [
        const Size(320, 568),
        const Size(844, 390),
        const Size(1280, 800),
      ]) {
        tester.view.physicalSize = size;
        for (final brightness in Brightness.values) {
          await tester.pumpWidget(
            MaterialApp(
              theme: AppTheme.build(brightness),
              home: PlayerPage(appState: state),
            ),
          );
          await tester.pumpAndSettle();
          await state.playerService.seek(const Duration(seconds: 12));
          await tester.pump();
          expect(find.text('00:12'), findsOneWidget);
          expect(tester.takeException(), isNull);
        }
      }
      expect(notifications, 0);
    },
  );

  testWidgets(
    'compact player keeps destination tab selected while crossing middle page',
    (tester) async {
      tester.view.physicalSize = const Size(430, 932);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final state = await _createPlayerState(tester);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.build(Brightness.light),
          home: PlayerPage(appState: state),
        ),
      );
      await tester.pumpAndSettle();

      final switcher = find.byType(Md3PillSwitcher<int>);
      expect(switcher, findsOneWidget);
      expect(tester.widget<Md3PillSwitcher<int>>(switcher).selected, 1);

      await tester.tap(
        find.descendant(
          of: switcher,
          matching: find.byIcon(Icons.queue_music_rounded),
        ),
      );
      await tester.pump(const Duration(milliseconds: 350));
      expect(tester.widget<Md3PillSwitcher<int>>(switcher).selected, 0);

      await tester.tap(
        find.descendant(
          of: switcher,
          matching: find.byIcon(Icons.lyrics_rounded),
        ),
      );
      await tester.pump(const Duration(milliseconds: 16));
      for (var frame = 0; frame < 12; frame++) {
        await tester.pump(const Duration(milliseconds: 24));
        expect(
          tester.widget<Md3PillSwitcher<int>>(switcher).selected,
          2,
          reason: 'Programmatic page change must not bounce through page 1',
        );
      }

      final pageView = tester.widget<PageView>(find.byType(PageView));
      expect(pageView.controller!.page, closeTo(2, 0.01));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('player swipe still updates the selected tab naturally', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(430, 932);
    tester.view.devicePixelRatio = 1;
    tester.view.systemGestureInsets = const FakeViewPadding(
      left: 24,
      right: 24,
    );
    addTearDown(tester.view.resetSystemGestureInsets);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final state = await _createPlayerState(tester);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.build(Brightness.light),
        home: PlayerPage(appState: state),
      ),
    );
    await tester.pumpAndSettle();

    final switcher = find.byType(Md3PillSwitcher<int>);
    expect(tester.widget<Md3PillSwitcher<int>>(switcher).selected, 1);

    final y = tester.getCenter(find.byType(PageView)).dy;
    for (final left in [true, false]) {
      await tester.dragFrom(
        Offset(left ? 4 : 426, y),
        Offset(left ? 320 : -320, 0),
      );
      await tester.pumpAndSettle();
      expect(tester.widget<Md3PillSwitcher<int>>(switcher).selected, 1);
    }

    await tester.drag(find.byType(PageView), const Offset(-320, 0));
    await tester.pumpAndSettle();
    expect(tester.widget<Md3PillSwitcher<int>>(switcher).selected, 2);

    await tester.drag(find.byType(PageView), const Offset(320, 0));
    await tester.pumpAndSettle();
    expect(tester.widget<Md3PillSwitcher<int>>(switcher).selected, 1);
  });

  testWidgets('timed lyrics do not interrupt the horizontal slide', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final state = await _createPlayerState(
      tester,
      lyrics: List.generate(
        45,
        (i) => '[00:${i.toString().padLeft(2, '0')}.00]测试歌词 $i',
      ).join('\n'),
    );
    await state.playerService.seek(const Duration(seconds: 32));
    await tester.pumpWidget(MaterialApp(home: PlayerPage(appState: state)));
    await tester.pumpAndSettle();

    final pager = tester.widget<PageView>(find.byType(PageView)).controller!;
    final switcher = find.byType(Md3PillSwitcher<int>);
    await tester.tap(
      find.descendant(
        of: switcher,
        matching: find.byIcon(Icons.lyrics_rounded),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));
    expect(pager.page, allOf(greaterThan(1.0), lessThan(2.0)));
    await tester.pumpAndSettle();
    expect(pager.page, closeTo(2, 0.01));
    expect(find.text('测试歌词 32').hitTestable(), findsOneWidget);
  });

  testWidgets('wide player right pane switches cleanly without layout errors', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1100, 760);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final state = await _createPlayerState(tester);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.build(Brightness.light),
        home: PlayerPage(appState: state),
      ),
    );
    await tester.pumpAndSettle();

    final switcher = find.byType(Md3PillSwitcher<int>);
    expect(switcher, findsOneWidget);
    await tester.tap(
      find.descendant(
        of: switcher,
        matching: find.byIcon(Icons.queue_music_rounded),
      ),
    );
    await tester.pump(const Duration(milliseconds: 80));
    expect(tester.widget<Md3PillSwitcher<int>>(switcher).selected, 1);
    expect(tester.takeException(), isNull);
    await tester.pumpAndSettle();
    expect(find.text('播放来源'), findsOneWidget);
  });
}
