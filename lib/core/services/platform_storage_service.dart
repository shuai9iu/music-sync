import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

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

/// Cross-platform storage & Android SAF / All-Files permission helper.
class PlatformStorageService {
  static const MethodChannel _channel =
      MethodChannel('dev.musicsync.music_sync/storage');

  static bool isSafUri(String path) =>
      path.trim().startsWith('content://');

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

  static Future<bool> openUrl(String url) async {
    if (kIsWeb || !Platform.isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>('openUrl', {'url': url}) ??
          false;
    } catch (_) {
      return false;
    }
  }
}
