import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/app/app_state.dart';
import 'package:music_sync/app/theme.dart';
import 'package:music_sync/core/models/track.dart';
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

Future<AppState> _createPlayerState(WidgetTester tester) async {
  final tempDir = Directory.systemTemp.createTempSync('player_transition_');
  addTearDown(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });
  final state = AppState(configStore: ConfigStore(baseDirectory: tempDir));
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

    await tester.drag(find.byType(PageView), const Offset(-320, 0));
    await tester.pumpAndSettle();
    expect(tester.widget<Md3PillSwitcher<int>>(switcher).selected, 2);

    await tester.drag(find.byType(PageView), const Offset(320, 0));
    await tester.pumpAndSettle();
    expect(tester.widget<Md3PillSwitcher<int>>(switcher).selected, 1);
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
