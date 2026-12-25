import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/services/device_storage.dart';

void main() {
  group('device storage helpers', () {
    test('filters volume metadata and recycle directories', () {
      expect(isSystemStorageDirectory('System Volume Information'), isTrue);
      expect(isSystemStorageDirectory(r'$RECYCLE.BIN'), isTrue);
      expect(isSystemStorageDirectory('FOUND.000'), isTrue);
      expect(isSystemStorageDirectory('music'), isFalse);
      expect(isSystemStorageDirectory('Pictures'), isFalse);
    });

    test('turns exhausted USB transport failures into useful guidance', () {
      final error = StateError(
        'PlatformException(device_io, MAX_RECOVERY_ATTEMPTS exceeded)',
      );

      expect(isUsbTransportError(error), isTrue);
      expect(userFacingDeviceError(error), contains('OTG 转接线和供电'));
      expect(userFacingDeviceError(error), isNot(contains('MAX_RECOVERY')));
    });

    test('accepts a symlinked volume root as the current device', () async {
      if (Platform.isWindows) return;
      final temp = await Directory.systemTemp.createTemp(
        'music-sync-root-link-',
      );
      addTearDown(() => temp.delete(recursive: true));
      final real = await Directory('${temp.path}/real').create();
      final file = await File('${real.path}/song.mp3')
          .writeAsBytes([1, 2, 3, 4]);
      final link = await Link('${temp.path}/volume').create(real.path);

      final folder = DeviceFolder(link.path);
      expect((await folder.list()).single.name, 'song.mp3');
      expect(await folder.readRange('song.mp3', 1, 2), [2, 3]);
      expect(await file.exists(), isTrue);
    });

    test(
      'revalidates a changed FUSE mount stamp without disconnecting',
      () async {
        if (!Platform.isLinux) return;
        final temp = await Directory.systemTemp.createTemp(
          'music-sync-remount-',
        );
        addTearDown(() => temp.delete(recursive: true));
        await File('${temp.path}/song.mp3').writeAsBytes([1, 2, 3]);
        final source = await File('${temp.path}/source.tmp')
            .writeAsBytes([4, 5, 6]);
        final folder = DeviceFolder(
          temp.path,
          mountRoot: temp.path,
          mountStamp: '0:0',
        );

        expect(await folder.connected(), isTrue);
        await folder.put('new.mp3', source);
        expect(await File('${temp.path}/new.mp3').readAsBytes(), [4, 5, 6]);
      },
    );
  });
}
