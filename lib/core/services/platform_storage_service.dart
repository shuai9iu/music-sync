import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../utils/audio_integrity.dart';

class ExternalStorageVolume {
  const ExternalStorageVolume({
    required this.uuid,
    required this.description,
    this.path,
    this.isRemovable = true,
    this.canWriteDirectly = false,
  });

  final String uuid;
  final String description;
  final String? path;
  final bool isRemovable;
  final bool canWriteDirectly;
}

class UsbOtgDevice {
  const UsbOtgDevice({
    required this.vendorId,
    required this.productId,
    required this.productName,
    this.instance,
    this.manufacturerName = '',
    this.hasPermission = false,
    this.mountedVolumeUuid,
  });

  final int? instance;
  final int vendorId;
  final int productId;
  final String productName;
  final String manufacturerName;
  final bool hasPermission;
  final String? mountedVolumeUuid;

  bool get mountedBySystem =>
      mountedVolumeUuid != null && mountedVolumeUuid!.isNotEmpty;
}

class UsbOtgPartition {
  const UsbOtgPartition({
    required this.index,
    required this.label,
    required this.capacity,
    required this.freeSpace,
    required this.uri,
    this.writeBlockReason,
  });

  final int index;
  final String label;
  final int capacity;
  final int freeSpace;
  final String uri;
  final String? writeBlockReason;
}

/// Cross-platform storage & Android SAF / All-Files permission helper.
class PlatformStorageService {
  static const MethodChannel _channel =
      MethodChannel('dev.musicsync.music_sync/storage');

  static Future<T?> deviceCall<T>(String method, Map<String, Object?> args) =>
      _channel.invokeMethod<T>(method, args);

  static int _nextWriteId = 0;
  static final _writeProgress = <int, void Function(int)>{};
  static bool _handlingWriteProgress = false;

  static Future<bool?> writeDeviceFile(
    String method,
    Map<String, Object?> args,
    void Function(int)? onBytesWritten,
  ) async {
    if (onBytesWritten == null) return deviceCall<bool>(method, args);
    if (!_handlingWriteProgress) {
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'deviceWriteProgress' && call.arguments is List) {
          final [int id, int bytes] = (call.arguments as List).cast<int>();
          _writeProgress[id]?.call(bytes);
        }
      });
      _handlingWriteProgress = true;
    }
    final id = ++_nextWriteId;
    _writeProgress[id] = onBytesWritten;
    try {
      return await deviceCall<bool>(method, {...args, 'writeId': id});
    } finally {
      _writeProgress.remove(id);
    }
  }

  static bool isSafUri(String path) =>
      path.trim().startsWith('content://');

  static bool isUsbUri(String path) =>
      path.trim().startsWith('usb://');

  static Future<String?> getDefaultDownloadDirectory() async {
    if (kIsWeb || !Platform.isAndroid) return null;
    try {
      final path = await _channel.invokeMethod<String>(
        'getDefaultDownloadDirectory',
      );
      return path?.trim().isEmpty == true ? null : path;
    } catch (_) {
      return null;
    }
  }

  static Future<bool> hasStoragePermission() async {
    if (kIsWeb || !Platform.isAndroid) return true;
    try {
      return await _channel.invokeMethod<bool>('hasStoragePermission') ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> requestStoragePermission() async {
    if (kIsWeb || !Platform.isAndroid) return true;
    try {
      return await _channel.invokeMethod<bool>('requestStoragePermission') ??
          false;
    } catch (_) {
      return false;
    }
  }

  static Future<List<ExternalStorageVolume>> listExternalVolumes() async {
    if (kIsWeb || !Platform.isAndroid) return const [];
    try {
      final raw = await _channel.invokeListMethod<dynamic>('listExternalVolumes');
      if (raw == null) return const [];
      return raw
          .whereType<Map<dynamic, dynamic>>()
          .map((m) => ExternalStorageVolume(
                uuid: (m['uuid'] ?? '').toString(),
                description: (m['description'] ?? '外接存储').toString(),
                path: m['path']?.toString(),
                isRemovable: m['isRemovable'] == true,
                canWriteDirectly: m['canWriteDirectly'] == true,
              ))
          .where((v) => v.uuid.isNotEmpty)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  static Future<String?> pickSafDirectory({
    String? volumeUuid,
    bool preferDocumentsUi = true,
  }) async {
    if (kIsWeb || !Platform.isAndroid) return null;
    try {
      return await _channel.invokeMethod<String>('pickSafDirectory', {
        'volumeUuid': volumeUuid,
        'preferDocumentsUi': preferDocumentsUi,
      });
    } catch (_) {
      return null;
    }
  }

  static Future<String?> safDisplayName(String treeUri) async {
    if (kIsWeb || !Platform.isAndroid || !isSafUri(treeUri)) return null;
    try {
      return await _channel.invokeMethod<String>(
        'safDisplayName',
        {'treeUri': treeUri},
      );
    } catch (_) {
      return null;
    }
  }

  static Future<({bool exists, int size})> safStat(
    String treeUri,
    String fileName,
  ) async {
    try {
      final res = await _channel.invokeMapMethod<String, dynamic>(
        'safStat',
        {'treeUri': treeUri, 'fileName': fileName},
      );
      return (
        exists: res?['exists'] == true,
        size: (res?['size'] as num?)?.toInt() ?? 0,
      );
    } catch (_) {
      return (exists: false, size: 0);
    }
  }

  static Future<Map<String, int>> safListFiles(String treeUri) async {
    try {
      final res = await _channel.invokeMapMethod<String, dynamic>(
        'safListFiles',
        {'treeUri': treeUri},
      );
      if (res == null) return const {};
      return {
        for (final entry in res.entries)
          entry.key: (entry.value as num?)?.toInt() ?? 0,
      };
    } catch (_) {
      return const {};
    }
  }

  static Future<String?> safReadText(String treeUri, String fileName) async {
    try {
      return await _channel.invokeMethod<String>(
        'safReadText',
        {'treeUri': treeUri, 'fileName': fileName},
      );
    } catch (_) {
      return null;
    }
  }

  static Future<bool> safWriteFile({
    required String treeUri,
    required String fileName,
    required String localPath,
    String mimeType = 'application/octet-stream',
  }) async {
    try {
      return await _channel.invokeMethod<bool>(
            'safWriteFile',
            {
              'treeUri': treeUri,
              'fileName': fileName,
              'localPath': localPath,
              'mimeType': mimeType,
            },
          ) ??
          false;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> safDelete(String treeUri, String fileName) async {
    try {
      return await _channel.invokeMethod<bool>(
            'safDelete',
            {'treeUri': treeUri, 'fileName': fileName},
          ) ??
          false;
    } catch (_) {
      return false;
    }
  }

  static Future<String?> getDeviceAbi() async {
    if (kIsWeb || !Platform.isAndroid) return null;
    try {
      final abi = await _channel.invokeMethod<String>('getDeviceAbi');
      return abi == null || abi.trim().isEmpty ? null : abi.trim();
    } catch (_) {
      return null;
    }
  }

  static Future<bool> installApk(String path) async {
    if (kIsWeb || !Platform.isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>('installApk', {'path': path}) ??
          false;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> openUrl(String url) async {
    if (kIsWeb || !Platform.isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>('openUrl', {'url': url}) ??
          false;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> openLocalFile(String path) async {
    if (kIsWeb) return false;
    try {
      if (Platform.isAndroid) {
        final mime =
            AudioIntegrity.mimeTypeForExtension(p.extension(path).toLowerCase());
        return await _channel.invokeMethod<bool>('openFile', {
              'path': path,
              'mimeType': mime,
            }) ??
            false;
      }
      if (Platform.isLinux) {
        await Process.start('xdg-open', [path], mode: ProcessStartMode.detached);
        return true;
      }
      if (Platform.isWindows) {
        await Process.start('cmd', ['/c', 'start', '', path],
            mode: ProcessStartMode.detached);
        return true;
      }
      if (Platform.isMacOS) {
        await Process.start('open', [path], mode: ProcessStartMode.detached);
        return true;
      }
    } catch (_) {}
    return false;
  }

  static Future<bool> openContainingFolder(String filePath) async {
    if (kIsWeb) return false;
    try {
      final dirPath = p.dirname(filePath);
      if (Platform.isLinux) {
        await Process.start('xdg-open', [dirPath],
            mode: ProcessStartMode.detached);
        return true;
      }
      if (Platform.isWindows) {
        await Process.start('explorer', ['/select,$filePath'],
            mode: ProcessStartMode.detached);
        return true;
      }
      if (Platform.isMacOS) {
        await Process.start('open', ['-R', filePath],
            mode: ProcessStartMode.detached);
        return true;
      }
      if (Platform.isAndroid) {
        return await openLocalFile(dirPath);
      }
    } catch (_) {}
    return false;
  }

  static Future<List<UsbOtgDevice>> listUsbOtgDevices() async {
    if (kIsWeb || !Platform.isAndroid) return const [];
    try {
      final raw = await _channel.invokeListMethod<dynamic>('listUsbOtgDevices');
      if (raw == null) return const [];
      return raw
          .whereType<Map<dynamic, dynamic>>()
          .map((m) => UsbOtgDevice(
                instance: (m['instance'] as num?)?.toInt(),
                vendorId: (m['vendorId'] as num?)?.toInt() ?? 0,
                productId: (m['productId'] as num?)?.toInt() ?? 0,
                productName: (m['productName'] ?? 'USB 存储设备').toString(),
                manufacturerName: (m['manufacturerName'] ?? '').toString(),
                hasPermission: m['hasPermission'] == true,
                mountedVolumeUuid:
                    (m['mountedVolumeUuid'] ?? '').toString().trim().isEmpty
                    ? null
                    : m['mountedVolumeUuid'].toString().trim(),
              ))
          .where((d) => d.vendorId != 0 && d.productId != 0)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  static Future<bool> requestUsbOtgPermission(
    int vendorId,
    int productId, {
    int? instance,
  }) async {
    if (kIsWeb || !Platform.isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>('requestUsbOtgPermission', {
            'vendorId': vendorId,
            'productId': productId,
            'instance': instance,
          }) ??
          false;
    } catch (_) {
      return false;
    }
  }

  static Future<List<UsbOtgPartition>> openUsbOtgPartitions(
    int vendorId,
    int productId, {
    int? instance,
  }) async {
    if (kIsWeb || !Platform.isAndroid) return const [];
    final raw = await _channel.invokeListMethod<dynamic>(
      'openUsbOtgPartitions',
      {'vendorId': vendorId, 'productId': productId, 'instance': instance},
    );
    if (raw == null) return const [];
    return raw
        .whereType<Map<dynamic, dynamic>>()
        .map((m) => UsbOtgPartition(
              index: (m['index'] as num?)?.toInt() ?? 0,
              label: (m['label'] ?? 'USB 分区').toString(),
              capacity: (m['capacity'] as num?)?.toInt() ?? 0,
              freeSpace: (m['freeSpace'] as num?)?.toInt() ?? 0,
              uri: (m['uri'] ?? '').toString(),
              writeBlockReason: m['writeBlockReason'] as String?,
            ))
        .where((p) => p.uri.isNotEmpty)
        .toList();
  }

  static Future<({List<String> dirs, int audioCount, bool hasManifest})>
      usbInspectDirectory(String usbUri) async {
    final res = await _channel.invokeMapMethod<String, dynamic>(
      'usbInspectDirectory',
      {'usbUri': usbUri},
    );
    final rawDirs = res?['dirs'] as List<dynamic>? ?? const [];
    return (
      dirs: rawDirs.map((e) => e.toString()).toList(),
      audioCount: (res?['audioCount'] as num?)?.toInt() ?? 0,
      hasManifest: res?['hasManifest'] == true,
    );
  }

  static Future<List<String>> usbListDirectories(String usbUri) async {
    final raw = await _channel.invokeListMethod<dynamic>(
      'usbListDirectories',
      {'usbUri': usbUri},
    );
    return raw?.map((e) => e.toString()).toList() ?? const [];
  }

  static Future<String> usbCreateDirectory(String usbUri, String name) async {
    return await _channel.invokeMethod<String>(
          'usbCreateDirectory',
          {'usbUri': usbUri, 'name': name},
        ) ??
        '$usbUri/$name';
  }

  static Future<Map<String, int>> usbListFiles(String usbUri) async {
    try {
      final res = await _channel.invokeMapMethod<String, dynamic>(
        'usbListFiles',
        {'usbUri': usbUri},
      );
      if (res == null) return const {};
      return {
        for (final entry in res.entries)
          entry.key: (entry.value as num?)?.toInt() ?? 0,
      };
    } catch (_) {
      return const {};
    }
  }

  static Future<({bool exists, int size})> usbStat(
    String usbUri,
    String fileName,
  ) async {
    try {
      final res = await _channel.invokeMapMethod<String, dynamic>(
        'usbStat',
        {'usbUri': usbUri, 'fileName': fileName},
      );
      return (
        exists: res?['exists'] == true,
        size: (res?['size'] as num?)?.toInt() ?? 0,
      );
    } catch (_) {
      return (exists: false, size: 0);
    }
  }

  static Future<String?> usbReadText(String usbUri, String fileName) async {
    try {
      return await _channel.invokeMethod<String>(
        'usbReadText',
        {'usbUri': usbUri, 'fileName': fileName},
      );
    } catch (_) {
      return null;
    }
  }

  static Future<bool> usbWriteFile({
    required String usbUri,
    required String fileName,
    required String localPath,
  }) async {
    try {
      return await _channel.invokeMethod<bool>(
            'usbWriteFile',
            {
              'usbUri': usbUri,
              'fileName': fileName,
              'localPath': localPath,
            },
          ) ??
          false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> usbCancelWrite() async {
    if (kIsWeb || !Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<bool>('usbCancelWrite');
    } catch (_) {}
  }

  static Future<bool> usbDelete(String usbUri, String fileName) async {
    try {
      return await _channel.invokeMethod<bool>(
            'usbDelete',
            {'usbUri': usbUri, 'fileName': fileName},
          ) ??
          false;
    } catch (_) {
      return false;
    }
  }
}
