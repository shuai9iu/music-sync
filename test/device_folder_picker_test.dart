import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/services/device_storage.dart';
import 'package:music_sync/ui/screens/device_library_page.dart';

class _PickerTestFolder extends DeviceFolder {
  const _PickerTestFolder() : super('/test/music-player');

  @override
  Stream<DeviceEntry> entries() async* {
    yield const DeviceEntry('music', true, 0, DeviceFolder('/test/music'));
    yield const DeviceEntry(
      'System Volume Information',
      true,
      0,
      DeviceFolder('/test/system-volume-information'),
    );
  }
}

void main() {
  testWidgets('folder picker stays usable on a small screen with large text', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 700);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(1.6)),
          child: child!,
        ),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => unawaited(
                  DeviceLibraryView.pickFolder(
                    context,
                    const _PickerTestFolder(),
                  ),
                ),
                child: const Text('选择文件夹'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('选择文件夹'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('music'), findsOneWidget);
    expect(find.text('System Volume Information'), findsNothing);
    final dialogSurface = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(Material),
    );
    expect(tester.getSize(dialogSurface.first).height, lessThan(700));

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
  });
}
