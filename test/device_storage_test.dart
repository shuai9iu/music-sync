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
  });
}
