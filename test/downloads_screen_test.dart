import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:m3e_collection/m3e_collection.dart';
import 'package:music_sync/app/app_state.dart';
import 'package:music_sync/app/theme.dart';
import 'package:music_sync/core/models/audio_quality.dart';
import 'package:music_sync/core/models/download_task.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/ui/screens/downloads_screen.dart';

void main() {
  testWidgets(
    'download updates animate in place and selection reveals controls',
    (tester) async {
      final app = AppState();
      addTearDown(app.dispose);
      final downloading = DownloadTask(
        id: 'first',
        track: const Track(
          platformId: 'kuwo',
          songId: 'first',
          title: '第一首',
          artists: ['歌手'],
        ),
        targetDirectory: '/downloads',
        requestedQuality: AudioQuality.standard,
        status: DownloadStatus.downloading,
        receivedBytes: 200,
        totalBytes: 1000,
      );
      final paused = DownloadTask(
        id: 'second',
        track: const Track(
          platformId: 'kuwo',
          songId: 'second',
          title: '第二首',
          artists: ['歌手'],
        ),
        targetDirectory: '/downloads',
        requestedQuality: AudioQuality.standard,
        status: DownloadStatus.paused,
      );
      final tasks = [downloading, paused];
      app.downloadManager.restoreTasks(tasks);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: DownloadsScreen(appState: app)),
        ),
      );
      await tester.pumpAndSettle();
      final indicator = find.byType(LinearProgressIndicatorM3E);
      double? displayedProgress() =>
          tester.widget<LinearProgressIndicatorM3E>(indicator).value;
      expect(displayedProgress(), .2);

      downloading.receivedBytes = 700;
      app.downloadManager.restoreTasks(tasks);
      await tester.pump();
      expect(displayedProgress(), .2);
      await tester.pump(const Duration(milliseconds: 90));
      expect(displayedProgress(), allOf(greaterThan(.2), lessThan(.7)));
      await tester.pumpAndSettle();
      expect(displayedProgress(), .7);

      final first = find.byKey(const ValueKey('first'));
      final second = find.byKey(const ValueKey('second'));
      final firstTop = tester.getTopLeft(first).dy;
      final secondTopDuringDownload = tester.getTopLeft(second).dy;
      downloading.status = DownloadStatus.completed;
      app.downloadManager.restoreTasks(tasks);
      await tester.pump();
      expect(tester.getTopLeft(first).dy, firstTop);
      expect(tester.getTopLeft(second).dy, secondTopDuringDownload);
      await tester.pump(const Duration(milliseconds: 90));
      final secondTopDuringTransition = tester.getTopLeft(second).dy;
      expect(secondTopDuringTransition, lessThan(secondTopDuringDownload));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(first).dy, firstTop);
      expect(tester.getTopLeft(second).dy, lessThan(secondTopDuringTransition));

      final title = find.text('第一首');
      final initialLeft = tester.getTopLeft(title).dx;
      await tester.tap(find.text('多选'));
      await tester.pump();
      expect(tester.getTopLeft(title).dx, initialLeft);
      await tester.pump(const Duration(milliseconds: 90));
      final midLeft = tester.getTopLeft(title).dx;
      expect(midLeft, greaterThan(initialLeft));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(title).dx, greaterThan(midLeft));
      await tester.tap(title);
      await tester.pumpAndSettle();
      expect(find.text('已选 1/2 项'), findsOneWidget);
      await tester.tap(find.text('退出多选'));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(title).dx, initialLeft);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('download list keeps details and file actions accessible', (
    tester,
  ) async {
    const path = '/downloads/example.mp3';
    const version = '示例歌曲 (Live) · 第二位歌手';
    final app = AppState();
    addTearDown(app.dispose);
    app.downloadManager.restoreTasks([
      DownloadTask(
        id: 'complete',
        track: const Track(
          platformId: 'kuwo',
          songId: 'example',
          title: '示例歌曲',
          artists: ['示例歌手'],
        ),
        targetDirectory: '/downloads',
        requestedQuality: AudioQuality.high,
        actualQuality: AudioQuality.standard,
        status: DownloadStatus.completed,
        audioSourcePlatformId: 'netease',
        audioSourceVersion: version,
        fallbackNotes: const {'kuwo': '该音源不可用'},
        metadataIssue: '缺少封面',
        outputPath: path,
      ),
      DownloadTask(
        id: 'failed',
        track: const Track(
          platformId: 'kuwo',
          songId: 'failed',
          title: '失败的示例',
          artists: ['示例歌手'],
        ),
        targetDirectory: '/downloads',
        requestedQuality: AudioQuality.high,
        status: DownloadStatus.failed,
        errorMessage: '连接超时，无法完成下载',
      ),
    ]);

    final completedCard = find.byKey(const ValueKey('complete'));
    final menu = find.descendant(
      of: completedCard,
      matching: find.byTooltip('下载操作'),
    );
    for (final (size, brightness, textScale) in [
      (const Size(375, 680), Brightness.dark, 1.5),
      (const Size(1180, 520), Brightness.light, 1.0),
    ]) {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.build(brightness),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              disableAnimations: true,
              textScaler: TextScaler.linear(textScale),
            ),
            child: child!,
          ),
          home: Scaffold(body: DownloadsScreen(appState: app)),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('已完成'), findsOneWidget);
      expect(find.textContaining('已换音源 · 网易云音乐'), findsOneWidget);
      expect(find.text('连接超时，无法完成下载'), findsOneWidget);
      expect(find.byTooltip('重试'), findsOneWidget);
      expect(find.text(version), findsNothing);
      expect(find.text(path), findsNothing);
      if (brightness == Brightness.light) {
        expect(tester.getSize(completedCard).height, lessThan(100));
      }

      await tester.tap(menu);
      await tester.pumpAndSettle();
      expect(find.text('打开文件'), findsOneWidget);
      expect(find.text('补全歌曲信息'), findsOneWidget);
      expect(find.text('删除'), findsOneWidget);
      await tester.tap(find.text('下载详情'));
      await tester.pumpAndSettle();
      expect(find.text(version), findsOneWidget);
      expect(find.text(path), findsOneWidget);
      expect(find.text('缺少封面'), findsOneWidget);
      expect(find.text('该音源不可用'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
    }
  });
}
