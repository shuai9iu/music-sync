import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/app/app_state.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/services/config_store.dart';
import 'package:music_sync/ui/widgets/download_confirm_sheet.dart';

void main() {
  testWidgets(
    'Kuwo player download keeps its source unless the user opts into fallback',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 640);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final directory = Directory.systemTemp.createTempSync('download_sheet_');
      addTearDown(() => directory.deleteSync(recursive: true));
      final app = AppState(configStore: ConfigStore(baseDirectory: directory));
      addTearDown(app.dispose);
      await tester.runAsync(
        () => app.updateSettings(
          app.settings.copyWith(
            autoReplaceAudioSource: true,
            downloadDirectory: directory.path,
          ),
        ),
      );

      DownloadConfirmResult? result;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  result = await showDownloadConfirmSheet(
                    context,
                    appState: app,
                    sourcePlatformName: '酷我音乐',
                    tracks: const [
                      Track(
                        platformId: 'kuwo',
                        songId: '1',
                        title: '测试歌',
                        artists: ['歌手'],
                      ),
                    ],
                  );
                },
                child: const Text('下载'),
              ),
            ),
          ),
        ),
      );
      for (final allow in [false, true]) {
        await tester.tap(find.text('下载'));
        await tester.pumpAndSettle();
        expect(
          tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
          isFalse,
        );
        if (allow) {
          await tester.tap(find.text('允许换音源'));
          await tester.pumpAndSettle();
        }
        await tester.tap(find.text('开始下载'));
        await tester.pumpAndSettle();
        expect(result?.allowSourceFallback, allow);
      }
      expect(tester.takeException(), isNull);
    },
  );
}
