import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/ui/widgets/audio_fallback_sources_dialog.dart';

void main() {
  testWidgets('reorders and excludes fallback sources on a narrow screen', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 568);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    AudioFallbackSelection? selection;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              selection = await showDialog<AudioFallbackSelection>(
                context: context,
                builder: (_) => const AudioFallbackSourcesDialog(
                  platforms: {
                    'netease': '网易云音乐',
                    'qq': 'QQ 音乐',
                    'kuwo': '酷我音乐',
                  },
                  sourceIds: null,
                ),
              );
            },
            child: const Text('打开设置'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开设置'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('QQ 音乐'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('上移酷我音乐'));
    await tester.pumpAndSettle();
    expect(find.text('1. 酷我音乐'), findsOneWidget);
    expect(find.text('2. 网易云音乐'), findsOneWidget);
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(selection?.sourceIds, ['kuwo', 'netease']);
    expect(tester.takeException(), isNull);
  });
}
