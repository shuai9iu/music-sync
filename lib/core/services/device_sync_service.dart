import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../models/audio_quality.dart';
import '../models/download_task.dart';
import '../models/playlist.dart';
import '../models/sync_target.dart';
import '../models/track.dart';
import '../platform/platform_registry.dart';
import '../utils/audio_integrity.dart';
import '../utils/file_utils.dart';
import 'download_manager.dart';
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
  });

  final SyncTarget target;
  final List<Track> uniqueTracks;
  final List<Track> needTransferTracks;
  final int alreadySyncedCount;
  final List<({String key, String filename})> orphanedTracks;
  final Map<String, String> renamedTracks;
  final bool manifestWasCorrupted;
  final int manifestRecoveredCount;

  int get needTransferCount => needTransferTracks.length;
}

class DeviceSyncService {
  DeviceSyncService({
    required PlatformRegistry registry,
    required DownloadManager downloadManager,
  })  : _registry = registry,
        _downloadManager = downloadManager;

  final PlatformRegistry _registry;
  final DownloadManager _downloadManager;

  static const String folderManifestName = '.music-sync.json';

  Directory mastersDir(String repoRoot) => Directory(p.join(repoRoot, 'masters'));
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

  Future<({Map<String, dynamic> manifest, bool wasCorrupted, int salvagedCount})>
      _readFolderManifestWithStatus(String folderPath) async {
    String? raw;
    String? backupRaw;
    if (PlatformStorageService.isUsbUri(folderPath)) {
      raw = await PlatformStorageService.usbReadText(
        folderPath,
        folderManifestName,
      );
    } else if (PlatformStorageService.isSafUri(folderPath)) {
      raw = await PlatformStorageService.safReadText(
        folderPath,
        folderManifestName,
      );
    } else {
      final file = File(p.join(folderPath, folderManifestName));
      if (await file.exists()) {
        try {
          raw = await file.readAsString();
        } catch (_) {}
      }
      final bakFile = File(p.join(folderPath, '$folderManifestName.bak'));
      if (await bakFile.exists()) {
        try {
          backupRaw = await bakFile.readAsString();
        } catch (_) {}
      }
    }

    if (raw == null || raw.trim().isEmpty) {
      if (backupRaw != null && backupRaw.trim().isNotEmpty) {
        final bakParsed = _tryParseCleanManifest(backupRaw);
        if (bakParsed != null) {
          final tracks = _extractTracksState(bakParsed);
          return (
            manifest: bakParsed,
            wasCorrupted: true,
            salvagedCount: tracks.length,
          );
        }
      }
      return (manifest: <String, dynamic>{}, wasCorrupted: false, salvagedCount: 0);
    }

    final cleaned = raw.replaceAll('\x00', '').trim();
    final parsed = _tryParseCleanManifest(cleaned);
    if (parsed != null) {
      final rawTracks = parsed['tracks'];
      var hadBadEntries = false;
      if (rawTracks is Map) {
        final cleanTracks = <String, dynamic>{};
        for (final entry in rawTracks.entries) {
          final key = entry.key.toString();
          final val = entry.value;
          if (val is Map &&
              val['filename'] != null &&
              val['filename'].toString().isNotEmpty) {
            cleanTracks[key] = Map<String, dynamic>.from(val);
          } else {
            hadBadEntries = true;
          }
        }
        parsed['tracks'] = cleanTracks;
      } else if (rawTracks != null) {
        hadBadEntries = true;
        parsed['tracks'] = <String, dynamic>{};
      }
      return (
        manifest: parsed,
        wasCorrupted: hadBadEntries,
        salvagedCount: hadBadEntries ? _extractTracksState(parsed).length : 0,
      );
    }

    // Primary manifest is corrupted JSON: salvage entries & compare with .bak
    final salvaged = salvageCorruptedManifest(cleaned);
    final salvagedTracks = _extractTracksState(salvaged);
    if (backupRaw != null && backupRaw.trim().isNotEmpty) {
      final bakParsed = _tryParseCleanManifest(backupRaw.replaceAll('\x00', '').trim());
      if (bakParsed != null) {
        final bakTracks = _extractTracksState(bakParsed);
        // Merge salvaged entries on top of backup so newest intact records win
        final mergedTracks = <String, dynamic>{...bakTracks, ...salvagedTracks};
        bakParsed['tracks'] = mergedTracks;
        return (
          manifest: bakParsed,
          wasCorrupted: true,
          salvagedCount: mergedTracks.length,
        );
      }
    }
    return (
      manifest: salvaged,
      wasCorrupted: true,
      salvagedCount: salvagedTracks.length,
    );
  }

  static Map<String, dynamic>? _tryParseCleanManifest(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) return decoded;
    } catch (_) {}
    return null;
  }

  /// Attempts to recover intact metadata and track entries from a partially
  /// corrupted or truncated `.music-sync.json` string.
  static Map<String, dynamic> salvageCorruptedManifest(String raw) {
    final cleaned = raw.replaceAll('\x00', '').trim();
    if (cleaned.isEmpty) return {};

    final result = <String, dynamic>{};
    for (final field in ['target_id', 'name', 'format']) {
      final m = RegExp('"$field"\\s*:\\s*"([^"]*)"').firstMatch(cleaned);
      if (m != null) {
        result[field] = m.group(1);
      }
    }

    // Salvage playlists array or individual playlist objects
    final playlists = <Map<String, dynamic>>[];
    final plRegex = RegExp(
      r'\{\s*"platformId"\s*:\s*"[^"]*"\s*,\s*"playlistId"\s*:\s*"[^"]*"\s*,\s*"title"\s*:\s*"[^"]*"\s*\}',
    );
    for (final m in plRegex.allMatches(cleaned)) {
      try {
        final decoded = jsonDecode(m.group(0)!);
        if (decoded is Map<String, dynamic>) {
          playlists.add(decoded);
        }
      } catch (_) {}
    }
    if (playlists.isNotEmpty) {
      result['playlists'] = playlists;
    }

    // Salvage individual track objects: "<platform>_<id>": { ... }
    final tracks = <String, dynamic>{};
    final keyRegex = RegExp(r'"([a-z0-9_]+_[^"\\]+)"\s*:\s*\{');
    for (final m in keyRegex.allMatches(cleaned)) {
      final key = m.group(1)!;
      if (key == 'tracks' || key == 'playlists') continue;
      final objStart = m.end - 1;
      var depth = 0;
      var inString = false;
      var escaped = false;
      int? objEnd;
      for (var i = objStart; i < cleaned.length; i++) {
        final ch = cleaned.codeUnitAt(i);
        if (escaped) {
          escaped = false;
          continue;
        }
        if (ch == 0x5C /* \ */) {
          escaped = true;
          continue;
        }
        if (ch == 0x22 /* " */) {
          inString = !inString;
          continue;
        }
        if (inString) continue;
        if (ch == 0x7B /* { */) {
          depth++;
        } else if (ch == 0x7D /* } */) {
          depth--;
          if (depth == 0) {
            objEnd = i + 1;
            break;
          }
        }
      }
      if (objEnd == null) continue;
      try {
        final decoded = jsonDecode(cleaned.substring(objStart, objEnd));
        if (decoded is Map<String, dynamic> &&
            decoded['filename'] != null &&
            decoded['filename'].toString().isNotEmpty) {
          tracks[key] = decoded;
        }
      } catch (_) {}
    }
    if (tracks.isNotEmpty) {
      result['tracks'] = tracks;
    }
    return result;
  }

  Future<Map<String, dynamic>> _readFolderManifest(String folderPath) async {
    final res = await _readFolderManifestWithStatus(folderPath);
    return res.manifest;
  }

  Future<FolderManifestPreview?> inspectFolderManifest(String folderPath) async {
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
  }) async {
    final isSaf = PlatformStorageService.isSafUri(target.targetPath);
    final isUsb = PlatformStorageService.isUsbUri(target.targetPath);
    final isRemoteUri = isSaf || isUsb;
    if (!isRemoteUri) {
      final targetDir = Directory(target.targetPath);
      if (!await targetDir.exists() && !await targetDir.parent.exists()) {
        throw StateError('目标文件夹不存在或设备未挂载：${target.targetPath}');
      }
    }
    if (target.boundPlaylists.isEmpty) {
      throw StateError('该文件夹尚未绑定云端歌单，请先在规则中绑定歌单。');
    }

    final uniqueByKey = <String, Track>{};
    final seenContentSigs = <String>{};
    for (final pl in target.boundPlaylists) {
      final adapter = _registry.byId(pl.platformId);
      if (adapter == null) continue;
      final detail = await adapter.getPlaylistDetail(pl.playlistId);
      for (final track in detail.tracks) {
        if (uniqueByKey.containsKey(track.uniqueKey)) continue;
        final sig = _normalizeTrackSignature(track);
        if (sig.isNotEmpty && !seenContentSigs.add(sig)) {
          continue;
        }
        uniqueByKey[track.uniqueKey] = track;
      }
    }

    final manifestStatus = await _readFolderManifestWithStatus(target.targetPath);
    final manifest = manifestStatus.manifest;
    final tracksState = _extractTracksState(manifest);
    var recoveredCount = manifestStatus.salvagedCount;
    final remoteFiles = isUsb
        ? await PlatformStorageService.usbListFiles(target.targetPath)
        : isSaf
            ? await PlatformStorageService.safListFiles(target.targetPath)
            : const <String, int>{};

    final localFiles = <String, int>{};
    if (!isRemoteUri) {
      final targetDir = Directory(target.targetPath);
      if (await targetDir.exists()) {
        await for (final entity in targetDir.list()) {
          if (entity is File) {
            final base = p.basename(entity.path);
            if (base.startsWith('.') ||
                base.endsWith('.tmp') ||
                base.endsWith('.part')) {
              continue;
            }
            try {
              localFiles[base] = await entity.length();
            } catch (_) {}
          }
        }
      }
    }

    final dirFiles = isRemoteUri ? remoteFiles : localFiles;
    final claimedFilenames = <String>{
      for (final v in tracksState.values)
        if (v is Map && v['filename'] != null && dirFiles.containsKey(v['filename'].toString()))
          v['filename'].toString(),
    };

    final needTransfer = <Track>[];
    final renamedTracks = <String, String>{};
    var alreadySynced = 0;

    for (final track in uniqueByKey.values) {
      final record = tracksState[track.uniqueKey] as Map<String, dynamic>?;
      final expectedName = record?['filename'] as String?;
      if (expectedName != null &&
          expectedName.isNotEmpty &&
          record?['format'] == target.format.id) {
        final expectedSize = (record?['size'] as num?)?.toInt();
        if (isRemoteUri) {
          final actualSize = remoteFiles[expectedName];
          final sizeOk = actualSize != null &&
              (expectedSize != null && expectedSize > 0
                  ? actualSize == expectedSize
                  : actualSize >= AudioIntegrity.minValidBytes);
          if (sizeOk) {
            alreadySynced++;
            continue;
          }
        } else {
          final destFile = File(p.join(target.targetPath, expectedName));
          if (await AudioIntegrity.isValidAudioFile(destFile)) {
            alreadySynced++;
            continue;
          }
        }

        // Check if the user accidentally renamed this file in the target folder
        if (expectedSize != null && expectedSize > AudioIntegrity.minValidBytes) {
          final expectedExt = p.extension(expectedName).toLowerCase();
          String? renamedMatch;
          for (final entry in dirFiles.entries) {
            if (claimedFilenames.contains(entry.key)) continue;
            if (entry.value == expectedSize &&
                p.extension(entry.key).toLowerCase() == expectedExt) {
              renamedMatch = entry.key;
              break;
            }
          }
          if (renamedMatch != null) {
            claimedFilenames.add(renamedMatch);
            renamedTracks[track.uniqueKey] = renamedMatch;
            alreadySynced++;
            continue;
          }
        }
      } else if (manifestStatus.wasCorrupted) {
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
            matchedName = entry.key;
            break;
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

    final orphaned = <({String key, String filename})>[];
    for (final entry in tracksState.entries) {
      if (!uniqueByKey.containsKey(entry.key) &&
          entry.value is Map<String, dynamic>) {
        final fname = entry.value['filename']?.toString() ?? '';
        if (fname.isNotEmpty) {
          orphaned.add((key: entry.key, filename: fname));
        }
      }
    }

    return SyncPlan(
      target: target,
      uniqueTracks: uniqueByKey.values.toList(),
      needTransferTracks: needTransfer,
      alreadySyncedCount: alreadySynced,
      orphanedTracks: orphaned,
      renamedTracks: renamedTracks,
      manifestWasCorrupted: manifestStatus.wasCorrupted,
      manifestRecoveredCount: recoveredCount,
    );
  }

  static String _normalizeTrackSignature(Track track) {
    final normTitle = track.title
        .toLowerCase()
        .replaceAll('（', '(')
        .replaceAll('）', ')')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (normTitle.isEmpty) return '';
    final normArtists = track.artists
        .map((a) => a.toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim())
        .where((a) => a.isNotEmpty)
        .join(',');
    return '$normTitle|$normArtists';
  }

  static String diagnoseFailure(Object error) {
    final raw = error.toString();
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

  Future<File> _transcodeIfNeeded({
    required File sourceFile,
    required Track track,
    required DeviceTranscodeFormat format,
    required bool ffmpegReady,
    required Directory outputDir,
    String? actualQualityId,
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
      final result = await Process.run('ffmpeg', [
        '-y',
        '-i',
        sourceFile.path,
        '-vn',
        '-codec:a',
        'flac',
        '-map_metadata',
        '0',
        tmpFile.path,
      ]);
      if (result.exitCode != 0 || !await tmpFile.exists()) {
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
    final result = await Process.run('ffmpeg', [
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
    ]);
    if (result.exitCode != 0 || !await tmpFile.exists()) {
      if (await tmpFile.exists()) await tmpFile.delete();
      return sourceFile;
    }
    await tmpFile.rename(outFile.path);
    return outFile;
  }

  String _pickCleanFilename({
    required Track track,
    required String ext,
    required Map<String, dynamic> tracksState,
  }) {
    final existing = tracksState[track.uniqueKey] as Map<String, dynamic>?;
    final existingName = existing?['filename']?.toString() ?? '';
    if (existingName.isNotEmpty &&
        p.extension(existingName).toLowerCase() == ext.toLowerCase()) {
      return existingName;
    }

    final usedByOthers = <String>{};
    for (final e in tracksState.entries) {
      if (e.key != track.uniqueKey && e.value is Map) {
        final fn = e.value['filename']?.toString() ?? '';
        if (fn.isNotEmpty) usedByOthers.add(fn.toLowerCase());
      }
    }

    final base = safeFileName('${track.artistDisplay} - ${track.title}');
    var candidate = '$base$ext';
    var n = 2;
    while (usedByOthers.contains(candidate.toLowerCase())) {
      candidate = '$base ($n)$ext';
      n++;
    }
    return candidate;
  }

  Future<SyncProgress> executeSync({
    required String repoRoot,
    required SyncPlan plan,
    required AudioQuality masterQuality,
    bool keepLocalCache = false,
    SyncCancelToken? cancelToken,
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
      if (!await targetDir.exists() && !await targetDir.parent.exists()) {
        throw StateError('目标文件夹不存在或设备未挂载：${target.targetPath}');
      }
      await targetDir.create(recursive: true);
    }

    final manifestStatus = await _readFolderManifestWithStatus(target.targetPath);
    final manifest = manifestStatus.manifest;
    final tracksState = _extractTracksState(manifest);
    var recoveredCount = manifestStatus.salvagedCount;

    // 0. Re-link any files the user accidentally renamed
    var manifestDirty = false;
    if (plan.renamedTracks.isNotEmpty) {
      for (final entry in plan.renamedTracks.entries) {
        final existingRec = tracksState[entry.key];
        if (existingRec is Map<String, dynamic>) {
          existingRec['filename'] = entry.value;
          manifestDirty = true;
        }
      }
    }

    // 1. Delete orphaned files if enabled
    if (target.deleteOrphanedOnDevice && plan.orphanedTracks.isNotEmpty) {
      for (final orphan in plan.orphanedTracks) {
        if (isUsb) {
          await PlatformStorageService.usbDelete(
            target.targetPath,
            orphan.filename,
          );
        } else if (isSaf) {
          await PlatformStorageService.safDelete(
            target.targetPath,
            orphan.filename,
          );
        } else {
          final f = File(p.join(target.targetPath, orphan.filename));
          if (await f.exists()) {
            await f.delete();
          }
        }
        tracksState.remove(orphan.key);
        manifestDirty = true;
      }
      if (manifestDirty) {
        await _writeFolderManifest(
          target: target,
          tracksState: tracksState,
          isSaf: isSaf,
        );
        manifestDirty = false;
      }
    } else if (manifestDirty) {
      await _writeFolderManifest(
        target: target,
        tracksState: tracksState,
        isSaf: isSaf,
      );
      manifestDirty = false;
    }

    final totalOps = plan.needTransferTracks.length;
    var completed = 0;
    var copied = 0;
    final skipped = plan.alreadySyncedCount;
    var failed = 0;
    final failedTracks = <({Track track, String reason})>[];
    var wasCancelled = false;

    if (totalOps > 0) {
      final ffmpegReady = await hasFfmpeg();
      final maxInFlight = (_downloadManager.maxConcurrent + 2).clamp(4, 10);
      const maxBufferedWrites = 12;

      Directory? tempStageDir;
      try {
        final String downloadDir;
        if (keepLocalCache) {
          await mastersDir(repoRoot).create(recursive: true);
          downloadDir = mastersDir(repoRoot).path;
        } else {
          tempStageDir =
              await Directory.systemTemp.createTemp('music_sync_stage_');
          downloadDir = tempStageDir.path;
        }

        final transcodeQueue = <({
          Track track,
          File? sourceFile,
          String? quality,
          String? error,
        })>[];
        final copyQueue = <({
          Track track,
          File? sourceFile,
          File? artifact,
          String? quality,
          String? error,
        })>[];
        var producerDone = false;
        var transcodersDone = false;
        var activeDownloads = <DownloadTask>[];
        var currentDownloadSpeed = 0.0;
        var currentTransferSpeed = 0.0;

        Future<void> producerLoop() async {
          final pending = <DownloadTask>[];
          var nextIdx = 0;
          try {
            while (nextIdx < totalOps || pending.isNotEmpty) {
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
              while (nextIdx < totalOps &&
                  pending.length < maxInFlight &&
                  (transcodeQueue.length + copyQueue.length) <
                      maxBufferedWrites) {
                final track = plan.needTransferTracks[nextIdx++];
                if (keepLocalCache) {
                  final m = await findMasterFile(repoRoot, track);
                  if (m != null) {
                    transcodeQueue.add((
                      track: track,
                      sourceFile: m,
                      quality: null,
                      error: null,
                    ));
                    continue;
                  }
                }
                final task = _downloadManager.enqueue(
                  track: track,
                  targetDirectory: downloadDir,
                  quality: downloadQuality,
                  filenameTemplate: keepLocalCache
                      ? '{artist} - {title} [{platform}_{id}]'
                      : '{platform}_{id}',
                );
                pending.add(task);
              }

              activeDownloads = pending;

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
                currentDownloadSpeed = pending.fold<double>(
                  0,
                  (sum, t) => sum + t.speedBytesPerSec,
                );
                onProgress?.call(SyncProgress(
                  stage: '正在下载并写入「${target.name}」',
                  completed: completed,
                  total: totalOps,
                  currentItem: activeTask.track.title,
                  copiedCount: copied,
                  skippedCount: skipped,
                  failedCount: failed,
                  bytesPerSecond: currentDownloadSpeed + currentTransferSpeed,
                  downloadBytesPerSecond: currentDownloadSpeed,
                  transferBytesPerSecond: currentTransferSpeed,
                  itemProgress: activeTask.progress,
                  failedTracks: List.unmodifiable(failedTracks),
                ));
              } else {
                currentDownloadSpeed = 0.0;
              }

              await Future<void>.delayed(const Duration(milliseconds: 180));
            }
          } finally {
            activeDownloads = <DownloadTask>[];
            currentDownloadSpeed = 0.0;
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
                final transcodeOutDir = keepLocalCache
                    ? Directory(p.join(
                        convertedDir(repoRoot).path,
                        target.format.id,
                      ))
                    : Directory(p.join(tempStageDir!.path, 'out'));
                final artifact = await _transcodeIfNeeded(
                  sourceFile: item.sourceFile!,
                  track: item.track,
                  format: target.format,
                  ffmpegReady: ffmpegReady,
                  outputDir: transcodeOutDir,
                  actualQualityId: item.quality,
                );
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
            await Future.wait(
              List.generate(workerCount, (_) => worker()),
            );
          } finally {
            transcodersDone = true;
          }
        }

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
            completed++;
            final downloadingNow = activeDownloads.any((t) => t.isActive);
            onProgress?.call(SyncProgress(
              stage: downloadingNow
                  ? '正在下载并写入「${target.name}」'
                  : '正在写入「${target.name}」',
              completed: completed,
              total: totalOps,
              currentItem: track.title,
              copiedCount: copied,
              skippedCount: skipped,
              failedCount: failed,
              bytesPerSecond: currentDownloadSpeed + currentTransferSpeed,
              downloadBytesPerSecond: currentDownloadSpeed,
              transferBytesPerSecond: currentTransferSpeed,
              failedTracks: List.unmodifiable(failedTracks),
            ));

            final sourceFile = item.sourceFile;
            final artifact = item.artifact;
            if (sourceFile == null || artifact == null) {
              failed++;
              failedTracks.add((
                track: track,
                reason: diagnoseFailure(item.error ?? '下载失败'),
              ));
              continue;
            }

            try {
              final copyStart = DateTime.now();
              final ext = p.extension(artifact.path).toLowerCase();
              final finalExt = ext.isEmpty ? '.mp3' : ext;
              final prevFilename =
                  (tracksState[track.uniqueKey] as Map?)?['filename']
                          ?.toString() ??
                      '';
              final destName = _pickCleanFilename(
                track: track,
                ext: finalExt,
                tracksState: tracksState,
              );

              if (isUsb) {
                final ok = await PlatformStorageService.usbWriteFile(
                  usbUri: target.targetPath,
                  fileName: destName,
                  localPath: artifact.path,
                );
                if (cancelToken?.isCancelled == true || wasCancelled) {
                  wasCancelled = true;
                  break;
                }
                if (!ok) {
                  throw StateError('USB 直连写入失败：$destName');
                }
              } else if (isSaf) {
                final ok = await PlatformStorageService.safWriteFile(
                  treeUri: target.targetPath,
                  fileName: destName,
                  localPath: artifact.path,
                  mimeType: AudioIntegrity.mimeTypeForExtension(finalExt),
                );
                if (cancelToken?.isCancelled == true || wasCancelled) {
                  wasCancelled = true;
                  break;
                }
                if (!ok) {
                  throw StateError('SAF 写入失败：$destName');
                }
              } else {
                final destFile = File(p.join(target.targetPath, destName));
                final tmpDest = File('${destFile.path}.sync.tmp');
                await artifact.copy(tmpDest.path);
                await tmpDest.rename(destFile.path);
                if (cancelToken?.isCancelled == true || wasCancelled) {
                  wasCancelled = true;
                  break;
                }
              }

              // Clean up previous format file (e.g. old .mp3 replaced by .flac)
              if (prevFilename.isNotEmpty && prevFilename != destName) {
                try {
                  if (isUsb) {
                    await PlatformStorageService.usbDelete(
                      target.targetPath,
                      prevFilename,
                    );
                  } else if (isSaf) {
                    await PlatformStorageService.safDelete(
                      target.targetPath,
                      prevFilename,
                    );
                  } else {
                    final oldFile = File(p.join(target.targetPath, prevFilename));
                    if (await oldFile.exists()) {
                      await oldFile.delete();
                    }
                  }
                } catch (_) {}
              }

              final artifactLen = await artifact.length();
              final elapsedMs =
                  DateTime.now().difference(copyStart).inMilliseconds;
              final writeSpeed = elapsedMs > 0
                  ? artifactLen * 1000.0 / elapsedMs
                  : 0.0;
              currentTransferSpeed = writeSpeed;

              tracksState[track.uniqueKey] = {
                'filename': destName,
                'title': track.title,
                'artist': track.artistDisplay,
                'format': target.format.id,
                'actual_quality': item.quality ?? downloadQuality.id,
                'size': artifactLen,
                'synced_at': DateTime.now().toIso8601String(),
              };
              copied++;
              unsavedWrites++;
              onProgress?.call(SyncProgress(
                stage: downloadingNow
                    ? '正在下载并写入「${target.name}」'
                    : '正在写入「${target.name}」',
                completed: completed,
                total: totalOps,
                currentItem: track.title,
                copiedCount: copied,
                skippedCount: skipped,
                failedCount: failed,
                bytesPerSecond: writeSpeed + currentDownloadSpeed,
                downloadBytesPerSecond: currentDownloadSpeed,
                transferBytesPerSecond: writeSpeed,
                itemProgress: 1.0,
                failedTracks: List.unmodifiable(failedTracks),
              ));

              if (unsavedWrites >= 6) {
                await _writeFolderManifest(
                  target: target,
                  tracksState: tracksState,
                  isSaf: isSaf,
                );
                unsavedWrites = 0;
              }
            } catch (e) {
              failed++;
              failedTracks.add((
                track: track,
                reason: diagnoseFailure(e),
              ));
            } finally {
              if (!keepLocalCache) {
                try {
                  if (artifact.path != sourceFile.path &&
                      await artifact.exists()) {
                    await artifact.delete();
                  }
                } catch (_) {}
                try {
                  if (await sourceFile.exists()) {
                    await sourceFile.delete();
                  }
                } catch (_) {}
              }
            }
          }

          if (unsavedWrites > 0) {
            await _writeFolderManifest(
              target: target,
              tracksState: tracksState,
              isSaf: isSaf,
            );
          }
        }

        await Future.wait([producerLoop(), transcodePool(), copyWorker()]);
      } finally {
        if (tempStageDir != null && await tempStageDir.exists()) {
          try {
            await tempStageDir.delete(recursive: true);
          } catch (_) {}
        }
      }
    }

    // Ensure manifest is written at least once (even when 0 new tracks needed)
    if (manifest.isEmpty || copied == 0) {
      await _writeFolderManifest(
        target: target,
        tracksState: tracksState,
        isSaf: isSaf,
      );
    }

    final finalProgress = SyncProgress(
      stage: wasCancelled ? '已取消同步' : '同步完成',
      completed: completed,
      total: totalOps,
      copiedCount: copied,
      skippedCount: skipped,
      failedCount: failed,
      cancelled: wasCancelled,
      failedTracks: List.unmodifiable(failedTracks),
    );
    onProgress?.call(finalProgress);
    return finalProgress;
  }

  Future<void> _writeFolderManifest({
    required SyncTarget target,
    required Map<String, dynamic> tracksState,
    required bool isSaf,
  }) async {
    final newManifest = <String, dynamic>{
      'version': 2,
      'target_id': target.id,
      'name': target.name,
      'updated_at': DateTime.now().toIso8601String(),
      'format': target.format.id,
      'playlists': target.boundPlaylists
          .map((pl) => {
                'platformId': pl.platformId,
                'playlistId': pl.playlistId,
                'title': pl.title,
              })
          .toList(),
      'tracks': tracksState,
    };
    final manifestJson = const JsonEncoder.withIndent('  ').convert(newManifest);
    if (PlatformStorageService.isUsbUri(target.targetPath)) {
      final tmpDir = await Directory.systemTemp.createTemp('music_sync_mf_');
      try {
        final tmpMf = File(p.join(tmpDir.path, folderManifestName));
        await tmpMf.writeAsString(manifestJson, flush: true);
        await PlatformStorageService.usbWriteFile(
          usbUri: target.targetPath,
          fileName: folderManifestName,
          localPath: tmpMf.path,
        );
      } finally {
        try {
          await tmpDir.delete(recursive: true);
        } catch (_) {}
      }
    } else if (isSaf) {
      final tmpDir = await Directory.systemTemp.createTemp('music_sync_mf_');
      try {
        final tmpMf = File(p.join(tmpDir.path, folderManifestName));
        await tmpMf.writeAsString(manifestJson, flush: true);
        await PlatformStorageService.safWriteFile(
          treeUri: target.targetPath,
          fileName: folderManifestName,
          localPath: tmpMf.path,
          mimeType: 'application/json',
        );
      } finally {
        try {
          await tmpDir.delete(recursive: true);
        } catch (_) {}
      }
    } else {
      final stateFile = File(p.join(target.targetPath, folderManifestName));
      if (await stateFile.exists()) {
        try {
          await stateFile.copy('${stateFile.path}.bak');
        } catch (_) {}
      }
      final tmpState = File('${stateFile.path}.tmp');
      await tmpState.writeAsString(manifestJson, flush: true);
      await tmpState.rename(stateFile.path);
    }
  }
}
