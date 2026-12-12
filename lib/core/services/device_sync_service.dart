import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../models/audio_quality.dart';
import '../models/playlist.dart';
import '../models/sync_target.dart';
import '../models/track.dart';
import '../platform/platform_registry.dart';
import '../utils/file_utils.dart';
import 'download_manager.dart';

class SyncPlan {
  const SyncPlan({
    required this.target,
    required this.playlistTracks,
    required this.uniqueTracks,
    required this.missingInRepoCount,
    required this.needTransferCount,
    required this.alreadySyncedCount,
    required this.obsoleteFolders,
  });

  final SyncTarget target;
  final Map<String, List<Track>> playlistTracks;
  final List<Track> uniqueTracks;
  final int missingInRepoCount;
  final int needTransferCount;
  final int alreadySyncedCount;
  final List<String> obsoleteFolders;
}

class DeviceSyncService {
  DeviceSyncService({
    required PlatformRegistry registry,
    required DownloadManager downloadManager,
  })  : _registry = registry,
        _downloadManager = downloadManager;

  final PlatformRegistry _registry;
  final DownloadManager _downloadManager;

  Directory mastersDir(String repoRoot) => Directory(p.join(repoRoot, 'masters'));
  Directory convertedDir(String repoRoot) =>
      Directory(p.join(repoRoot, 'converted'));
  File manifestFile(String repoRoot) =>
      File(p.join(repoRoot, '.music-sync', 'manifest.json'));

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

  Future<SyncPlan> buildPlan({
    required String repoRoot,
    required SyncTarget target,
  }) async {
    final targetDir = Directory(target.targetPath);
    if (!await targetDir.exists()) {
      throw StateError('设备目录不存在或未挂载：${target.targetPath}');
    }
    if (target.boundPlaylists.isEmpty) {
      throw StateError('该设备尚未绑定任何歌单，请先在设备设置中添加歌单。');
    }

    final playlistTracks = <String, List<Track>>{};
    final uniqueByKey = <String, Track>{};

    for (final pl in target.boundPlaylists) {
      final adapter = _registry.byId(pl.platformId);
      if (adapter == null) continue;
      final detail = await adapter.getPlaylistDetail(pl.playlistId);
      playlistTracks[pl.uniqueKey] = detail.tracks;
      for (final track in detail.tracks) {
        uniqueByKey.putIfAbsent(track.uniqueKey, () => track);
      }
    }

    var missingInRepo = 0;
    for (final track in uniqueByKey.values) {
      final m = await findMasterFile(repoRoot, track);
      if (m == null) missingInRepo++;
    }

    final stateFile = File(p.join(target.targetPath, '.music-sync.json'));
    Map<String, dynamic> deviceState = {};
    if (await stateFile.exists()) {
      try {
        deviceState = jsonDecode(await stateFile.readAsString()) as Map<String, dynamic>;
      } catch (_) {}
    }
    final devicePlaylists =
        (deviceState['playlists'] as Map<String, dynamic>?) ?? {};

    var needTransfer = 0;
    var alreadySynced = 0;
    for (final pl in target.boundPlaylists) {
      final folder = safeFileName(pl.title);
      final plDir = Directory(p.join(target.targetPath, folder));
      final plState =
          (devicePlaylists[pl.uniqueKey] as Map<String, dynamic>?) ?? {};
      final tracksState = (plState['tracks'] as Map<String, dynamic>?) ?? {};
      for (final track in playlistTracks[pl.uniqueKey] ?? const <Track>[]) {
        final record = tracksState[track.uniqueKey] as Map<String, dynamic>?;
        final expectedName = record?['filename'] as String?;
        if (expectedName != null &&
            record?['format'] == target.format.id &&
            await File(p.join(plDir.path, expectedName)).exists()) {
          alreadySynced++;
        } else {
          needTransfer++;
        }
      }
    }

    final activeKeys = target.boundPlaylists.map((e) => e.uniqueKey).toSet();
    final obsolete = <String>[];
    for (final entry in devicePlaylists.entries) {
      if (!activeKeys.contains(entry.key) && entry.value is Map<String, dynamic>) {
        final folder = entry.value['folder']?.toString();
        if (folder != null && folder.isNotEmpty) {
          obsolete.add(folder);
        }
      }
    }

    return SyncPlan(
      target: target,
      playlistTracks: playlistTracks,
      uniqueTracks: uniqueByKey.values.toList(),
      missingInRepoCount: missingInRepo,
      needTransferCount: needTransfer,
      alreadySyncedCount: alreadySynced,
      obsoleteFolders: obsolete,
    );
  }

  Future<File> _prepareArtifact({
    required String repoRoot,
    required File masterFile,
    required Track track,
    required DeviceTranscodeFormat format,
    required bool ffmpegReady,
  }) async {
    final ext = p.extension(masterFile.path).toLowerCase();
    if (format == DeviceTranscodeFormat.original ||
        format.bitrate == null ||
        !ffmpegReady ||
        (ext == '.mp3' && format.bitrate == 320)) {
      return masterFile;
    }

    final bitrate = format.bitrate!;
    final cacheDir = Directory(p.join(convertedDir(repoRoot).path, 'mp3-${bitrate}k'));
    await cacheDir.create(recursive: true);
    final cachedName =
        track.formatFilename('{artist} - {title} [{platform}_{id}]', '.mp3');
    final cachedFile = File(p.join(cacheDir.path, cachedName));
    if (await cachedFile.exists()) {
      return cachedFile;
    }

    final tmpFile = File('${cachedFile.path}.tmp.mp3');
    final result = await Process.run('ffmpeg', [
      '-y',
      '-i',
      masterFile.path,
      '-vn',
      '-codec:a',
      'libmp3lame',
      '-b:a',
      '${bitrate}k',
      '-map_metadata',
      '0',
      tmpFile.path,
    ]);
    if (result.exitCode != 0 || !await tmpFile.exists()) {
      if (await tmpFile.exists()) await tmpFile.delete();
      return masterFile;
    }
    await tmpFile.rename(cachedFile.path);
    return cachedFile;
  }

  Future<SyncProgress> executeSync({
    required String repoRoot,
    required SyncPlan plan,
    required AudioQuality masterQuality,
    void Function(SyncProgress progress)? onProgress,
  }) async {
    final target = plan.target;
    final targetDir = Directory(target.targetPath);
    if (!await targetDir.exists()) {
      throw StateError('设备目录不存在或未挂载：${target.targetPath}');
    }

    await mastersDir(repoRoot).create(recursive: true);
    await manifestFile(repoRoot).parent.create(recursive: true);

    // 1. Pull missing masters into repository
    final missingTracks = <Track>[];
    for (final track in plan.uniqueTracks) {
      if (await findMasterFile(repoRoot, track) == null) {
        missingTracks.add(track);
      }
    }

    if (missingTracks.isNotEmpty) {
      onProgress?.call(SyncProgress(
        stage: '正在从云端拉取缺失母版 (${missingTracks.length} 首)',
        completed: 0,
        total: missingTracks.length,
      ));
      final tasks = _downloadManager.enqueueBatch(
        tracks: missingTracks,
        targetDirectory: mastersDir(repoRoot).path,
        quality: masterQuality,
        filenameTemplate: '{artist} - {title} [{platform}_{id}]',
      );
      while (tasks.any((t) => t.isActive)) {
        final done = tasks.where((t) => !t.isActive).length;
        onProgress?.call(SyncProgress(
          stage: '正在拉取母版到仓库',
          completed: done,
          total: tasks.length,
          currentItem: tasks.firstWhere((t) => t.isActive, orElse: () => tasks.last).track.title,
        ));
        await Future<void>.delayed(const Duration(milliseconds: 300));
      }
    }

    // 2. Sync to device folders incrementally
    final ffmpegReady = await hasFfmpeg();
    final stateFile = File(p.join(target.targetPath, '.music-sync.json'));
    Map<String, dynamic> deviceState = {};
    if (await stateFile.exists()) {
      try {
        deviceState = jsonDecode(await stateFile.readAsString()) as Map<String, dynamic>;
      } catch (_) {}
    }
    final devicePlaylists =
        (deviceState['playlists'] as Map<String, dynamic>?) ?? {};

    if (target.deleteOrphanedOnDevice) {
      for (final folder in plan.obsoleteFolders) {
        final dir = Directory(p.join(target.targetPath, folder));
        if (await dir.exists()) {
          await dir.delete(recursive: true);
        }
      }
      final activeKeys = target.boundPlaylists.map((e) => e.uniqueKey).toSet();
      devicePlaylists.removeWhere((k, _) => !activeKeys.contains(k));
    }

    var totalOps = 0;
    for (final pl in target.boundPlaylists) {
      totalOps += (plan.playlistTracks[pl.uniqueKey] ?? const []).length;
    }

    var completed = 0;
    var copied = 0;
    var skipped = 0;
    var failed = 0;

    for (final pl in target.boundPlaylists) {
      final folderName = safeFileName(pl.title);
      final plDir = Directory(p.join(target.targetPath, folderName));
      await plDir.create(recursive: true);
      final plState =
          (devicePlaylists[pl.uniqueKey] as Map<String, dynamic>?) ?? {};
      final tracksState =
          Map<String, dynamic>.from((plState['tracks'] as Map<String, dynamic>?) ?? {});

      for (final track in plan.playlistTracks[pl.uniqueKey] ?? const <Track>[]) {
        completed++;
        onProgress?.call(SyncProgress(
          stage: '正在同步到随身听：${pl.title}',
          completed: completed,
          total: totalOps,
          currentItem: track.title,
          copiedCount: copied,
          skippedCount: skipped,
          failedCount: failed,
        ));

        final master = await findMasterFile(repoRoot, track);
        if (master == null) {
          failed++;
          continue;
        }

        try {
          final artifact = await _prepareArtifact(
            repoRoot: repoRoot,
            masterFile: master,
            track: track,
            format: target.format,
            ffmpegReady: ffmpegReady,
          );
          final srcHash = await computeFileSha256(artifact);
          final destName = p.basename(artifact.path);
          final destFile = File(p.join(plDir.path, destName));
          final prev = tracksState[track.uniqueKey] as Map<String, dynamic>?;

          if (prev != null &&
              prev['sha256'] == srcHash &&
              prev['filename'] == destName &&
              await destFile.exists()) {
            skipped++;
            continue;
          }

          final tmpDest = File('${destFile.path}.sync.tmp');
          await artifact.copy(tmpDest.path);
          await tmpDest.rename(destFile.path);
          tracksState[track.uniqueKey] = {
            'filename': destName,
            'sha256': srcHash,
            'format': target.format.id,
            'size': await destFile.length(),
          };
          copied++;
        } catch (_) {
          failed++;
        }
      }

      devicePlaylists[pl.uniqueKey] = {
        'folder': folderName,
        'title': pl.title,
        'tracks': tracksState,
      };
    }

    deviceState['playlists'] = devicePlaylists;
    deviceState['updated_at'] = DateTime.now().toIso8601String();
    final tmpState = File('${stateFile.path}.tmp');
    await tmpState.writeAsString(
      const JsonEncoder.withIndent('  ').convert(deviceState),
      flush: true,
    );
    await tmpState.rename(stateFile.path);

    // Also update repository manifest snapshot
    await _writeManifest(repoRoot, plan.uniqueTracks, target.boundPlaylists);

    final finalProgress = SyncProgress(
      stage: '同步完成',
      completed: totalOps,
      total: totalOps,
      copiedCount: copied,
      skippedCount: skipped,
      failedCount: failed,
    );
    onProgress?.call(finalProgress);
    return finalProgress;
  }

  Future<void> _writeManifest(
    String repoRoot,
    List<Track> tracks,
    List<PlaylistSummary> playlists,
  ) async {
    final mf = manifestFile(repoRoot);
    await mf.parent.create(recursive: true);
    final data = {
      'version': 4,
      'updated_at': DateTime.now().toIso8601String(),
      'playlists': playlists.map((p) => p.toJson()).toList(),
      'tracks': {for (final t in tracks) t.uniqueKey: t.toJson()},
    };
    final tmp = File('${mf.path}.tmp');
    await tmp.writeAsString(
      const JsonEncoder.withIndent('  ').convert(data),
      flush: true,
    );
    await tmp.rename(mf.path);
  }
}
