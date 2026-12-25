import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../models/audio_length.dart';
import '../models/sync_target.dart';
import '../models/track.dart';
import '../utils/audio_integrity.dart';
import 'device_manifest.dart';
import 'device_storage.dart';
import 'download_manager.dart';
import 'metadata_tagger.dart';

class DeviceHealthReport {
  final issues = <String, List<String>>{};
  final replace = <String>{};
  final verified = <String, int?>{};
  bool decoded = false;
  final metadata = <String>{};
  int healthy = 0;
  int checked = 0;
  bool get canRepair => replace.isNotEmpty || metadata.isNotEmpty;

  void add(String issue, String name) {
    (issues[issue] ??= []).add(name);
  }
}

/// Inspect only files named by this folder's manifest. A changed file may be
/// a manual replacement, so repair always publishes to a vacant filename.
Future<DeviceHealthReport> inspectDeviceMusic({
  required DeviceFolder folder,
  required DeviceManifest document,
  required DownloadManager downloads,
  required SyncCancelToken token,
  required void Function(SyncProgress) progress,
  required Future<bool?> Function(File)? decode,
}) async {
  final report = DeviceHealthReport()..decoded = decode != null;
  final entries = {
    for (final e in await folder.list())
      if (!e.directory) e.name: e,
  };
  final tracks = document.data['tracks'] as Map? ?? {};
  Future<void> check(String key, Map record, String name) async {
    final size = entries[name]?.size;
    if (size == null) {
      report.add('文件丢失', name);
      report.replace.add(key);
      return;
    }
    if (size < AudioIntegrity.minValidBytes) {
      report.add('文件损坏', name);
      report.replace.add(key);
      return;
    }
    Directory? temp;
    try {
      final File file;
      if (folder.remote) {
        temp = await Directory.systemTemp.createTemp('music_sync_audit_');
        file = File(p.join(temp.path, 'audio${p.extension(name)}'));
        final sink = file.openWrite();
        try {
          await sink.addStream(
            folder.readStream(name, size).map((bytes) {
              token.throwIfCancelled();
              return bytes;
            }),
          );
        } finally {
          await sink.close();
        }
      } else {
        file = File(folder.filePath(name));
        if (await FileSystemEntity.type(file.path, followLinks: false) !=
            FileSystemEntityType.file) {
          throw StateError('无法读取歌曲');
        }
      }
      if (await file.length() != size) throw StateError('文件读取不完整');
      if (!await AudioIntegrity.isValidAudioFile(file)) {
        report.add('文件损坏', name);
        report.replace.add(key);
        return;
      }
      final track = Track.fromJson({
        ...Map<String, dynamic>.from(record),
        'platformId': record['platformId'] ?? key.split(':').first,
      });
      final length = await downloads.inspectAudioLength(
        file,
        track,
        syncCancel: token,
      );
      if (length == AudioLength.preview || length == AudioLength.shortened) {
        report.add(length == AudioLength.preview ? '试听片段' : '时长异常', name);
        report.replace.add(key);
        return;
      }
      final decoded = await decode?.call(file);
      token.throwIfCancelled();
      if (decoded == null) report.decoded = false;
      if (decoded == false) {
        report.add('解码失败', name);
        report.replace.add(key);
        return;
      }
      final hash = record['sha256'];
      if (hash is String) {
        final actual = await sha256
            .bind(
              file.openRead().map((bytes) {
                token.throwIfCancelled();
                return bytes;
              }),
            )
            .first;
        if (actual.toString() != hash) {
          report.add('文件内容与同步记录不符', name);
          report.replace.add(key);
          return;
        }
        report.verified[key] = entries[name]?.modifiedMs;
      } else if (length == AudioLength.unknown && decoded == null) {
        report.add('无法确认完整性', name);
        return;
      }
      final fields = await MetadataTagger.missingFileFields(file);
      if (fields.isEmpty) {
        report.healthy++;
      } else {
        report.metadata.add(key);
        if (fields.contains('cover')) report.add('缺少封面', name);
        if (fields.contains('lyrics')) report.add('缺少歌词', name);
        if (fields.difference({'cover', 'lyrics'}).isNotEmpty)
          report.add('歌曲信息不全', name);
      }
    } finally {
      await temp?.delete(recursive: true);
    }
  }

  for (final entry in tracks.entries) {
    token.throwIfCancelled();
    final record = entry.value;
    final name = record is Map ? record['filename'] : null;
    if (name is! String ||
        !DeviceFolder.validName(name) ||
        !AudioIntegrity.audioExtensions.contains(
          p.extension(name).toLowerCase(),
        )) {
      report.add('记录不完整', entry.key.toString());
    } else {
      progress(
        SyncProgress(
          stage: '正在完整检查歌曲',
          currentItem: name,
          completed: report.checked,
          total: tracks.length,
          phase: SyncProgressPhase.checking,
        ),
      );
      try {
        await check(entry.key.toString(), record as Map, name);
      } catch (error) {
        token.throwIfCancelled();
        if (isUsbTransportError(error) || !await folder.connected()) rethrow;
        report.add('读取失败', name);
      }
    }
    report.checked++;
  }
  token.throwIfCancelled();
  return report;
}
