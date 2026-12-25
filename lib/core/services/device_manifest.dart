import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'device_storage.dart';
import 'platform_storage_service.dart';

enum DeviceManifestReadOnlyReason { none, newerVersion, damaged }

class DeviceManifest {
  const DeviceManifest(this.data, this.revision, {this.recovered = false});
  static const filename = '.music-sync.json';
  static const version = 3;

  final Map<String, dynamic> data;
  final String? revision;
  final bool recovered;
  int get schema => _schemaOf(data);
  static int _schemaOf(Map? json) =>
      int.tryParse(json?['version']?.toString() ?? '') ?? 2;
  DeviceManifestReadOnlyReason get readOnlyReason {
    if (schema > version) {
      return DeviceManifestReadOnlyReason.newerVersion;
    }
    if (recovered && data.isEmpty) {
      return DeviceManifestReadOnlyReason.damaged;
    }
    return DeviceManifestReadOnlyReason.none;
  }

  bool get readOnly => readOnlyReason != DeviceManifestReadOnlyReason.none;

  String get readOnlyMessage {
    switch (readOnlyReason) {
      case DeviceManifestReadOnlyReason.newerVersion:
        return '配置来自更高版本，暂不能修改';
      case DeviceManifestReadOnlyReason.damaged:
        return '配置损坏，暂不能修改';
      case DeviceManifestReadOnlyReason.none:
        return '';
    }
  }

  static String? revisionOf(Uint8List? raw) =>
      raw == null ? null : sha256.convert(raw).toString();

  static Future<void> verifyStableRead(DeviceFolder folder, String? revision) async {
    if (revision == null) return;
    final persisted = await folder.hashOnDisk(filename);
    if (persisted != null && persisted != revision) {
      throw const DeviceVerificationException(filename);
    }
  }

  static String decodeText(Uint8List raw) {
    if (raw.length >= 2 &&
        ((raw[0] == 0xff && raw[1] == 0xfe) ||
            (raw[0] == 0xfe && raw[1] == 0xff))) {
      final little = raw[0] == 0xff;
      final units = <int>[];
      for (var i = 2; i + 1 < raw.length; i += 2) {
        units.add(
          little ? raw[i] | (raw[i + 1] << 8) : (raw[i] << 8) | raw[i + 1],
        );
      }
      return String.fromCharCodes(units);
    }
    try {
      return utf8.decode(raw).replaceFirst(RegExp(r'^\uFEFF'), '');
    } on FormatException {
      // An interrupted write can leave an incomplete UTF-8 sequence at EOF.
      for (var missing = 1; missing <= 3 && missing < raw.length; missing++) {
        try {
          return utf8.decode(raw.sublist(0, raw.length - missing));
        } on FormatException {
          continue;
        }
      }
      rethrow;
    }
  }

  static Map<String, dynamic>? parse(String source) {
    try {
      final value = jsonDecode(source);
      if (value is Map<String, dynamic> &&
          value.isNotEmpty &&
          (value.containsKey('playlists') ||
              value.containsKey('tracks') ||
              int.tryParse(value['version']?.toString() ?? '') != null)) {
        return value;
      }
    } on FormatException {
      // The caller can try a previous revision or recover complete records.
    }
    return null;
  }

  static Future<String?> _decode(Uint8List? bytes) async {
    if (bytes == null || bytes.isEmpty) return null;
    try {
      return decodeText(bytes).replaceAll('\x00', '').trim();
    } on FormatException {
      try {
        final String? text;
        if (Platform.isAndroid) {
          text = await PlatformStorageService.deviceCall<String>(
            'decodeLegacyManifest',
            {'bytes': bytes},
          );
        } else if (Platform.isWindows) {
          final input = base64Encode(bytes);
          final result = await Process.run('powershell.exe', [
            '-NoProfile',
            '-NonInteractive',
            '-Command',
            '[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes([Text.Encoding]::GetEncoding(54936,[Text.EncoderFallback]::ExceptionFallback,[Text.DecoderFallback]::ExceptionFallback).GetString([Convert]::FromBase64String("$input"))))',
          ]);
          text = result.exitCode == 0
              ? utf8.decode(base64Decode(result.stdout.toString().trim()))
              : null;
        } else {
          final process = await Process.start('iconv', [
            '-f',
            'GB18030',
            '-t',
            'UTF-8',
          ]);
          final output = process.stdout.transform(utf8.decoder).join();
          final errors = process.stderr.drain<void>();
          process.stdin.add(bytes);
          await process.stdin.close();
          final result = await output;
          await errors;
          text = await process.exitCode == 0 ? result : null;
        }
        return text != null && parse(text) != null ? text : null;
      } catch (_) {
        return null;
      }
    }
  }

  static bool _invalid(Map<String, dynamic> data) {
    final tracks = data['tracks'];
    final playlists = data['playlists'];
    return (tracks != null &&
            (tracks is! Map ||
                tracks.values.any(
                  (value) =>
                      value is! Map ||
                      (value['filename'] != null &&
                          !DeviceFolder.validName(
                            value['filename'].toString(),
                          )),
                ))) ||
        (playlists != null &&
            (playlists is! List ||
                playlists.any(
                  (value) =>
                      value is! Map ||
                      value['platformId'] is! String ||
                      value['playlistId'] == null,
                )));
  }

  static String? _decodeLenient(Uint8List? raw) {
    if (raw == null) return null;
    try {
      return decodeText(raw);
    } catch (_) {
      return utf8.decode(raw, allowMalformed: true);
    }
  }

  static Map<String, dynamic> _sanitizeSalvage(Map<String, dynamic> salvage) {
    final result = Map<String, dynamic>.from(salvage);
    final tracks = result['tracks'];
    if (tracks is Map) {
      result['tracks'] = <String, dynamic>{
        for (final e in tracks.entries)
          if (e.key is String &&
              e.value is Map &&
              (e.value['filename'] == null ||
                  DeviceFolder.validName(e.value['filename'].toString())))
            e.key as String: e.value,
      };
    }
    final playlists = result['playlists'];
    if (playlists is List) {
      result['playlists'] = playlists
          .where(
            (value) =>
                value is Map &&
                value['platformId'] is String &&
                value['playlistId'] != null,
          )
          .toList();
    } else {
      result.remove('playlists');
    }
    return result;
  }

  static bool _hasSalvageData(Map<String, dynamic> data) {
    final tracks = data['tracks'];
    final playlists = data['playlists'];
    return (tracks is Map && tracks.isNotEmpty) ||
        (playlists is List && playlists.isNotEmpty) ||
        data['name'] != null ||
        data['format'] != null ||
        data['target_id'] != null;
  }

  static Future<DeviceManifest> load(DeviceFolder folder) async {
    final primary = await folder.readBytes(filename);
    final revision = revisionOf(primary);
    final text = await _decode(primary);
    final parsed = text == null ? null : parse(text);
    final futureVersion = _schemaOf(parsed) > version;
    if (parsed != null && futureVersion)
      return DeviceManifest(parsed, revision);
    if (parsed != null && !_invalid(parsed)) {
      // A NUL-padded or edited file is safe to browse. Mark it for backup on repair.
      final hadNul =
          primary != null &&
          primary.contains(0) &&
          !(primary.length >= 2 &&
              ((primary[0] == 0xff && primary[1] == 0xfe) ||
                  (primary[0] == 0xfe && primary[1] == 0xff)));
      return DeviceManifest(parsed, revision, recovered: hadNul);
    }

    for (final suffix in ['.bak', '.v2.bak']) {
      final rawBackup = await folder.readBytes('$filename$suffix');
      final backup = await _decode(rawBackup);
      final fallback = backup == null ? null : parse(backup);
      if (fallback != null && !_invalid(fallback)) {
        return DeviceManifest(fallback, revision, recovered: true);
      }
      final backupText = backup ?? _decodeLenient(rawBackup);
      if (backupText != null) {
        final salvaged = _sanitizeSalvage(recover(backupText));
        if (_hasSalvageData(salvaged)) {
          return DeviceManifest(salvaged, revision, recovered: true);
        }
      }
    }
    if (primary == null) return const DeviceManifest({}, null);
    final primaryText = text ?? _decodeLenient(primary);
    final salvage = _sanitizeSalvage(
      parsed ??
          (primaryText == null ? <String, dynamic>{} : recover(primaryText)),
    );
    return DeviceManifest(salvage, revision, recovered: true);
  }

  /// Preserve only complete JSON values from the appropriate top-level containers.
  static Map<String, dynamic> recover(String source) {
    final tokens = RegExp(r'"(?:[^"\\]|\\.)*"|[{}\[\]:,]|[^\s{}\[\]:,"]+')
        .allMatches(source)
        .toList();
    final result = <String, dynamic>{};
    if (tokens.isEmpty || tokens.first.group(0) != '{') return result;

    String token(int index) => tokens[index].group(0)!;
    int endOf(int start) {
      final first = token(start);
      if (first != '{' && first != '[') return start;
      final stack = <String>[];
      for (var i = start; i < tokens.length; i++) {
        final t = token(i);
        if (t == '{' || t == '[') {
          stack.add(t);
        } else if (t == '}' || t == ']') {
          if (stack.isEmpty ||
              (stack.removeLast() == '{' ? t != '}' : t != ']'))
            return -1;
          if (stack.isEmpty) return i;
        }
      }
      return -1;
    }

    dynamic decode(int start, int end) {
      try {
        return jsonDecode(
          source.substring(tokens[start].start, tokens[end].end),
        );
      } on FormatException {
        return null;
      }
    }

    for (var i = 1; i + 2 < tokens.length;) {
      if (token(i) == ',') {
        i++;
        continue;
      }
      if (!token(i).startsWith('"') || token(i + 1) != ':') break;
      final key = decode(i, i);
      final start = i + 2;
      final end = endOf(start);
      if (end >= 0) {
        final value = decode(start, end);
        if (key is String && value != null) {
          result[key] = value;
          i = end + 1;
          continue;
        }
        if (key != 'playlists' && key != 'tracks') {
          i = end + 1;
          continue;
        }
      }
      if (key == 'playlists' && token(start) == '[') {
        final list = <Map>[];
        for (var j = start + 1; j < tokens.length && token(j) != ']';) {
          if (token(j) == ',') {
            j++;
            continue;
          }
          if (token(j) != '{') break;
          final stop = endOf(j);
          if (stop < 0) break;
          final value = decode(j, stop);
          if (value is Map) list.add(value);
          j = stop + 1;
        }
        result['playlists'] = list;
      } else if (key == 'tracks' && token(start) == '{') {
        final map = <String, dynamic>{};
        for (var j = start + 1; j + 2 < tokens.length && token(j) != '}';) {
          if (token(j) == ',') {
            j++;
            continue;
          }
          if (!token(j).startsWith('"') || token(j + 1) != ':') break;
          final stop = endOf(j + 2);
          if (stop < 0) break;
          final name = decode(j, j);
          final value = decode(j + 2, stop);
          if (name is String && value is Map) map[name] = value;
          j = stop + 1;
        }
        result['tracks'] = map;
      }
      if (end < 0) break;
      i = end + 1;
    }
    return result;
  }

  static Future<String> save(
    DeviceFolder folder,
    Map<String, dynamic> data,
    String? expectedRevision,
  ) async {
    final existing = await folder.readBytes(filename);
    if (revisionOf(existing) != expectedRevision)
      throw StateError('随身听配置已变化，请刷新后重试');
    await verifyStableRead(folder, expectedRevision);
    final previous = await _decode(existing);
    final parsed = previous == null ? null : parse(previous);
    if (_schemaOf(parsed) > version) {
      throw StateError('此配置由较新版本创建');
    }
    final bytes = Uint8List.fromList(utf8.encode(jsonEncode(data)));
    final temp = await Directory.systemTemp.createTemp('music_sync_manifest_');
    final staged = '.music-sync-${p.basename(temp.path)}.tmp';
    try {
      Future<void> verify(String name, Uint8List value) async {
        final persisted = await folder.hashOnDisk(name, flush: true);
        if (persisted != null
            ? persisted != revisionOf(value)
            : !listEquals(await folder.readBytes(name), value)) {
          throw DeviceVerificationException(name);
        }
      }

      Future<void> putVerified(
        String name,
        Uint8List value, {
        bool replace = false,
      }) async {
        final file = await File(p.join(temp.path, 'payload'))
            .writeAsBytes(value, flush: true);
        await folder.put(name, file, replace: replace);
        await verify(name, value);
      }

      if (existing != null && parsed != null && !_invalid(parsed)) {
        if (_schemaOf(parsed) < version &&
            await folder.size('$filename.v2.bak') == null) {
          await putVerified('$filename.v2.bak', existing);
        }
        await putVerified('$filename.bak', existing, replace: true);
      } else if (existing != null &&
          await folder.size('$filename.damaged.bak') == null) {
        await putVerified('$filename.damaged.bak', existing);
      }

      await putVerified(staged, bytes);
      if (revisionOf(await folder.readBytes(filename)) != expectedRevision) {
        throw StateError('随身听配置已变化，请刷新后重试');
      }
      // Remote providers may not support replacing a name by rename. Keep the
      // independently verified previous revision before replacing the primary.
      if (!await folder.rename(staged, filename, replace: !folder.remote)) {
        await putVerified(filename, bytes, replace: true);
      } else {
        await verify(filename, bytes);
      }
      return revisionOf(bytes)!;
    } finally {
      try {
        await folder.delete(staged);
      } catch (_) {}
      await temp.delete(recursive: true);
    }
  }
}
