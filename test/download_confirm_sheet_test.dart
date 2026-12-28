import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart' as mx;
import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/app/app_state.dart';
import 'package:music_sync/app/theme.dart';
import 'package:music_sync/app/ui_style.dart';
import 'package:music_sync/core/models/app_settings.dart';
import 'package:music_sync/core/models/audio_quality.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/services/config_store.dart';
import 'package:music_sync/ui/widgets/download_confirm_sheet.dart';

void main() {
  for (final style in UiStyle.values) {
    testWidgets(
      'Kuwo player download keeps its source unless the user opts into fallback (${style.name})',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(360, 640);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        final directory = Directory.systemTemp.createTempSync(
          'download_sheet_',
        );
        addTearDown(() => directory.deleteSync(recursive: true));
        final app = AppState(
          configStore: ConfigStore(baseDirectory: directory),
        );
        addTearDown(app.dispose);
        await tester.runAsync(
          () => app.updateSettings(
            app.settings.copyWith(
              uiStyle: style,
              autoReplaceAudioSource: true,
              downloadDirectory: directory.path,
            ),
          ),
        );

        final theme = AppTheme.build(Brightness.light, settings: app.settings);
        DownloadConfirmResult? result;
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            builder: (_, child) =>
                AppUi(style: style, theme: theme, child: child!),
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
          if (style == UiStyle.miuix) {
            expect(find.byType(BottomSheet), findsNothing);
            expect(find.byType(FilterChip), findsNothing);
            expect(
              tester
                  .widget<mx.MiuixSwitchPreference>(
                    find.byType(mx.MiuixSwitchPreference),
                  )
                  .value,
              isFalse,
            );
            await tester.tap(find.text('下载音质'));
            await tester.pumpAndSettle();
            await tester.tap(find.text(AudioQuality.standard.label).last);
            await tester.pumpAndSettle();
          } else {
            expect(
              tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
              isFalse,
            );
          }
          if (allow) {
            await tester.tap(find.text('允许换音源'));
            await tester.pumpAndSettle();
          }
          await tester.tap(find.text('开始下载'));
          await tester.pumpAndSettle();
          expect(result?.allowSourceFallback, allow);
          if (style == UiStyle.miuix)
            expect(result?.quality, AudioQuality.standard);
        }
        expect(tester.takeException(), isNull);
      },
    );
  }
}
