import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:path/path.dart' as p;

import '../models/audio_quality.dart';
import '../models/download_task.dart';
import '../models/playlist.dart';
import '../models/sync_target.dart';
import '../models/track.dart';
import '../platform/platform_registry.dart';
import '../utils/audio_integrity.dart';
import '../utils/file_utils.dart';
import 'device_manifest.dart';
import 'device_storage.dart';
import 'download_manager.dart';
import 'metadata_tagger.dart';
import 'platform_storage_service.dart';

class FolderManifestPreview {
  const FolderManifestPreview({
    this.targetId,
    this.name,
    required this.format,
    required this.playlists,
    required this.trackCount,
  });

  final String? targetId;
  final String? name;
  final DeviceTranscodeFormat format;
  final List<PlaylistSummary> playlists;
  final int trackCount;

  List<String> get playlistIds => playlists.map((p) => p.uniqueKey).toList();
  List<String> get playlistTitles => playlists.map((p) => p.title).toList();
}

class SyncPlan {
  const SyncPlan({
    required this.target,
    required this.uniqueTracks,
    required this.needTransferTracks,
    required this.alreadySyncedCount,
    required this.orphanedTracks,
    this.renamedTracks = const {},
    this.manifestWasCorrupted = false,
    this.manifestRecoveredCount = 0,
    this.failedPlaylists = const [],
    this.playlistRecords = const [],
    this.recoveredTracks = const {},
    this.missingMetadataTracks = const [],
    this.metadataFilenames = const {},
    this.metadataRecords = const {},
    this.revision,
    this.requiresDeletionConfirmation = false,
  });

  final SyncTarget target;
  final List<Track> uniqueTracks;
  final List<Track> needTransferTracks;
  final int alreadySyncedCount;
  final List<({String key, String filename})> orphanedTracks;
  final Map<String, String> renamedTracks;
  final bool manifestWasCorrupted;
  final int manifestRecoveredCount;

  final List<String> failedPlaylists;
  final List<Map<String, dynamic>> playlistRecords;
  final Map<String, Map<String, dynamic>> recoveredTracks;
  final List<Track> missingMetadataTracks;
  final Map<String, String> metadataFilenames;
  final Map<String, Map<String, dynamic>> metadataRecords;
  final String? revision;
  final bool requiresDeletionConfirmation;

  bool canFinishAtCheck(DeviceManifest document) =>
      uniqueTracks.isNotEmpty &&
      alreadySyncedCount == uniqueTracks.length &&
      needTransferTracks.isEmpty &&
      orphanedTracks.isEmpty &&
      renamedTracks.isEmpty &&
      recoveredTracks.isEmpty &&
      missingMetadataTracks.isEmpty &&
      failedPlaylists.isEmpty &&
      !manifestWasCorrupted &&
      !document.recovered &&
      !document.readOnly &&
      document.schema == DeviceManifest.version;

  bool hasCurrentPlaylistOrder(DeviceManifest document) {
    final stored = document.data['playlists'];
    if (stored is! List || stored.length != playlistRecords.length)
      return false;
    for (var i = 0; i < stored.length; i++) {
      final before = stored[i];
      final after = playlistRecords[i];
      if (before is! Map ||
          before['platformId'] != after['platformId'] ||
          before['playlistId']?.toString() != after['playlistId']?.toString() ||
          before['track_ids'] is! List ||
          after['track_ids'] is! List ||
          !listEquals(
            before['track_ids'] as List,
            after['track_ids'] as List,
          )) {
        return false;
      }
    }
    return true;
  }

  int get needTransferCount => needTransferTracks.length;
}

class DeviceSyncService {
  DeviceSyncService({
    required PlatformRegistry registry,
    required DownloadManager downloadManager,
  }) : _registry = registry,
       _downloadManager = downloadManager;

  final PlatformRegistry _registry;
  final DownloadManager _downloadManager;

  static const String folderManifestName = '.music-sync.json';

  Directory mastersDir(String repoRoot) =>
      Directory(p.join(repoRoot, 'masters'));
  Directory convertedDir(String repoRoot) =>
      Directory(p.join(repoRoot, 'converted'));

  Future<File?> findMasterFile(String repoRoot, Track track) async {
    final dir = mastersDir(repoRoot);
    if (!await dir.exists()) return null;
    final tag = '[${track.platformId}_${track.songId}]';
    final legacyTag = '[${track.songId}]';
    await for (final entity in dir.list()) {
      if (entity is File) {
        final name = p.basename(entity.path);
        if (name.endsWith('.part') || name.endsWith('.tmp')) continue;
        if (name.contains(tag) ||
            (track.platformId == 'netease' && name.contains(legacyTag))) {
          return entity;
        }
      }
    }
    return null;
  }

  Future<bool> hasFfmpeg() async {
    if (!Platform.isLinux && !Platform.isMacOS && !Platform.isWindows) {
      return false;
    }
    try {
      final res = await Process.run('ffmpeg', ['-version']);
      return res.exitCode == 0;
    } catch (_) {
      return false;
    }
  }

  static Map<String, dynamic> salvageCorruptedManifest(String raw) =>
      DeviceManifest.recover(raw.replaceAll('\x00', '').trim());

  Future<DeviceManifest> readManifest(String folder) =>
      DeviceManifest.load(DeviceFolder(folder));

  Future<Map<String, dynamic>> _readFolderManifest(String folderPath) async =>
      (await readManifest(folderPath)).data;

  List<Map<String, dynamic>> _playlistRows(Map<String, dynamic> manifest) =>
      (manifest['playlists'] as List? ?? const [])
          .whereType<Map>()
          .where(
            (row) => row['platformId'] is String && row['playlistId'] != null,
          )
          .map((row) => Map<String, dynamic>.from(row))
          .toList();

  Map<String, Map<String, dynamic>> _playlistRowsByKey(
    Map<String, dynamic> manifest,
  ) => {
    for (final row in _playlistRows(manifest))
      '${row['platformId']}:${row['playlistId']}': row,
  };

  SyncTarget targetFromManifest(String folder, DeviceManifest document) {
    final data = document.data;
    return SyncTarget(
      id:
          data['target_id']?.toString() ??
          sha256.convert(utf8.encode(folder)).toString(),
      name: data['name']?.toString() ?? '同步文件夹',
      targetPath: folder,
      format: DeviceTranscodeFormat.fromId(data['format']?.toString()),
      boundPlaylists: _playlistRows(data)
          .map(PlaylistSummary.fromJson)
          .toList(),
      deleteOrphanedOnDevice: data['delete_orphaned'] == true,
    );
  }

  Future<void> saveFolderConfig(
    SyncTarget target,
    DeviceManifest document, {
    DeviceFolder? storage,
  }) async {
    if (document.readOnly) throw StateError(document.readOnlyMessage);
    final folder = storage ?? DeviceFolder(target.targetPath);
    if (folder.location != target.targetPath) throw ArgumentError('同步目录不一致');
    await folder.beginWrites();
    final oldRows = _playlistRowsByKey(document.data);
    await _writeFolderManifest(
      target: target,
      folder: folder,
      tracksState: _extractTracksState(document.data),
      playlistRecords: [
        for (final playlist in target.boundPlaylists)
          {...?oldRows[playlist.uniqueKey], ...playlist.toJson()},
      ],
      revision: document.revision,
      ownershipVerified:
          document.schema == 3 &&
          !document.recovered &&
          document.data['ownership_verified'] == true,
    );
  }

  Future<int> removeFolderSync(
    DeviceFolder folder,
    DeviceManifest confirmed, {
    required bool deleteAudio,
  }) async {
    if (confirmed.readOnly) throw StateError(confirmed.readOnlyMessage);
    if (!await folder.connected()) throw StateError('随身听已经断开，请重新打开');
    final current = await DeviceManifest.load(folder);
    if (current.revision != confirmed.revision) {
      throw StateError('设备配置已变化，请刷新后重试');
    }

    final tracks = _extractTracksState(current.data);
    final files = <({String name, Map record})>[];
    if (deleteAudio) {
      for (final value in tracks.values) {
        if (value is! Map) continue;
        final name = value['filename']?.toString();
        if (name == null || !DeviceFolder.validName(name)) continue;
        final size = await folder.size(name);
        if (size == null) continue;
        if (current.data['ownership_verified'] != true || current.recovered) {
          throw StateError('暂时无法确认哪些歌曲可以删除。请重新打开删除菜单，选择「保留歌曲」。');
        }
        if (!await _matchesFile(folder, name, value, actualSize: size)) {
          throw StateError('设备歌曲「$name」与同步记录不一致，已停止删除');
        }
        files.add((name: name, record: value));
      }
    }

    var deleted = 0;
    for (final file in files) {
      if (await folder.delete(file.name)) {
        deleted++;
      } else if (await folder.size(file.name) != null) {
        throw StateError('删除设备歌曲失败：${file.name}，同步配置仍保留');
      }
    }

    final entries = await folder.list();
    for (final entry in entries) {
      if (entry.name == DeviceManifest.filename ||
          entry.name.startsWith('${DeviceManifest.filename}.') ||
          entry.name.startsWith('.music-sync-pending-')) {
        await folder.delete(entry.name);
      }
    }
    return deleted;
  }

  Future<void> removePlaylistBinding(
    DeviceFolder folder,
    DeviceManifest confirmed,
    String playlistKey, {
    required bool deleteUnreferencedAudio,
  }) async {
    if (confirmed.readOnly) throw StateError(confirmed.readOnlyMessage);
    if (!await folder.connected()) throw StateError('随身听已经断开，请重新打开');
    final current = await DeviceManifest.load(folder);
    if (current.revision != confirmed.revision) {
      throw StateError('设备配置已变化，请刷新后重试');
    }
    final rows = _playlistRows(current.data);
    final removed = rows
        .where(
          (row) => '${row['platformId']}:${row['playlistId']}' == playlistKey,
        )
        .toList();
    if (removed.isEmpty) return;
    final retained = rows
        .where(
          (row) => '${row['platformId']}:${row['playlistId']}' != playlistKey,
        )
        .toList();
    final retainedKeys = <String>{
      for (final row in retained)
        if (row['track_ids'] is List)
          ...(row['track_ids'] as List).map((id) => id.toString()),
    };
    final removedKeys = <String>{
      for (final row in removed)
        if (row['track_ids'] is List)
          ...(row['track_ids'] as List).map((id) => id.toString()),
    }..removeAll(retainedKeys);
    final tracks = _extractTracksState(current.data);
    final deleting = <String, String>{};
    if (deleteUnreferencedAudio) {
      final removedOrderUnknown = removed.any(
        (row) => row['track_ids'] is! List,
      );
      final retainedOrderUnknown = retained.any(
        (row) => row['track_ids'] is! List,
      );
      final candidates = removedOrderUnknown ? tracks.keys : removedKeys;
      for (final key in candidates) {
        final record = tracks[key];
        if (record is! Map) continue;
        final filename = record['filename']?.toString();
        if (filename == null || !DeviceFolder.validName(filename)) continue;
        final size = await folder.size(filename);
        if (size == null) continue;
        if (removedOrderUnknown ||
            retainedOrderUnknown ||
            current.data['ownership_verified'] != true ||
            current.recovered) {
          throw StateError('暂时无法确认哪些歌曲可以删除。请重新打开删除菜单，选择「保留歌曲」。');
        }
        if (!await _matchesFile(folder, filename, record, actualSize: size)) {
          throw StateError('设备歌曲「$filename」与同步记录不一致，已停止删除');
        }
        deleting[key] = filename;
      }
    }
    for (final entry in deleting.entries) {
      if (!await folder.delete(entry.value) &&
          await folder.size(entry.value) != null) {
        throw StateError('删除设备歌曲失败：${entry.value}');
      }
      tracks.remove(entry.key);
    }
    final target = targetFromManifest(folder.location, current).copyWith(
      boundPlaylists: [
        for (final row in retained) PlaylistSummary.fromJson(row),
      ],
    );
    await _writeFolderManifest(
      target: target,
      folder: folder,
      tracksState: tracks,
      playlistRecords: retained,
      revision: current.revision,
      ownershipVerified: current.data['ownership_verified'] == true,
    );
  }

  Future<FolderManifestPreview?> inspectFolderManifest(
    String folderPath,
  ) async {
    final manifest = await _readFolderManifest(folderPath);
    if (manifest.isEmpty) return null;
    final tracks = _extractTracksState(manifest);
    final rawPlaylists = manifest['playlists'] as List<dynamic>? ?? const [];
    final playlists = <PlaylistSummary>[];
    for (final item in rawPlaylists) {
      if (item is Map) {
        final map = item.cast<String, dynamic>();
        final pl = PlaylistSummary.fromJson(map);
        if (pl.platformId.isNotEmpty && pl.playlistId.isNotEmpty) {
          playlists.add(pl);
        }
      }
    }
    if (tracks.isEmpty && playlists.isEmpty) return null;
    final targetId = manifest['target_id']?.toString().trim();
    final name = manifest['name']?.toString().trim();
    return FolderManifestPreview(
      targetId: (targetId != null && targetId.isNotEmpty) ? targetId : null,
      name: (name != null && name.isNotEmpty) ? name : null,
      format: DeviceTranscodeFormat.fromId(manifest['format']?.toString()),
      playlists: playlists,
      trackCount: tracks.length,
    );
  }

  Map<String, dynamic> _extractTracksState(Map<String, dynamic> manifest) {
    final raw = manifest['tracks'];
    if (raw is Map<String, dynamic>) {
      return Map<String, dynamic>.from(raw);
    }
    return {};
  }

  Future<SyncPlan> buildPlan({
    required String repoRoot,
    required SyncTarget target,
    DeviceManifest? expectedManifest,
    SyncCancelToken? cancelToken,
    void Function(SyncProgress progress)? onProgress,
  }) async {
    void checkCancelled() => cancelToken?.throwIfCancelled();

    void report({
      required String stage,
      required int completed,
      required int total,
      String currentItem = '',
    }) {
      onProgress?.call(
        SyncProgress(
          phase: SyncProgressPhase.checking,
          stage: stage,
          completed: completed,
          total: total,
          currentItem: currentItem,
        ),
      );
    }

    checkCancelled();
    final isSaf = PlatformStorageService.isSafUri(target.targetPath);
    final isUsb = PlatformStorageService.isUsbUri(target.targetPath);
    final isRemoteUri = isSaf || isUsb;
    if (!isRemoteUri) {
      final targetDir = Directory(target.targetPath);
      if (!await targetDir.exists()) {
        throw StateError('目标文件夹不存在或设备未挂载：${target.targetPath}');
      }
    }
    if (target.boundPlaylists.isEmpty) {
      throw StateError('该文件夹尚未绑定云端歌单，请先在规则中绑定歌单。');
    }

    final folder = DeviceFolder(target.targetPath);
    final document = await readManifest(target.targetPath);
    checkCancelled();
    if (document.readOnly) throw StateError(document.readOnlyMessage);
    if (expectedManifest != null &&
        document.revision != expectedManifest.revision) {
      throw StateError('随身听配置已变化，请刷新后重试');
    }
    final manifest = document.data;
    final previousRows = _playlistRowsByKey(manifest);
    final playlistRecords = <Map<String, dynamic>>[];
    final failedPlaylists = <String>[];
    final uniqueByKey = <String, Track>{};
    final wantedKeys = <String>{};
    final sharedTracks = <String, String>{};

    String addTrack(Track track) {
      wantedKeys.add(track.uniqueKey);
      final title = track.title.trim().toLowerCase().replaceAll(
        RegExp(r'\s+'),
        ' ',
      );
      final artist = track.artistDisplay.trim().toLowerCase();
      final key = title.isEmpty || track.artists.isEmpty
          ? track.uniqueKey
          : sharedTracks.putIfAbsent('$title|$artist', () => track.uniqueKey);
      uniqueByKey.putIfAbsent(key, () => track);
      return key;
    }

    var successfulPlaylists = 0;
    final playlistTotal = target.boundPlaylists.length;
    final playlistResults =
        List<({PlaylistDetail? detail, Object? error})?>.filled(
      playlistTotal,
      null,
    );
    var nextPlaylist = 0;
    var completedPlaylists = 0;

    Future<void> fetchPlaylistWorker() async {
      while (true) {
        checkCancelled();
        final playlistIndex = nextPlaylist++;
        if (playlistIndex >= playlistTotal) return;
        final pl = target.boundPlaylists[playlistIndex];
        if (cancelToken?.isCancelled != true) {
          report(
            stage: '正在读取在线歌单',
            completed: completedPlaylists,
            total: playlistTotal,
            currentItem: pl.title,
          );
        }
        try {
          final adapter = _registry.byId(pl.platformId);
          if (adapter == null) throw StateError('当前版本不支持此平台');
          final loading = adapter.getPlaylistDetail(pl.playlistId);
          final detail = await (cancelToken?.waitFor(loading) ?? loading);
          checkCancelled();
          playlistResults[playlistIndex] = (detail: detail, error: null);
        } catch (error) {
          if (cancelToken?.isCancelled == true) rethrow;
          playlistResults[playlistIndex] = (detail: null, error: error);
        }
        completedPlaylists++;
        if (cancelToken?.isCancelled != true) {
          report(
            stage: '正在读取在线歌单',
            completed: completedPlaylists,
            total: playlistTotal,
            currentItem: pl.title,
          );
        }
      }
    }

    final playlistWorkers = playlistTotal.clamp(1, 4);
    await Future.wait(
      List.generate(playlistWorkers, (_) => fetchPlaylistWorker()),
    );

    for (var playlistIndex = 0; playlistIndex < playlistTotal; playlistIndex++) {
      checkCancelled();
      final pl = target.boundPlaylists[playlistIndex];
      final row = <String, dynamic>{
        ...?previousRows[pl.uniqueKey],
        ...pl.toJson(),
      };
      playlistRecords.add(row);
      final result = playlistResults[playlistIndex];
      final detail = result?.detail;
      if (detail == null) {
        failedPlaylists.add('${pl.title} · ${result?.error ?? '读取失败'}');
        continue;
      }
      final expected = detail.summary.trackCount;
      if (!detail.isComplete || expected > detail.tracks.length) {
        for (final track in detail.tracks) {
          addTrack(track);
        }
        failedPlaylists.add(
          '${pl.title} · 歌单列表未完整读取，已取得 ${detail.tracks.length} 首',
        );
        continue;
      }
      successfulPlaylists++;
      row['track_ids'] = detail.tracks.map(addTrack).toList();
      row['trackCount'] = detail.tracks.length;
      row['fetched_at'] = DateTime.now().toUtc().toIso8601String();
    }
    report(stage: '正在读取在线歌单', completed: playlistTotal, total: playlistTotal);
    if (successfulPlaylists == 0 && uniqueByKey.isEmpty) {
      throw StateError('没有成功读取任何歌单，设备文件保持原样。\n${failedPlaylists.join('\n')}');
    }

    final tracksState = _extractTracksState(manifest);
    var recoveredCount = document.recovered ? tracksState.length : 0;
    report(stage: '正在读取设备文件列表', completed: 0, total: 1);
    final entries = await folder.list();
    checkCancelled();
    report(stage: '正在读取设备文件列表', completed: 1, total: 1);
    final dirFiles = {
      for (final entry in entries)
        if (!entry.directory) entry.name: entry.size,
    };
    final recoveredTracks = await _readTransferJournal(
      folder,
      dirFiles,
      wantedKeys,
      cancelToken: cancelToken,
    );
    checkCancelled();
    tracksState.addAll(recoveredTracks);
    final claimedFilenames = <String>{
      for (final v in tracksState.values)
        if (v is Map &&
            v['filename'] != null &&
            dirFiles.containsKey(v['filename'].toString()))
          v['filename'].toString(),
    };

    final needTransfer = <Track>[];
    final missingMetadataTracks = <Track>[];
    final metadataFilenames = <String, String>{};
    final metadataRecords = <String, Map<String, dynamic>>{};
    final renamedTracks = <String, String>{};
    final metadataAudits = <
      ({
        Track track,
        Map<String, dynamic>? record,
        String filename,
        int size,
      })
    >[];
    var alreadySynced = 0;

    final uniqueTracks = uniqueByKey.values.toList();
    for (var trackIndex = 0; trackIndex < uniqueTracks.length; trackIndex++) {
      checkCancelled();
      final track = uniqueTracks[trackIndex];
      report(
        stage: '正在检查设备歌曲',
        completed: trackIndex,
        total: uniqueTracks.length,
        currentItem: track.title,
      );
      final record = tracksState[track.uniqueKey] as Map<String, dynamic>?;
      final expectedName = record?['filename']?.toString();
      if (expectedName != null &&
          DeviceFolder.validName(expectedName) &&
          record?['format'] == target.format.id) {
        final expectedSize = (record?['size'] as num?)?.toInt();
        if (isRemoteUri) {
          final actualSize = dirFiles[expectedName];
          final sizeOk =
              actualSize != null &&
              (expectedSize != null && expectedSize > 0
                  ? actualSize == expectedSize
                  : actualSize >= AudioIntegrity.minValidBytes);
          if (sizeOk) {
            if (p.extension(expectedName).toLowerCase() == '.mp3' &&
                record?['metadata_complete'] != true) {
              metadataAudits.add((
                track: track,
                record: record,
                filename: expectedName,
                size: actualSize,
              ));
            }
            alreadySynced++;
            continue;
          }
        } else {
          final destFile = File(p.join(target.targetPath, expectedName));
          if (dirFiles.containsKey(expectedName) &&
              (expectedSize == null ||
                  dirFiles[expectedName] == expectedSize) &&
              await AudioIntegrity.isValidAudioFile(destFile)) {
            if (p.extension(expectedName).toLowerCase() == '.mp3' &&
                record?['metadata_complete'] != true) {
              metadataAudits.add((
                track: track,
                record: record,
                filename: expectedName,
                size: dirFiles[expectedName]!,
              ));
            }
            alreadySynced++;
            continue;
          }
        }

        // Check if the user accidentally renamed this file in the target folder
        if (expectedSize != null &&
            expectedSize > AudioIntegrity.minValidBytes) {
          final expectedExt = p.extension(expectedName).toLowerCase();
          String? renamedMatch;
          for (final entry in dirFiles.entries) {
            if (claimedFilenames.contains(entry.key)) continue;
            if (entry.value == expectedSize &&
                p.extension(entry.key).toLowerCase() == expectedExt) {
              if (renamedMatch != null) {
                renamedMatch = null;
                break;
              }
              renamedMatch = entry.key;
            }
          }
          if (renamedMatch != null) {
            claimedFilenames.add(renamedMatch);
            renamedTracks[track.uniqueKey] = renamedMatch;
            alreadySynced++;
            continue;
          }
        }
      } else if (document.recovered) {
        // Manifest was partially corrupted and lost this track's entry:
        // try matching an unclaimed audio file in the folder by clean name.
        final baseCandidate = track.formatFilename('{artist} - {title}', '');
        final expectedExt = target.format == DeviceTranscodeFormat.flac
            ? '.flac'
            : (target.format.bitrate != null ? '.mp3' : null);
        String? matchedName;
        for (final entry in dirFiles.entries) {
          if (claimedFilenames.contains(entry.key)) continue;
          if (entry.value < AudioIntegrity.minValidBytes) continue;
          final ext = p.extension(entry.key).toLowerCase();
          if (expectedExt != null && ext != expectedExt) continue;
          final stem = p.basenameWithoutExtension(entry.key);
          if (stem == baseCandidate || stem.startsWith('$baseCandidate (')) {
            if (!isRemoteUri) {
              final f = File(p.join(target.targetPath, entry.key));
              if (!await AudioIntegrity.isValidAudioFile(f)) continue;
            }
            if (matchedName != null) {
              matchedName = null;
              break;
            }
            matchedName = entry.key;
          }
        }
        if (matchedName != null) {
          claimedFilenames.add(matchedName);
          renamedTracks[track.uniqueKey] = matchedName;
          recoveredCount++;
          alreadySynced++;
          continue;
        }
      }
      needTransfer.add(track);
    }
    checkCancelled();

    if (metadataAudits.isNotEmpty) {
      final auditResults = List<bool?>.filled(metadataAudits.length, null);
      var nextAudit = 0;
      var completedAudits = 0;

      Future<void> auditWorker() async {
        while (true) {
          checkCancelled();
          final index = nextAudit++;
          if (index >= metadataAudits.length) return;
          final item = metadataAudits[index];
          bool? missing;
          try {
            missing = await _checkMp3Metadata(
              item.track,
              item.size,
              (count) => folder.readRange(item.filename, 0, count),
              cancelToken: cancelToken,
            );
          } catch (_) {
            if (cancelToken?.isCancelled == true) rethrow;
          }
          auditResults[index] = missing;
          completedAudits++;
          if (cancelToken?.isCancelled != true) {
            report(
              stage: '正在检查歌曲信息',
              completed: completedAudits,
              total: metadataAudits.length,
              currentItem: item.track.title,
            );
          }
        }
      }

      final auditWorkers = (folder.isUsb ? 2 : 6).clamp(
        1,
        metadataAudits.length,
      );
      await Future.wait(
        List.generate(auditWorkers, (_) => auditWorker()),
      );
      for (var index = 0; index < metadataAudits.length; index++) {
        final item = metadataAudits[index];
        final missing = auditResults[index];
        if (missing == true) {
          missingMetadataTracks.add(item.track);
          metadataFilenames[item.track.uniqueKey] = item.filename;
        } else if (missing == false && item.record != null) {
          metadataRecords[item.track.uniqueKey] = {
            ...item.record!,
            'metadata_complete': true,
          };
        }
      }
    }

    report(
      stage: '正在检查设备歌曲',
      completed: uniqueTracks.length,
      total: uniqueTracks.length,
    );

    final orphaned = <({String key, String filename})>[];
    final existingManaged = tracksState.values
        .where(
          (value) =>
              value is Map &&
              value['sha256'] != null &&
              dirFiles.containsKey(value['filename']),
        )
        .length;
    if (target.deleteOrphanedOnDevice &&
        failedPlaylists.isEmpty &&
        !document.recovered &&
        manifest['ownership_verified'] == true) {
      final retainedNames = <String>{
        for (final key in wantedKeys)
          if (tracksState[key] is Map && tracksState[key]['filename'] is String)
            (tracksState[key]['filename'] as String).toLowerCase(),
        ...renamedTracks.values.map((name) => name.toLowerCase()),
      };
      final references = <String, int>{};
      for (final value in tracksState.values.whereType<Map>()) {
        final name = value['filename']?.toString().toLowerCase();
        if (name != null)
          references.update(name, (n) => n + 1, ifAbsent: () => 1);
      }
      var orphanIndex = 0;
      final orphanTotal = tracksState.length;
      for (final entry in tracksState.entries) {
        checkCancelled();
        orphanIndex++;
        report(
          stage: '正在检查待清理歌曲',
          completed: orphanIndex - 1,
          total: orphanTotal,
          currentItem: entry.value is Map
              ? (entry.value as Map)['title']?.toString() ?? ''
              : '',
        );
        final record = entry.value;
        if (wantedKeys.contains(entry.key) || record is! Map) continue;
        final name = record['filename']?.toString() ?? '';
        if (DeviceFolder.validName(name) &&
            !retainedNames.contains(name.toLowerCase()) &&
            references[name.toLowerCase()] == 1 &&
            await _matchesFile(
              folder,
              name,
              record,
              actualSize: dirFiles[name],
              isCancelled: () => cancelToken?.isCancelled == true,
            )) {
          orphaned.add((key: entry.key, filename: name));
        }
      }
      report(stage: '正在检查待清理歌曲', completed: orphanTotal, total: orphanTotal);
    }
    checkCancelled();

    return SyncPlan(
      target: target,
      uniqueTracks: uniqueByKey.values.toList(),
      needTransferTracks: needTransfer,
      alreadySyncedCount: alreadySynced,
      orphanedTracks: orphaned,
      renamedTracks: renamedTracks,
      manifestWasCorrupted: document.recovered,
      manifestRecoveredCount: recoveredCount,
      failedPlaylists: failedPlaylists,
      playlistRecords: playlistRecords,
      recoveredTracks: recoveredTracks,
      missingMetadataTracks: missingMetadataTracks,
      metadataFilenames: metadataFilenames,
      metadataRecords: metadataRecords,
      revision: document.revision,
      requiresDeletionConfirmation:
          orphaned.isNotEmpty &&
          (orphaned.length >= 100 || orphaned.length * 4 >= existingManaged),
    );
  }

  static Future<bool?> _checkLocalMp3Metadata(
    File file,
    Track track,
    int fileSize, {
    SyncCancelToken? cancelToken,
    bool includeCover = true,
  }) async {
    final input = await file.open();
    try {
      return await _checkMp3Metadata(
        track,
        fileSize,
        (count) async {
          await input.setPosition(0);
          return input.read(count);
        },
        cancelToken: cancelToken,
        includeCover: includeCover,
      );
    } finally {
      await input.close();
    }
  }

  static Future<bool?> _checkMp3Metadata(
    Track track,
    int fileSize,
    Future<Uint8List?> Function(int count) readPrefix, {
    SyncCancelToken? cancelToken,
    bool includeCover = true,
  }) async {
    final prefix = await readPrefix(math.min(fileSize, 4096));
    cancelToken?.throwIfCancelled();
    if (prefix == null) return null;
    if (MetadataTagger.missingMp3Fields(
      prefix,
      track,
      includeCover: includeCover,
    ).isEmpty)
      return false;
    if (prefix.length < 10 ||
        prefix[0] != 0x49 ||
        prefix[1] != 0x44 ||
        prefix[2] != 0x33) {
      return true;
    }
    final tagSize =
        ((prefix[6] & 0x7f) << 21) |
        ((prefix[7] & 0x7f) << 14) |
        ((prefix[8] & 0x7f) << 7) |
        (prefix[9] & 0x7f);
    final end = math.min(fileSize, 10 + tagSize);
    if (end <= prefix.length) return true;
    if (end > 1024 * 1024) return null;
    final tag = await readPrefix(end);
    cancelToken?.throwIfCancelled();
    return tag == null
        ? null
        : MetadataTagger.missingMp3Fields(
            tag,
            track,
            includeCover: includeCover,
          ).isNotEmpty;
  }

  static Future<bool> _matchesFile(
    DeviceFolder folder,
    String name,
    Map record, {
    int? actualSize,
    bool Function()? isCancelled,
  }) async {
    final expected = record['size'];
    final digest = record['sha256'];
    if (expected is! int ||
        expected <= 0 ||
        digest is! String ||
        actualSize != expected)
      return false;
    if (isCancelled?.call() == true) return false;
    if (folder.isSaf) {
      final actual = await PlatformStorageService.deviceCall<String>(
        'deviceHashSafFile',
        {
          'folder': folder.location,
          'name': name,
          'cancellable': isCancelled != null,
        },
      );
      return actual == digest && isCancelled?.call() != true;
    }
    final chunks = folder.readStream(name, expected);
    final hash = await sha256
        .bind(
          isCancelled == null
              ? chunks
              : chunks.takeWhile((_) => !isCancelled()),
        )
        .first;
    if (isCancelled?.call() == true) return false;
    return hash.toString() == digest;
  }

  static String _journalName(String key) =>
      '.music-sync-pending-${sha256.convert(utf8.encode(key))}.json';

  static Future<Map<String, Map<String, dynamic>>> _readTransferJournal(
    DeviceFolder folder,
    Map<String, int> files,
    Set<String> keys, {
    SyncCancelToken? cancelToken,
  }) async {
    final result = <String, Map<String, dynamic>>{};
    for (final key in keys) {
      cancelToken?.throwIfCancelled();
      final journal = _journalName(key);
      if (!files.containsKey(journal)) continue;
      try {
        final bytes = await folder.readBytes(journal);
        if (bytes == null) continue;
        final record = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
        final name = record['filename'];
        if (name is String &&
            DeviceFolder.validName(name) &&
            await _matchesFile(
              folder,
              name,
              record,
              actualSize: files[name],
              isCancelled: () => cancelToken?.isCancelled == true,
            )) {
          cancelToken?.throwIfCancelled();
          result[key] = record;
        }
      } on FormatException {
        // Ignore incomplete journal records. They do not establish ownership.
      } on TypeError {
        continue;
      }
    }
    return result;
  }

  static String diagnoseFailure(Object error) {
    if (isUsbTransportError(error)) return userFacingDeviceError(error);
    final raw = error is StateError ? error.message : error.toString();
    final lower = raw.toLowerCase();
    if (lower.contains('no space left') ||
        lower.contains('enospc') ||
        lower.contains('errno = 28') ||
        lower.contains('not enough space') ||
        lower.contains('disk full')) {
      return '存储空间不足（建议：清理随身听/U 盘或电脑临时空间后重试）';
    }
    if (lower.contains('no such file or directory') ||
        lower.contains('enoent') ||
        lower.contains('errno = 2') ||
        lower.contains('i/o error') ||
        lower.contains('eio') ||
        lower.contains('errno = 5') ||
        lower.contains('read-only file system') ||
        lower.contains('erofs') ||
        lower.contains('device not configured') ||
        lower.contains('saf 写入失败')) {
      return '设备已掉线或目录不可写入（建议：检查 MP3/U 盘是否松动断开，或点「更换目录」重新选择）';
    }
    if (lower.contains('permission denied') ||
        lower.contains('eacces') ||
        lower.contains('errno = 13')) {
      return '没有目录写入权限（建议：在设置开启存储权限，或用 SAF 重新授权外接设备目录）';
    }
    if (lower.contains('invalid argument') || lower.contains('einval')) {
      return '文件名或路径不被设备文件系统支持（建议：检查目标设备是否为 FAT32/exFAT）';
    }
    if (lower.contains('socketexception') ||
        lower.contains('timeout') ||
        lower.contains('connection') ||
        lower.contains('403') ||
        lower.contains('404')) {
      return '网络请求失败或链接失效（建议：检查网络后重试，或切换音质/登录对应平台账号）';
    }
    return raw;
  }

  static String? summarizeFailureAdvice(
    List<({Track track, String reason})> failedTracks,
  ) {
    if (failedTracks.isEmpty) return null;
    final joined = failedTracks.map((e) => e.reason).join(' ').toLowerCase();
    if (joined.contains('空间不足') ||
        joined.contains('no space') ||
        joined.contains('enospc')) {
      return '建议：目标设备或电脑临时目录剩余空间不足，请先清理容量后再同步。';
    }
    if (joined.contains('掉线') ||
        joined.contains('不可写入') ||
        joined.contains('saf 写入失败') ||
        joined.contains('enoent') ||
        joined.contains('erofs')) {
      return '建议：随身听/U 盘可能已断开、变成只读或授权失效，请重新插拔设备或点击「更换目录」重新绑定。';
    }
    if (joined.contains('权限') || joined.contains('eacces')) {
      return '建议：目标目录缺少写入权限，请在「设置」授权存储权限或通过系统目录选择器重新授权。';
    }
    if (joined.contains('网络') ||
        joined.contains('链接') ||
        joined.contains('vip') ||
        joined.contains('版权') ||
        joined.contains('403')) {
      return '建议：部分歌曲可能受网络波动、VIP 或平台版权限制，可在「账号」页确认登录状态或稍后重试。';
    }
    return null;
  }

  static AudioQuality _pickSyncDownloadQuality({
    required AudioQuality masterQuality,
    required DeviceTranscodeFormat targetFormat,
    required bool keepLocalCache,
  }) {
    if (keepLocalCache) return masterQuality;
    switch (targetFormat) {
      case DeviceTranscodeFormat.mp3_96:
      case DeviceTranscodeFormat.mp3_128:
        return AudioQuality.standard;
      case DeviceTranscodeFormat.mp3_192:
      case DeviceTranscodeFormat.mp3_320:
        return masterQuality.priority > AudioQuality.high.priority
            ? AudioQuality.high
            : masterQuality;
      case DeviceTranscodeFormat.original:
      case DeviceTranscodeFormat.flac:
        return masterQuality;
    }
  }

  Future<bool> _runTranscode(
    List<String> arguments,
    SyncCancelToken? cancelToken,
  ) async {
    cancelToken?.throwIfCancelled();
    final process = await Process.start('ffmpeg', arguments);
    var running = true;
    if (cancelToken != null) {
      unawaited(
        cancelToken.whenCancelled.then((_) {
          if (running) process.kill(ProcessSignal.sigkill);
        }),
      );
    }
    final drained = Future.wait([
      process.stdout.drain<void>(),
      process.stderr.drain<void>(),
    ]);
    final exit = await process.exitCode;
    running = false;
    await drained;
    return exit == 0 && cancelToken?.isCancelled != true;
  }

  Future<File> _transcodeIfNeeded({
    required File sourceFile,
    required Track track,
    required DeviceTranscodeFormat format,
    required bool ffmpegReady,
    required Directory outputDir,
    String? actualQualityId,
    SyncCancelToken? cancelToken,
  }) async {
    final ext = p.extension(sourceFile.path).toLowerCase();
    if (format == DeviceTranscodeFormat.original || !ffmpegReady) {
      return sourceFile;
    }

    if (format == DeviceTranscodeFormat.flac) {
      if (ext == '.flac') return sourceFile;
      await outputDir.create(recursive: true);
      final outName = track.formatFilename('{artist} - {title}', '.flac');
      final outFile = File(p.join(outputDir.path, outName));
      if (await outFile.exists()) return outFile;
      final tmpFile = File('${outFile.path}.tmp.flac');
      final succeeded = await _runTranscode([
        '-y',
        '-i',
        sourceFile.path,
        '-vn',
        '-codec:a',
        'flac',
        '-map_metadata',
        '0',
        tmpFile.path,
      ], cancelToken);
      if (!succeeded || !await tmpFile.exists()) {
        if (await tmpFile.exists()) await tmpFile.delete();
        return sourceFile;
      }
      await tmpFile.rename(outFile.path);
      return outFile;
    }

    if (format.bitrate == null ||
        (ext == '.mp3' &&
            (format.bitrate == 320 ||
                (format.bitrate == 128 &&
                    actualQualityId == AudioQuality.standard.id)))) {
      return sourceFile;
    }

    final bitrate = format.bitrate!;
    await outputDir.create(recursive: true);
    final outName = track.formatFilename('{artist} - {title}', '.mp3');
    final outFile = File(p.join(outputDir.path, outName));
    if (await outFile.exists()) {
      return outFile;
    }

    final tmpFile = File('${outFile.path}.tmp.mp3');
    final succeeded = await _runTranscode([
      '-y',
      '-i',
      sourceFile.path,
      '-vn',
      '-codec:a',
      'libmp3lame',
      '-b:a',
      '${bitrate}k',
      '-map_metadata',
      '0',
      tmpFile.path,
    ], cancelToken);
    if (!succeeded || !await tmpFile.exists()) {
      if (await tmpFile.exists()) await tmpFile.delete();
      return sourceFile;
    }
    await tmpFile.rename(outFile.path);
    return outFile;
  }

  String _pickCleanFilename(Track track, String ext, Set<String> occupied) {
    final base = safeFileName('${track.artistDisplay} - ${track.title}');
    var candidate = '$base$ext';
    var n = 2;
    while (occupied.contains(candidate.toLowerCase())) {
      candidate = '$base ($n)$ext';
      n++;
    }
    return candidate;
  }

  /// Saves the playlist index and metadata check results without rewriting audio.
  Future<bool> finishPlaylistCheck(
    SyncPlan plan,
    DeviceFolder folder, {
    SyncCancelToken? cancelToken,
  }) async {
    if (folder.location != plan.target.targetPath)
      throw ArgumentError('同步目录不一致');
    final document = await DeviceManifest.load(folder);
    if (document.revision != plan.revision ||
        !plan.canFinishAtCheck(document)) {
      throw StateError('设备配置已变化，请重新检查');
    }
    if (plan.hasCurrentPlaylistOrder(document) &&
        document.data['ownership_verified'] == true &&
        plan.metadataRecords.isEmpty)
      return false;
    cancelToken?.throwIfCancelled();
    if (cancelToken == null) await folder.beginWrites();
    await _writeFolderManifest(
      target: plan.target,
      folder: folder,
      tracksState: _extractTracksState(document.data)
        ..addAll(plan.metadataRecords),
      playlistRecords: plan.playlistRecords,
      revision: document.revision,
      ownershipVerified: true,
    );
    return true;
  }

  Future<SyncProgress> executeSync({
    required String repoRoot,
    required SyncPlan plan,
    required AudioQuality masterQuality,
    bool keepLocalCache = false,
    String? localDownloadDirectory,
    String localFilenameTemplate = '{artist} - {title}',
    SyncCancelToken? cancelToken,
    bool approveLargeDeletion = false,
    DeviceFolder? storage,
    void Function(SyncProgress progress)? onProgress,
  }) async {
    final target = plan.target;
    final downloadQuality = _pickSyncDownloadQuality(
      masterQuality: masterQuality,
      targetFormat: target.format,
      keepLocalCache: keepLocalCache,
    );
    final isSaf = PlatformStorageService.isSafUri(target.targetPath);
    final isUsb = PlatformStorageService.isUsbUri(target.targetPath);
    final isRemoteUri = isSaf || isUsb;
    if (!isRemoteUri) {
      if (Platform.isAndroid &&
          !target.targetPath.contains('/Android/data/') &&
          !await PlatformStorageService.hasStoragePermission()) {
        throw StateError('缺少 Android 存储写入权限，请在「设置 → 存储权限」中授权，或使用 SAF 选择外接目录');
      }
      final targetDir = Directory(target.targetPath);
      if (!await targetDir.exists()) {
        throw StateError('目标文件夹不存在或设备未挂载：${target.targetPath}');
      }
    }

    final folder = storage ?? DeviceFolder(target.targetPath);
    if (folder.location != target.targetPath) throw ArgumentError('同步目录不一致');
    final document = await readManifest(target.targetPath);
    if (document.readOnly) throw StateError(document.readOnlyMessage);
    if (document.revision != plan.revision) {
      throw StateError('随身听配置已变化，请刷新后重试');
    }
    if (cancelToken?.isCancelled == true) {
      const cancelled = SyncProgress(
        stage: '已停止同步',
        completed: 0,
        total: 0,
        cancelled: true,
      );
      onProgress?.call(cancelled);
      return cancelled;
    }
    if (cancelToken == null) await folder.beginWrites();
    cancelToken?.throwIfCancelled();
    final tracksState = _extractTracksState(document.data)
      ..addAll(plan.recoveredTracks)
      ..addAll(plan.metadataRecords);
    final occupied = {
      for (final item in await folder.list()) item.name.toLowerCase(),
    };
    final journals = plan.recoveredTracks.keys.toSet();
    var revision = document.revision;
    final ownershipVerified =
        plan.failedPlaylists.isEmpty && !document.recovered;

    Future<void> saveProgress() async {
      if (cancelToken?.isCancelled == true) return;
      revision = await _writeFolderManifest(
        target: target,
        folder: folder,
        tracksState: tracksState,
        playlistRecords: plan.playlistRecords,
        revision: revision,
        ownershipVerified: ownershipVerified,
      );
      for (final key in journals.toList()) {
        if (cancelToken?.isCancelled == true) break;
        try {
          if (await folder.delete(_journalName(key))) journals.remove(key);
        } catch (_) {}
      }
    }

    for (final track in plan.uniqueTracks) {
      cancelToken?.throwIfCancelled();
      final existing = tracksState[track.uniqueKey] as Map? ?? {};
      final renamed = plan.renamedTracks[track.uniqueKey];
      tracksState[track.uniqueKey] = <String, dynamic>{
        ...existing,
        'title': track.title,
        'artist': track.artistDisplay,
        'album': track.album,
        'coverUrl': track.coverUrl,
        'durationMs': track.durationMs,
        'platformId': track.platformId,
        'songId': track.songId,
        if (renamed != null) ...{
          'filename': renamed,
          'format': target.format.id,
          'size': await folder.size(renamed),
          'sha256':
              await _matchesFile(
                folder,
                renamed,
                existing,
                actualSize: await folder.size(renamed),
                isCancelled: () => cancelToken?.isCancelled == true,
              )
              ? existing['sha256']
              : null,
        },
      };
    }

    final totalOps =
        plan.needTransferTracks.length + plan.missingMetadataTracks.length;
    var completed = 0;
    var copied = 0;
    var metadataUpdated = 0;
    final skipped = plan.alreadySyncedCount;
    var failed = 0;
    final failedTracks = <({Track track, String reason})>[];
    var wasCancelled = false;

    var downloadSpeed = 0.0;
    var writeSpeed = 0.0;
    String? deviceItem;
    String? deviceStage;
    double? writeFraction;

    void reportTransfer(String stage, String item) {
      onProgress?.call(
        SyncProgress(
          stage: deviceStage ?? stage,
          currentItem: deviceItem ?? item,
          completed: completed,
          total: totalOps,
          copiedCount: copied,
          skippedCount: skipped,
          failedCount: failed,
          metadataUpdatedCount: metadataUpdated,
          downloadBytesPerSecond: downloadSpeed,
          transferBytesPerSecond: writeSpeed,
          itemProgress: writeFraction,
          failedTracks: List.unmodifiable(failedTracks),
        ),
      );
    }

    Future<void> writeAudio(
      String name,
      File source, {
      String? expectedSha256,
      int? expectedSize,
    }) async {
      final length = await source.length();
      final clock = Stopwatch()..start();
      var lastBytes = 0;
      var lastTime = 0;
      deviceStage = '正在写入随身听';
      writeFraction = 0;
      reportTransfer(deviceStage!, '');
      try {
        await folder.put(
          name,
          source,
          expectedSha256: expectedSha256,
          expectedSize: expectedSize,
          onBytesWritten: (bytes) {
            final elapsed = clock.elapsedMicroseconds;
            if (elapsed - lastTime < 180000 && bytes < length) return;
            if (elapsed <= lastTime) return;
            writeSpeed = (bytes - lastBytes) * 1000000 / (elapsed - lastTime);
            lastBytes = bytes;
            lastTime = elapsed;
            writeFraction = length == 0 ? null : bytes / length;
            reportTransfer(deviceStage!, '');
          },
        );
      } finally {
        writeSpeed = 0;
        writeFraction = null;
      }
      deviceStage = '正在校验设备文件';
      reportTransfer(deviceStage!, '');
    }

    var pendingMetadataWrites = 0;
    for (final track in plan.missingMetadataTracks) {
      if (cancelToken?.isCancelled == true) {
        wasCancelled = true;
        break;
      }
      final filename = plan.metadataFilenames[track.uniqueKey];
      final rawRecord = tracksState[track.uniqueKey];
      if (filename == null || rawRecord is! Map) continue;
      deviceItem = track.title;
      deviceStage = '正在补全歌曲信息';
      reportTransfer(deviceStage!, track.title);
      try {
        final record = Map<String, dynamic>.from(rawRecord);
        final changed = await _repairMetadata(
          folder: folder,
          filename: filename,
          track: track,
          record: record,
          cancelToken: cancelToken,
          writeAudio: writeAudio,
        );
        tracksState[track.uniqueKey] = record;
        if (changed) {
          metadataUpdated++;
          journals.add(track.uniqueKey);
        }
        pendingMetadataWrites++;
      } catch (error) {
        if (cancelToken?.isCancelled == true) {
          wasCancelled = true;
          break;
        }
        failed++;
        failedTracks.add((track: track, reason: diagnoseFailure(error)));
      }
      completed++;
      if (pendingMetadataWrites >= 12) {
        await saveProgress();
        pendingMetadataWrites = 0;
      }
      deviceItem = null;
      deviceStage = null;
      reportTransfer('正在补全歌曲信息', track.title);
    }

    if (plan.needTransferTracks.isNotEmpty &&
        !wasCancelled &&
        cancelToken?.isCancelled != true) {
      final transferCount = plan.needTransferTracks.length;
      final ffmpegReady = await hasFfmpeg();
      final maxInFlight = (_downloadManager.maxConcurrent + 2).clamp(4, 10);
      const maxBufferedWrites = 12;

      try {
        final cacheRoot = mastersDir(repoRoot);
        await cacheRoot.create(recursive: true);
        final downloadDir = cacheRoot.path;
        final localIndex = await _LocalAudioIndex.scan(
          localDownloadDirectory,
          excludedRoots: [
            mastersDir(repoRoot).path,
            convertedDir(repoRoot).path,
          ],
        );

        final transcodeQueue =
            <
              ({Track track, File? sourceFile, String? quality, String? error})
            >[];
        final copyQueue =
            <
              ({
                Track track,
                File? sourceFile,
                File? artifact,
                String? quality,
                String? error,
              })
            >[];
        var producerDone = false;
        var transcodersDone = false;

        Future<void> producerLoop() async {
          final pending = <DownloadTask>[];
          var nextIdx = 0;
          try {
            while (nextIdx < transferCount || pending.isNotEmpty) {
              if (cancelToken?.isCancelled == true || wasCancelled) {
                for (final t in pending) {
                  if (t.isActive) {
                    _downloadManager.pauseOrCancel(t.id);
                  }
                }
                wasCancelled = true;
                break;
              }

              // Top up sliding window continuously without waiting for a whole batch
              while (nextIdx < transferCount &&
                  pending.length < maxInFlight &&
                  (transcodeQueue.length + copyQueue.length) <
                      maxBufferedWrites) {
                final track = plan.needTransferTracks[nextIdx++];
                final reusable = await _findReusableSource(
                  repoRoot: repoRoot,
                  track: track,
                  targetFormat: target.format,
                  ffmpegReady: ffmpegReady,
                  localIndex: localIndex,
                  filenameTemplate: localFilenameTemplate,
                );
                if (reusable != null) {
                  transcodeQueue.add((
                    track: track,
                    sourceFile: reusable,
                    quality: null,
                    error: null,
                  ));
                  continue;
                }
                final task = _downloadManager.enqueue(
                  track: track,
                  targetDirectory: downloadDir,
                  quality: downloadQuality,
                  filenameTemplate: '{artist} - {title} [{platform}_{id}]',
                );
                pending.add(task);
              }

              final stillActive = <DownloadTask>[];
              for (final t in pending) {
                if (t.isActive) {
                  stillActive.add(t);
                  continue;
                }
                if (t.outputPath != null &&
                    await File(t.outputPath!).exists()) {
                  transcodeQueue.add((
                    track: t.track,
                    sourceFile: File(t.outputPath!),
                    quality: t.actualQuality?.id,
                    error: null,
                  ));
                } else {
                  transcodeQueue.add((
                    track: t.track,
                    sourceFile: null,
                    quality: null,
                    error:
                        (t.errorMessage != null && t.errorMessage!.isNotEmpty)
                        ? t.errorMessage!
                        : '下载失败',
                  ));
                }
              }
              pending
                ..clear()
                ..addAll(stillActive);

              if (pending.isNotEmpty) {
                final activeTask = pending.first;
                downloadSpeed = pending.fold<double>(
                  0,
                  (sum, task) => sum + task.speedBytesPerSec,
                );
                reportTransfer('正在下载歌曲', activeTask.track.title);
              } else {
                downloadSpeed = 0;
              }

              await Future<void>.delayed(const Duration(milliseconds: 180));
            }
          } finally {
            downloadSpeed = 0;
            producerDone = true;
          }
        }

        Future<void> transcodePool() async {
          final workerCount =
              (target.format != DeviceTranscodeFormat.original && ffmpegReady)
              ? 2
              : 1;

          Future<void> worker() async {
            while (!producerDone || transcodeQueue.isNotEmpty) {
              if (cancelToken?.isCancelled == true || wasCancelled) {
                wasCancelled = true;
                break;
              }
              if (transcodeQueue.isEmpty ||
                  copyQueue.length >= maxBufferedWrites) {
                await Future<void>.delayed(const Duration(milliseconds: 80));
                continue;
              }
              final item = transcodeQueue.removeAt(0);
              if (item.sourceFile == null) {
                copyQueue.add((
                  track: item.track,
                  sourceFile: null,
                  artifact: null,
                  quality: null,
                  error: item.error ?? '下载失败',
                ));
                continue;
              }
              try {
                final transcodeOutDir = Directory(
                  p.join(convertedDir(repoRoot).path, target.format.id),
                );
                final artifact = await _transcodeIfNeeded(
                  sourceFile: item.sourceFile!,
                  track: item.track,
                  format: target.format,
                  ffmpegReady: ffmpegReady,
                  outputDir: transcodeOutDir,
                  actualQualityId: item.quality,
                  cancelToken: cancelToken,
                );
                final extension = p.extension(artifact.path).toLowerCase();
                var needsMetadata = artifact.path != item.sourceFile!.path;
                if (extension == '.mp3') {
                  final handle = await artifact.open();
                  final prefix = await handle.read(1024 * 1024);
                  await handle.close();
                  needsMetadata = MetadataTagger.missingMp3Fields(
                    prefix,
                    item.track,
                  ).isNotEmpty;
                }
                cancelToken?.throwIfCancelled();
                if (needsMetadata) {
                  final lyricsRequest = _registry
                      .byId(item.track.platformId)
                      ?.fetchLyrics(item.track)
                      .timeout(
                        const Duration(seconds: 5),
                        onTimeout: () => null,
                      )
                      .catchError((_) => null);
                  final lyrics = lyricsRequest == null
                      ? null
                      : await (cancelToken?.waitFor(lyricsRequest) ??
                            lyricsRequest);
                  cancelToken?.throwIfCancelled();
                  await MetadataTagger.embedMetadata(
                    filePath: artifact.path,
                    track: item.track,
                    lyrics: lyrics,
                    fillMissingOnly: extension == '.mp3',
                    cancelToken: cancelToken,
                  );
                }
                copyQueue.add((
                  track: item.track,
                  sourceFile: item.sourceFile,
                  artifact: artifact,
                  quality: item.quality,
                  error: null,
                ));
              } catch (e) {
                copyQueue.add((
                  track: item.track,
                  sourceFile: item.sourceFile,
                  artifact: null,
                  quality: item.quality,
                  error: e.toString(),
                ));
              }
            }
          }

          try {
            await Future.wait(List.generate(workerCount, (_) => worker()));
          } finally {
            transcodersDone = true;
          }
        }

        Object? checkpointFailure;
        int? remainingFreeSpace;
        var freeSpaceLoaded = false;
        Future<void> copyWorker() async {
          var unsavedWrites = 0;
          while (!transcodersDone || copyQueue.isNotEmpty) {
            if (cancelToken?.isCancelled == true || wasCancelled) {
              wasCancelled = true;
              break;
            }
            if (copyQueue.isEmpty) {
              await Future<void>.delayed(const Duration(milliseconds: 80));
              continue;
            }

            final item = copyQueue.removeAt(0);
            final track = item.track;
            deviceItem = track.title;
            deviceStage = '正在准备写入';
            reportTransfer(deviceStage!, track.title);

            final sourceFile = item.sourceFile;
            final artifact = item.artifact;
            if (sourceFile == null || artifact == null) {
              completed++;
              failed++;
              failedTracks.add((
                track: track,
                reason: diagnoseFailure(item.error ?? '下载失败'),
              ));
              deviceItem = null;
              deviceStage = null;
              reportTransfer('正在准备歌曲', track.title);
              continue;
            }

            try {
              final ext = p.extension(artifact.path).toLowerCase();
              final finalExt = ext.isEmpty ? '.mp3' : ext;
              final destName = _pickCleanFilename(track, finalExt, occupied);
              final artifactLen = await artifact.length();
              if (!freeSpaceLoaded) {
                remainingFreeSpace = await folder.freeSpace();
                freeSpaceLoaded = true;
              }
              if (remainingFreeSpace != null &&
                  remainingFreeSpace! < artifactLen) {
                throw StateError(
                  '设备空间不足，还差 ${artifactLen - remainingFreeSpace!} 字节',
                );
              }
              final digest = (await sha256.bind(artifact.openRead()).first)
                  .toString();
              final record = <String, dynamic>{
                'filename': destName,
                'title': track.title,
                'artist': track.artistDisplay,
                'album': track.album,
                'coverUrl': track.coverUrl,
                'durationMs': track.durationMs,
                'platformId': track.platformId,
                'songId': track.songId,
                'format': target.format.id,
                'actual_quality': item.quality ?? downloadQuality.id,
                'size': artifactLen,
                'sha256': digest,
                if (ext == '.mp3')
                  'metadata_complete':
                      await _checkLocalMp3Metadata(
                        artifact,
                        track,
                        artifactLen,
                        cancelToken: cancelToken,
                      ) ==
                      false,
                'synced_at': DateTime.now().toUtc().toIso8601String(),
              };
              final transaction = await Directory.systemTemp.createTemp(
                'music_sync_transfer_',
              );
              final staged = '.music-sync-${p.basename(transaction.path)}.tmp';
              var stagedPublished = false;
              try {
                cancelToken?.throwIfCancelled();
                await writeAudio(
                  staged,
                  artifact,
                  expectedSha256: digest,
                  expectedSize: artifactLen,
                );
                if (cancelToken?.isCancelled == true || wasCancelled) {
                  wasCancelled = true;
                  break;
                }
                // Full read-back verification before publishing. Directory
                // lookups are cached natively, so this stays a single
                // sequential pass instead of re-enumerating the folder.
                final stagedSize = await folder.size(staged);
                final stagedValid =
                    stagedSize == artifactLen &&
                    await _matchesFile(
                      folder,
                      staged,
                      record,
                      actualSize: stagedSize,
                      isCancelled: () => cancelToken?.isCancelled == true,
                    );
                if (!stagedValid) {
                  if (cancelToken?.isCancelled == true) {
                    wasCancelled = true;
                    break;
                  }
                  throw StateError('写入校验失败：$destName');
                }
                final journal = await File(
                  p.join(transaction.path, 'record.json'),
                ).writeAsString(jsonEncode(record), flush: true);
                cancelToken?.throwIfCancelled();
                final journalName = _journalName(track.uniqueKey);
                await folder.put(journalName, journal, replace: true);
                if (utf8.decode(await folder.readBytes(journalName) ?? []) !=
                    jsonEncode(record)) {
                  throw StateError('传输记录校验失败');
                }
                if (cancelToken?.isCancelled == true || wasCancelled) {
                  wasCancelled = true;
                  break;
                }
                final renamed = await folder.rename(staged, destName);
                if (renamed) {
                  stagedPublished = true;
                } else {
                  await folder.delete(staged);
                  stagedPublished = true;
                  await writeAudio(
                    destName,
                    artifact,
                    expectedSha256: digest,
                    expectedSize: artifactLen,
                  );
                }
                final sizeOnDevice = await folder.size(destName);
                // A rename keeps the already verified staging file. Providers
                // that require a second copy must also verify its contents.
                final valid =
                    sizeOnDevice == artifactLen &&
                    (renamed ||
                        await _matchesFile(
                          folder,
                          destName,
                          record,
                          actualSize: sizeOnDevice,
                          isCancelled: () => cancelToken?.isCancelled == true,
                        ));
                if (!valid) {
                  if (cancelToken?.isCancelled == true) {
                    wasCancelled = true;
                    break;
                  }
                  throw StateError('目标文件校验失败：$destName');
                }
                if (remainingFreeSpace != null) {
                  remainingFreeSpace = remainingFreeSpace! - artifactLen;
                }
                occupied.add(destName.toLowerCase());
                tracksState[track.uniqueKey] = record;
                journals.add(track.uniqueKey);
              } finally {
                if (!stagedPublished) {
                  try {
                    await folder.delete(staged);
                  } catch (_) {}
                }
                await transaction.delete(recursive: true);
              }

              completed++;
              copied++;
              unsavedWrites++;
              reportTransfer('正在同步歌曲', track.title);

              if (unsavedWrites >= 6) {
                try {
                  await saveProgress();
                  unsavedWrites = 0;
                } catch (error) {
                  checkpointFailure = error;
                  wasCancelled = true;
                  break;
                }
              }
            } catch (e) {
              if (cancelToken?.isCancelled == true) {
                wasCancelled = true;
                break;
              }
              completed++;
              failed++;
              failedTracks.add((track: track, reason: diagnoseFailure(e)));
            } finally {
              deviceItem = null;
              deviceStage = null;
            }
          }
        }

        await Future.wait([producerLoop(), transcodePool(), copyWorker()]);
        if (checkpointFailure != null) throw checkpointFailure!;
      } finally {
        // Failed, paused and cancelled runs intentionally retain the reusable
        // cache. Cleanup happens only after a complete, committed sync below.
      }
    }

    if (!wasCancelled && cancelToken?.isCancelled != true) {
      await saveProgress();
      if (failed == 0 &&
          target.deleteOrphanedOnDevice &&
          plan.failedPlaylists.isEmpty &&
          (!plan.requiresDeletionConfirmation || approveLargeDeletion)) {
        var removed = false;
        for (final orphan in plan.orphanedTracks) {
          if (cancelToken?.isCancelled == true) break;
          if (DeviceManifest.revisionOf(
                await folder.readBytes(folderManifestName),
              ) !=
              revision) {
            throw StateError('随身听配置已变化，已停止清理');
          }
          final record = tracksState[orphan.key];
          if (record is Map &&
              await _matchesFile(
                folder,
                orphan.filename,
                record,
                actualSize: await folder.size(orphan.filename),
                isCancelled: () => cancelToken?.isCancelled == true,
              ) &&
              cancelToken?.isCancelled != true &&
              await folder.delete(orphan.filename)) {
            tracksState.remove(orphan.key);
            removed = true;
          }
        }
        if (removed) await saveProgress();
      }
    }
    wasCancelled = wasCancelled || cancelToken?.isCancelled == true;
    final completedSuccessfully =
        !wasCancelled && failed == 0 && plan.failedPlaylists.isEmpty;
    if (!keepLocalCache && completedSuccessfully) {
      await _cleanupSuccessfulSyncCache(
        repoRoot: repoRoot,
        plan: plan,
        format: target.format,
      );
    }

    final finalProgress = SyncProgress(
      stage: wasCancelled ? '已取消同步' : '同步完成',
      completed: completed,
      total: totalOps,
      copiedCount: copied,
      skippedCount: skipped,
      failedCount: failed,
      metadataUpdatedCount: metadataUpdated,
      cancelled: wasCancelled,
      failedTracks: List.unmodifiable(failedTracks),
    );
    onProgress?.call(finalProgress);
    return finalProgress;
  }

  Future<File?> _findReusableSource({
    required String repoRoot,
    required Track track,
    required DeviceTranscodeFormat targetFormat,
    required bool ffmpegReady,
    required _LocalAudioIndex? localIndex,
    required String filenameTemplate,
  }) async {
    bool compatible(File file) =>
        _isCompatibleLocalSource(file, targetFormat, ffmpegReady);

    final convertedExt = _convertedExtension(targetFormat);
    if (convertedExt != null) {
      final converted = File(
        p.join(
          convertedDir(repoRoot).path,
          targetFormat.id,
          track.formatFilename('{artist} - {title}', convertedExt),
        ),
      );
      if (await converted.exists() &&
          await AudioIntegrity.isValidAudioFile(converted)) {
        return converted;
      }
    }

    final cachedMaster = await findMasterFile(repoRoot, track);
    if (cachedMaster != null &&
        compatible(cachedMaster) &&
        await AudioIntegrity.isValidAudioFile(cachedMaster)) {
      return cachedMaster;
    }

    return localIndex?.find(track, filenameTemplate, compatible);
  }

  static bool _isCompatibleLocalSource(
    File file,
    DeviceTranscodeFormat targetFormat,
    bool ffmpegReady,
  ) {
    final ext = p.extension(file.path).toLowerCase();
    if (!AudioIntegrity.audioExtensions.contains(ext)) return false;
    if (targetFormat == DeviceTranscodeFormat.original || ffmpegReady) {
      return true;
    }
    if (targetFormat == DeviceTranscodeFormat.flac) return ext == '.flac';
    return ext == '.mp3';
  }

  static String? _convertedExtension(DeviceTranscodeFormat format) {
    if (format == DeviceTranscodeFormat.flac) return '.flac';
    return format.bitrate == null ? null : '.mp3';
  }

  Future<void> _cleanupSuccessfulSyncCache({
    required String repoRoot,
    required SyncPlan plan,
    required DeviceTranscodeFormat format,
  }) async {
    try {
      final masterDir = mastersDir(repoRoot);
      if (await masterDir.exists()) {
        final cachedFiles = (await masterDir.list(followLinks: false).toList())
            .whereType<File>()
            .toList();
        for (final entity in cachedFiles) {
          final name = p.basename(entity.path).toLowerCase();
          if (plan.uniqueTracks.any(
            (track) => _cacheNameMatches(name, track),
          )) {
            try {
              await entity.delete();
            } catch (_) {}
          }
        }
      }

      final convertedExt = _convertedExtension(format);
      if (convertedExt != null) {
        final convertedRoot = Directory(
          p.join(convertedDir(repoRoot).path, format.id),
        );
        if (await convertedRoot.exists()) {
          for (final track in plan.uniqueTracks) {
            final file = File(
              p.join(
                convertedRoot.path,
                track.formatFilename('{artist} - {title}', convertedExt),
              ),
            );
            if (await file.exists()) {
              try {
                await file.delete();
              } catch (_) {}
            }
          }
        }
      }
    } catch (_) {
      // Cache cleanup is best-effort and must not turn a committed sync into a failure.
    }
  }

  static bool _cacheNameMatches(String loweredName, Track track) {
    final tag = '[${track.platformId}_${track.songId}]';
    if (loweredName.contains(tag)) return true;
    return track.platformId == 'netease' &&
        loweredName.contains('[${track.songId}]');
  }

  Future<bool> _repairMetadata({
    required DeviceFolder folder,
    required String filename,
    required Track track,
    required Map<String, dynamic> record,
    SyncCancelToken? cancelToken,
    required Future<void> Function(
      String,
      File, {
      String? expectedSha256,
      int? expectedSize,
    })
    writeAudio,
  }) async {
    cancelToken?.throwIfCancelled();
    final size = await folder.size(filename);
    if (size == null) throw StateError('设备歌曲已不存在：$filename');
    final temporary = await Directory.systemTemp.createTemp('music_sync_tags_');
    final source = File(p.join(temporary.path, 'audio.mp3'));
    File? safCache;
    try {
      if (folder.isSaf) {
        final path = await PlatformStorageService.deviceCall<String>(
          'deviceCacheSafFile',
          {
            'folder': folder.location,
            'name': filename,
            'cancellable': cancelToken != null,
          },
        );
        if (path == null) throw StateError('无法读取设备歌曲：$filename');
        safCache = File(path);
        await safCache.copy(source.path);
      } else {
        final sink = source.openWrite();
        try {
          await sink.addStream(
            folder
                .readStream(filename, size)
                .takeWhile((_) => cancelToken?.isCancelled != true),
          );
        } finally {
          await sink.close();
        }
      }
      cancelToken?.throwIfCancelled();
      if (await source.length() != size ||
          !await AudioIntegrity.isValidAudioFile(source)) {
        throw StateError('无法完整读取设备歌曲：$filename');
      }
      final before = (await sha256.bind(source.openRead()).first).toString();
      final lyricsRequest = _registry
          .byId(track.platformId)
          ?.fetchLyrics(track)
          .timeout(const Duration(seconds: 5), onTimeout: () => null)
          .catchError((_) => null);
      final lyrics = lyricsRequest == null
          ? null
          : await (cancelToken?.waitFor(lyricsRequest) ?? lyricsRequest);
      await MetadataTagger.embedMetadata(
        filePath: source.path,
        track: track,
        lyrics: lyrics,
        fillMissingOnly: true,
        cancelToken: cancelToken,
      );
      final updatedSize = await source.length();
      final needsText = await _checkLocalMp3Metadata(
        source,
        track,
        updatedSize,
        cancelToken: cancelToken,
        includeCover: false,
      );
      if (needsText != false ||
          !await AudioIntegrity.isValidAudioFile(source)) {
        throw StateError('设备歌曲的基本标签未能写入：$filename');
      }
      final digest = (await sha256.bind(source.openRead()).first).toString();
      if (digest == before) {
        record['metadata_complete'] = true;
        return false;
      }

      final updated = <String, dynamic>{
        ...record,
        'filename': filename,
        'size': updatedSize,
        'sha256': digest,
        'metadata_complete': true,
      };
      // Keep the audio suffix for DocumentsProvider rename. Use unique names
      // so a backup retained after a previous interruption cannot block retry.
      final transaction = p.basename(temporary.path);
      final staged = '.music-sync-meta-$transaction-stage.mp3';
      final backup = '.music-sync-meta-$transaction-backup.mp3';
      var backedUp = false;
      var published = false;
      var stagedPublished = false;
      try {
        cancelToken?.throwIfCancelled();
        await writeAudio(
          staged,
          source,
          expectedSha256: digest,
          expectedSize: updatedSize,
        );
        final stagedSize = await folder.size(staged);
        final stagedValid =
            stagedSize == updatedSize &&
            await _matchesFile(
              folder,
              staged,
              updated,
              actualSize: stagedSize,
              isCancelled: () => cancelToken?.isCancelled == true,
            );
        if (!stagedValid) {
          cancelToken?.throwIfCancelled();
          throw StateError('设备上的临时歌曲校验失败：$filename');
        }
        final journal = await File(p.join(temporary.path, 'repair-record.json'))
            .writeAsString(jsonEncode(updated), flush: true);
        await folder.put(_journalName(track.uniqueKey), journal, replace: true);
        cancelToken?.throwIfCancelled();
        if (!await folder.rename(filename, backup)) {
          throw StateError('设备无法为歌曲保留备份：$filename');
        }
        backedUp = true;
        if (!await folder.rename(staged, filename)) {
          throw StateError('设备无法替换歌曲：$filename');
        }
        stagedPublished = true;
        published = true;
        if (await folder.size(filename) != updatedSize) {
          throw StateError('设备歌曲替换后的大小不符：$filename');
        }
        record
          ..clear()
          ..addAll(updated);
      } catch (error) {
        if (backedUp) {
          var restored = false;
          try {
            if (published) await folder.delete(filename);
            restored = await folder.rename(backup, filename);
          } catch (_) {
            // Keep the original on the device for manual recovery.
          }
          if (!restored) throw StateError('歌曲替换未完成，原文件保存在 $backup');
        }
        rethrow;
      } finally {
        if (!stagedPublished) {
          try {
            await folder.delete(staged);
          } catch (_) {}
        }
      }
      try {
        await folder.delete(backup);
      } catch (_) {
        // The verified new file and journal are already in place.
      }
      return true;
    } finally {
      try {
        await safCache?.delete();
      } finally {
        await temporary.delete(recursive: true);
      }
    }
  }

  Future<String> _writeFolderManifest({
    required SyncTarget target,
    required DeviceFolder folder,
    required Map<String, dynamic> tracksState,
    required List<Map<String, dynamic>> playlistRecords,
    required String? revision,
    required bool ownershipVerified,
  }) => DeviceManifest.save(folder, {
    'version': DeviceManifest.version,
    'target_id': target.id,
    'name': target.name,
    'updated_at': DateTime.now().toUtc().toIso8601String(),
    'format': target.format.id,
    'delete_orphaned': target.deleteOrphanedOnDevice,
    'ownership_verified': ownershipVerified,
    'playlists': playlistRecords,
    'tracks': tracksState,
  }, revision);
}

class _LocalAudioIndex {
  _LocalAudioIndex(this._byName, this._byTag);

  final Map<String, List<File>> _byName;
  final Map<String, List<File>> _byTag;

  static Future<_LocalAudioIndex?> scan(
    String? rootPath, {
    List<String> excludedRoots = const [],
  }) async {
    if (rootPath == null || rootPath.trim().isEmpty) return null;
    final root = Directory(rootPath);
    if (!await root.exists()) return _LocalAudioIndex({}, {});
    final normalizedRoot = p.normalize(root.absolute.path);
    final excluded = excludedRoots
        .where((path) => path.trim().isNotEmpty)
        .map((path) => p.normalize(p.absolute(path)))
        .toList();
    final byName = <String, List<File>>{};
    final byTag = <String, List<File>>{};
    try {
      await for (final entity in root.list(
        recursive: true,
        followLinks: false,
      )) {
        if (entity is! File) continue;
        final normalizedPath = p.normalize(entity.absolute.path);
        if (!p.isWithin(normalizedRoot, normalizedPath) &&
            !p.equals(normalizedRoot, normalizedPath)) {
          continue;
        }
        if (excluded.any(
          (path) =>
              p.equals(path, normalizedPath) ||
              p.isWithin(path, normalizedPath),
        )) {
          continue;
        }
        final name = p.basename(entity.path);
        final lower = name.toLowerCase();
        if (lower.endsWith('.part') || lower.endsWith('.tmp')) continue;
        if (!AudioIntegrity.audioExtensions.contains(p.extension(lower))) {
          continue;
        }
        byName.putIfAbsent(lower, () => []).add(entity);
        for (final match in RegExp(r'\[([^\]]+)\]').allMatches(lower)) {
          final tag = match.group(1);
          if (tag != null && tag.isNotEmpty) {
            byTag.putIfAbsent(tag, () => []).add(entity);
          }
        }
      }
    } catch (_) {
      // Storage permission may not be granted yet. The sync can still fall
      // back to its own cache or normal network download.
    }
    return _LocalAudioIndex(byName, byTag);
  }

  Future<File?> find(
    Track track,
    String filenameTemplate,
    bool Function(File) compatible,
  ) async {
    final templates = <String>{
      filenameTemplate,
      '{artist} - {title}',
      '{title} - {artist}',
      '{platform} - {artist} - {title}',
    };
    final checked = <String>{};
    for (final template in templates) {
      for (final ext in AudioIntegrity.audioExtensions) {
        final expected = track.formatFilename(template, ext).toLowerCase();
        for (final file in _byName[expected] ?? const <File>[]) {
          if (!checked.add(file.path) || !compatible(file)) continue;
          if (await AudioIntegrity.isValidAudioFile(file)) return file;
        }
      }
    }
    final tagKeys = <String>[
      '${track.platformId}_${track.songId}'.toLowerCase(),
      if (track.platformId == 'netease') track.songId.toLowerCase(),
    ];
    for (final tag in tagKeys) {
      for (final file in _byTag[tag] ?? const <File>[]) {
        if (!checked.add(file.path) || !compatible(file)) continue;
        if (await AudioIntegrity.isValidAudioFile(file)) return file;
      }
    }
    return null;
  }
}
