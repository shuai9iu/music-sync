import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../models/audio_quality.dart';
import '../models/audio_length.dart';
import '../models/download_task.dart';
import '../models/playlist.dart';
import '../models/sync_target.dart';
import '../models/track.dart';
import '../platform/platform_registry.dart';
import '../utils/audio_integrity.dart';
import '../utils/file_utils.dart';
import 'device_manifest.dart';
import 'device_storage.dart';
import 'device_health.dart';
import 'download_manager.dart';
import 'metadata_tagger.dart';
import 'local_audio_index.dart';
import 'platform_storage_service.dart';
import 'song_metadata.dart';
import 'lrc_codec.dart';
import 'transfer_signal.dart';

import 'sync_plan.dart';
export 'sync_plan.dart';

class DeviceSyncService {
  DeviceSyncService({
    required PlatformRegistry registry,
    required DownloadManager downloadManager,
  }) : _registry = registry,
       _downloadManager = downloadManager;

  final PlatformRegistry _registry;
  final DownloadManager _downloadManager;
  void Function(String event, Map<String, Object?> data)? onLog;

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
      downloadLyrics: data['download_lyrics'] == true,
      lrcEncoding: LrcEncoding.fromId(data['lrc_encoding']),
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

  static String _sidecarName(String audioName) =>
      '${p.basenameWithoutExtension(audioName)}.lrc';

  static bool _needsSidecar(
    String key,
    Map<String, dynamic> tracks,
    Map<String, String> renamed,
    Set<String> files,
    LrcEncoding encoding,
  ) {
    final record = tracks[key];
    if (record is! Map) return false;
    final audio = renamed[key] ?? record['filename']?.toString();
    if (audio == null || !files.contains(audio.toLowerCase())) return false;
    final name = _sidecarName(audio);
    if (files.contains(name.toLowerCase())) {
      final owned = record['lyrics_file'];
      return owned is Map &&
          owned['filename'] == name &&
          owned['sha256'] is String &&
          owned['encoding'] != encoding.name;
    }
    return (!_checkedRecently(record['lyrics_checked_at']) ||
        record['lyrics_file'] is Map ||
        renamed.containsKey(key));
  }

  // Only migrate a verified, app-owned sidecar. No music or lyrics request is
  // required. Keep the old bytes until publication and readback both succeed.
  static Future<bool> _convertOwnedLyrics({
    required DeviceFolder folder,
    required Directory staging,
    required String name,
    required Map record,
    required LrcEncoding encoding,
    SyncCancelToken? cancelToken,
  }) async {
    final old = record['lyrics_file'];
    if (old is! Map ||
        old['filename'] != name ||
        old['encoding'] == encoding.name ||
        old['sha256'] is! String) {
      return false;
    }
    final size = await folder.size(name);
    if (size == null || size <= 0 || size > 512 * 1024) return false;
    final input = await folder.readRange(name, 0, size + 1);
    if (input == null || input.length != size) return false;
    if (size != old['size'] ||
        sha256.convert(input).toString() != old['sha256']) {
      // A manually edited sidecar no longer belongs to this sync job.
      record.remove('lyrics_file');
      return false;
    }
    final text = LrcCodec.decode(
      input,
      encoding: LrcEncoding.fromId(old['encoding']),
    );
    final bytes = LrcCodec.encode(text, encoding);
    final digest = sha256.convert(bytes).toString();
    if (digest == old['sha256']) {
      old['encoding'] = encoding.name;
      return false;
    }
    final file = await File(p.join(staging.path, name))
        .writeAsBytes(bytes, flush: true);
    final prefix =
        '.music-sync-lrc-${p.basename(staging.path)}-${digest.substring(0, 12)}';
    final staged = '$prefix-new.tmp';
    final backup = '$prefix-old.tmp';
    final updated = {
      'filename': name,
      'encoding': encoding.name,
      'size': bytes.length,
      'sha256': digest,
    };
    bool published = false;
    try {
      await folder.put(
        staged,
        file,
        expectedSize: bytes.length,
        expectedSha256: digest,
      );
      if (!await _matchesFile(
        folder,
        staged,
        updated,
        actualSize: await folder.size(staged),
      )) {
        throw DeviceVerificationException(name);
      }
      cancelToken?.throwIfCancelled();
      if (!await folder.rename(name, backup)) throw StateError('无法备份原歌词');
      try {
        if (!await _matchesFile(
          folder,
          backup,
          old,
          actualSize: await folder.size(backup),
        )) {
          throw StateError('原歌词已被修改');
        }
        if (!await folder.rename(staged, name)) throw StateError('无法替换歌词');
        published = true;
        if (!await _matchesFile(
          folder,
          name,
          updated,
          actualSize: await folder.size(name),
        )) {
          throw DeviceVerificationException(name);
        }
      } catch (_) {
        if (published) await folder.delete(name);
        if (!await folder.rename(backup, name)) {
          throw StateError('原歌词备份保留在 $backup');
        }
        rethrow;
      }
      record['lyrics_file'] = updated;
      await folder.delete(backup);
      return true;
    } finally {
      if (!published) await folder.delete(staged);
    }
  }

  static Future<bool> _deleteOwnedLyrics(DeviceFolder folder, Map track) async {
    final lyrics = track['lyrics_file'];
    if (lyrics is! Map) return false;
    final name = lyrics['filename'];
    if (name is! String ||
        !DeviceFolder.validName(name) ||
        p.extension(name).toLowerCase() != '.lrc')
      return false;
    final size = await folder.size(name);
    if (size == null) return true;
    // A same-stem audio file may use this sidecar, even when it was copied by hand.
    final stem = p.basenameWithoutExtension(name).toLowerCase();
    if ((await folder.list()).any(
      (entry) =>
          !entry.directory &&
          AudioIntegrity.audioExtensions.contains(
            p.extension(entry.name).toLowerCase(),
          ) &&
          p.basenameWithoutExtension(entry.name).toLowerCase() == stem,
    ))
      return false;
    if (!await _matchesFile(folder, name, lyrics, actualSize: size))
      return false;
    if (!await folder.delete(name) && await folder.size(name) != null) {
      throw StateError('删除歌词文件失败：$name');
    }
    return true;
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
        if (size == null && value['lyrics_file'] is! Map) continue;
        if (current.data['ownership_verified'] != true || current.recovered) {
          throw StateError('暂时无法确认哪些歌曲可以删除。请重新打开删除菜单，选择「保留歌曲」。');
        }
        if (size != null &&
            !await _matchesFile(folder, name, value, actualSize: size)) {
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
      await _deleteOwnedLyrics(folder, file.record);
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
        if (size == null && record['lyrics_file'] is! Map) continue;
        if (removedOrderUnknown ||
            retainedOrderUnknown ||
            current.data['ownership_verified'] != true ||
            current.recovered) {
          throw StateError('暂时无法确认哪些歌曲可以删除。请重新打开删除菜单，选择「保留歌曲」。');
        }
        if (size != null &&
            !await _matchesFile(folder, filename, record, actualSize: size)) {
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
      await _deleteOwnedLyrics(folder, tracks[entry.key] as Map);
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

  Future<DeviceHealthReport> checkHealth(
    DeviceFolder folder,
    DeviceManifest document,
    SyncCancelToken token,
    void Function(SyncProgress) progress,
  ) async {
    final canDecode = await hasFfmpeg();
    return inspectDeviceMusic(
      folder: folder,
      document: document,
      token: token,
      downloads: _downloadManager,
      progress: progress,
      decode: canDecode
          ? (file) => _runTranscode([
              '-nostdin',
              '-v',
              'error',
              '-xerror',
              '-protocol_whitelist',
              'file,pipe',
              '-i',
              file.path,
              '-map',
              '0:a:0',
              '-f',
              'null',
              '-',
            ], token)
          : Platform.isAndroid
          ? (file) => _decodeAndroid(file, token)
          : null,
    );
  }

  static Future<bool?> _decodeAndroid(File file, SyncCancelToken token) async {
    token.throwIfCancelled();
    var active = true;
    final id = DateTime.now().microsecondsSinceEpoch;
    unawaited(
      token.whenCancelled.then((_) async {
        if (!active) return;
        try {
          await PlatformStorageService.deviceCall<bool>('cancelAudioAudit', {
            'id': id,
          });
        } catch (_) {
          // A disconnected engine will also release its worker.
        }
      }),
    );
    try {
      final result = await PlatformStorageService.deviceCall<bool>(
        'auditAudio',
        {'path': file.path, 'id': id},
      );
      token.throwIfCancelled();
      return result;
    } finally {
      active = false;
    }
  }

  Future<SyncPlan> buildPlan({
    required String repoRoot,
    required SyncTarget target,
    DeviceManifest? expectedManifest,
    DeviceHealthReport? repair,
    DeviceFolder? storage,
    bool allowAutomaticDeletion = true,
    SyncCancelToken? cancelToken,
    void Function(SyncProgress progress)? onProgress,
  }) async {
    final timer = Stopwatch()..start();
    onLog?.call('check.started', {
      'folder': target.name,
      'playlists': target.boundPlaylists.length,
    });
    void checkCancelled() => cancelToken?.throwIfCancelled();
    String? lastCheckStage;

    void report({
      required String stage,
      required int completed,
      required int total,
      String currentItem = '',
    }) {
      if (lastCheckStage != stage) {
        lastCheckStage = stage;
        onLog?.call('check.stage', {
          'folder': target.name,
          'stage': stage,
          'total': total,
          'elapsedMs': timer.elapsedMilliseconds,
        });
      }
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

    final folder = storage ?? DeviceFolder(target.targetPath);
    if (folder.location != target.targetPath) throw ArgumentError('同步目录不一致');
    final document = await DeviceManifest.load(folder);
    checkCancelled();
    if (document.readOnly) throw StateError(document.readOnlyMessage);
    await DeviceManifest.verifyStableRead(folder, document.revision);
    checkCancelled();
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

    for (
      var playlistIndex = 0;
      playlistIndex < playlistTotal;
      playlistIndex++
    ) {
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
        onLog?.call('playlist.failed', {
          'folder': target.name,
          'platform': pl.platformId,
          'playlist': pl.playlistId,
          'errorType': result?.error.runtimeType.toString(),
        });
        failedPlaylists.add('${pl.title} · ${result?.error ?? '读取失败'}');
        continue;
      }
      final expected = detail.summary.trackCount;
      if (!detail.isComplete || expected > detail.tracks.length) {
        onLog?.call('playlist.partial', {
          'folder': target.name,
          'platform': pl.platformId,
          'playlist': pl.playlistId,
          'received': detail.tracks.length,
          'expected': expected,
        });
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
    final modified = {
      for (final entry in entries)
        if (!entry.directory && entry.modifiedMs != null)
          entry.name: entry.modifiedMs!,
    };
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
    final metadataAudits =
        <
          ({
            Track track,
            Map<String, dynamic>? record,
            String filename,
            int size,
          })
        >[];
    var alreadySynced = 0;

    void scheduleMetadata(
      Track track,
      Map<String, dynamic>? record,
      String name,
      int size,
    ) {
      if (repair?.metadata.contains(track.uniqueKey) == true) {
        _downloadManager.metadata.invalidate(track);
        missingMetadataTracks.add(track);
        metadataFilenames[track.uniqueKey] = name;
        return;
      }
      final ext = p.extension(name).toLowerCase();
      if (!MetadataTagger.supportedExtensions.contains(ext) ||
          record?['metadata_schema'] == 1 &&
              record?['metadata_complete'] == true ||
          _deferMetadata(record))
        return;
      if (ext == '.mp3') {
        metadataAudits.add((
          track: track,
          record: record,
          filename: name,
          size: size,
        ));
      } else {
        missingMetadataTracks.add(track);
        metadataFilenames[track.uniqueKey] = name;
      }
    }

    Future<bool> validExisting(
      String name,
      int size,
      Track track,
      Map<String, dynamic>? record,
    ) async {
      final stamp = modified[name];
      final audited = repair?.verified.containsKey(track.uniqueKey) == true;
      final checkedAt = audited
          ? repair!.verified[track.uniqueKey]
          : record?['verified_mtime_ms'];
      final sameFile =
          record != null &&
          record['size'] == size &&
          record['filename'] == name &&
          record['sha256'] is String;
      final unchanged =
          sameFile &&
          !document.recovered &&
          stamp != null &&
          stamp > 0 &&
          stamp == checkedAt;
      if (sameFile && (audited || checkedAt != null)) {
        if (!unchanged &&
            !await _matchesFile(
              folder,
              name,
              record,
              actualSize: size,
              isCancelled: () => cancelToken?.isCancelled == true,
            )) {
          checkCancelled();
          return false;
        }
        if (stamp != null &&
            stamp > 0 &&
            stamp != record['verified_mtime_ms']) {
          metadataRecords[track.uniqueKey] = {
            ...record,
            'verified_mtime_ms': stamp,
          };
        }
        if (unchanged &&
            (track.platformId != 'soda' ||
                record['verified_duration_ms'] == track.durationMs))
          return true;
      }
      if (!isRemoteUri &&
          !await AudioIntegrity.isValidAudioFile(File(folder.filePath(name)))) {
        return false;
      }
      if (track.platformId != 'soda' ||
          record?['verified_duration_ms'] == track.durationMs) {
        return true;
      }
      if (track.durationMs <= 0) return false;
      Directory? temporary;
      try {
        final File file;
        if (isRemoteUri) {
          temporary = await Directory.systemTemp.createTemp(
            'music_sync_length_',
          );
          file = File(p.join(temporary.path, 'audio${p.extension(name)}'));
          final output = file.openWrite();
          try {
            await output.addStream(
              folder.readStream(name, size).map((chunk) {
                checkCancelled();
                return chunk;
              }),
            );
          } finally {
            await output.close();
          }
          if (await file.length() != size) return false;
        } else {
          file = File(folder.filePath(name));
        }
        final length = await _downloadManager.inspectAudioLength(
          file,
          track,
          syncCancel: cancelToken,
        );
        if (length != AudioLength.full) return false;
        if (record != null) {
          metadataRecords[track.uniqueKey] = {
            ...record,
            ...?metadataRecords[track.uniqueKey],
            'verified_duration_ms': track.durationMs,
          };
        }
        return true;
      } finally {
        await temporary?.delete(recursive: true);
      }
    }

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
      if (repair?.replace.contains(track.uniqueKey) == true) {
        needTransfer.add(track);
        continue;
      }
      final record = tracksState[track.uniqueKey] as Map<String, dynamic>?;
      final expectedName = record?['filename']?.toString();
      if (expectedName != null &&
          DeviceFolder.validName(expectedName) &&
          record?['format'] == target.format.id) {
        final expectedSize = (record?['size'] as num?)?.toInt();
        final actualSize = dirFiles[expectedName];
        if (actualSize != null &&
            (expectedSize != null && expectedSize > 0
                ? actualSize == expectedSize
                : actualSize >= AudioIntegrity.minValidBytes) &&
            await validExisting(expectedName, actualSize, track, record)) {
          scheduleMetadata(track, record, expectedName, actualSize);
          alreadySynced++;
          continue;
        }

        // A wrong-length file in its original location is not a rename.
        if (!dirFiles.containsKey(expectedName) &&
            expectedSize != null &&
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
          if (renamedMatch != null &&
              (track.platformId != 'soda' ||
                  await validExisting(
                    renamedMatch,
                    expectedSize,
                    track,
                    null,
                  ))) {
            claimedFilenames.add(renamedMatch);
            renamedTracks[track.uniqueKey] = renamedMatch;
            scheduleMetadata(track, record, renamedMatch, expectedSize);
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
            if (!await validExisting(entry.key, entry.value, track, null))
              continue;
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
              rich: item.track.durationMs > 0,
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
      await Future.wait(List.generate(auditWorkers, (_) => auditWorker()));
      for (var index = 0; index < metadataAudits.length; index++) {
        final item = metadataAudits[index];
        final missing = auditResults[index];
        if (missing == true) {
          missingMetadataTracks.add(item.track);
          metadataFilenames[item.track.uniqueKey] = item.filename;
        } else if (missing == false && item.record != null) {
          metadataRecords[item.track.uniqueKey] =
              {
                  ...item.record!,
                  ...?metadataRecords[item.track.uniqueKey],
                  'metadata_complete': true,
                  'metadata_schema': 1,
                }
                ..remove('missing_fields')
                ..remove('metadata_retry_at');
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
    if (allowAutomaticDeletion &&
        target.deleteOrphanedOnDevice &&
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

    onLog?.call('check.finished', {
      'folder': target.name,
      'elapsedMs': timer.elapsedMilliseconds,
      'tracks': uniqueByKey.length,
      'existing': alreadySynced,
      'transfer': needTransfer.length,
      'metadata': missingMetadataTracks.length,
      'incompletePlaylists': failedPlaylists.length,
    });
    final pendingTransfers = needTransfer
        .map((track) => track.uniqueKey)
        .toSet();
    final filenames = dirFiles.keys.map((name) => name.toLowerCase()).toSet();
    final lyricTracks = <Track>[
      if (target.downloadLyrics)
        for (final track in uniqueTracks)
          if (pendingTransfers.contains(track.uniqueKey) ||
              _needsSidecar(
                track.uniqueKey,
                tracksState,
                renamedTracks,
                filenames,
                target.lrcEncoding,
              ))
            track,
    ];
    final audioStems = {
      for (final name in filenames)
        if (AudioIntegrity.audioExtensions.contains(p.extension(name)))
          p.basenameWithoutExtension(name),
    };
    final orphanedLyrics = <String>[
      if (allowAutomaticDeletion &&
          failedPlaylists.isEmpty &&
          !document.recovered &&
          manifest['ownership_verified'] == true)
        for (final entry in tracksState.entries)
          if (entry.value case {'lyrics_file': {'filename': final String name}})
            if (p.extension(name).toLowerCase() == '.lrc' &&
                !audioStems.contains(
                  p.basenameWithoutExtension(name).toLowerCase(),
                ))
              entry.key,
    ];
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
      lyricTracks: lyricTracks,
      orphanedLyrics: orphanedLyrics,
      revision: document.revision,
      requiresDeletionConfirmation:
          orphaned.isNotEmpty &&
          (orphaned.length >= 100 || orphaned.length * 4 >= existingManaged),
    );
  }

  static Future<bool?> _checkMp3Metadata(
    Track track,
    int fileSize,
    Future<Uint8List?> Function(int count) readPrefix, {
    SyncCancelToken? cancelToken,
    bool rich = false,
  }) async {
    final prefix = await readPrefix(math.min(fileSize, 4096));
    cancelToken?.throwIfCancelled();
    if (prefix == null) return null;
    bool missing(Uint8List bytes) => rich
        ? MetadataTagger.missingFields(bytes, '.mp3').isNotEmpty
        : MetadataTagger.missingMp3Fields(bytes, track).isNotEmpty;
    if (!missing(prefix)) return false;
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
    return tag == null ? null : missing(tag);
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
    final persisted = await folder.hashOnDisk(name, isCancelled: isCancelled);
    if (isCancelled?.call() == true) return false;
    if (persisted != null) return persisted == digest;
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

  static Future<void> _verifyPublishedFile(
    DeviceFolder folder,
    String name,
    String digest, {
    required SyncCancelToken? cancelToken,
  }) async {
    final persisted = await folder.hashOnDisk(
      name,
      flush: true,
      isCancelled: () => cancelToken?.isCancelled == true,
    );
    if (persisted != null && persisted != digest) {
      throw DeviceVerificationException(name);
    }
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
      return '存储空间不足，请清理随身听或本机空间后重试';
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
      return '无法写入设备，请检查连接并重新打开随身听';
    }
    if (lower.contains('permission denied') ||
        lower.contains('eacces') ||
        lower.contains('errno = 13')) {
      return '没有文件夹写入权限，请重新授权此文件夹';
    }
    if (lower.contains('invalid argument') || lower.contains('einval')) {
      return '设备不支持此文件名，请缩短名称或更换文件夹';
    }
    if (lower.contains('socketexception') ||
        lower.contains('timeout') ||
        lower.contains('connection') ||
        lower.contains('403') ||
        lower.contains('404')) {
      return '网络连接失败或音源链接失效，请重试';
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
    if (joined.contains('完整音源') || joined.contains('下载权限')) {
      return '可在「账号」确认平台登录状态。找到可下载的同一版本后，可以重新同步这首歌。';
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
      if (await outFile.exists() &&
          await _fullLocalAudio(outFile, track, cancelToken))
        return outFile;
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
    if (await outFile.exists() &&
        await _fullLocalAudio(outFile, track, cancelToken)) {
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
    bool allowAutomaticDeletion = true,
    bool Function(Track track)? allowNetworkAudio,
    DeviceFolder? storage,
    void Function(SyncProgress progress)? onProgress,
  }) async {
    final target = plan.target;
    final timer = Stopwatch()..start();
    onLog?.call('sync.started', {
      'folder': target.name,
      'transfer': plan.needTransferCount,
    });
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
    final document = await DeviceManifest.load(folder);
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
    await DeviceManifest.verifyStableRead(folder, document.revision);
    cancelToken?.throwIfCancelled();
    if (plan.canFinishAtCheck(document)) {
      await finishPlaylistCheck(plan, folder, cancelToken: cancelToken);
      final result = SyncProgress(
        stage: '已是最新',
        completed: plan.alreadySyncedCount,
        total: plan.alreadySyncedCount,
        skippedCount: plan.alreadySyncedCount,
        alreadyUpToDate: true,
      );
      onLog?.call('sync.finished', {
        'folder': target.name,
        'elapsedMs': timer.elapsedMilliseconds,
        'skipped': result.skippedCount,
        'alreadyUpToDate': true,
      });
      onProgress?.call(result);
      return result;
    }
    final audioReplacements = <SyncAudioReplacement>[];
    final tracksState = _extractTracksState(document.data)
      ..addAll(plan.recoveredTracks)
      ..addAll(plan.metadataRecords);
    final occupied = {
      for (final item in await folder.list()) item.name.toLowerCase(),
    };
    final journals = plan.recoveredTracks.keys.toSet();
    var revision = document.revision;
    final ownershipVerified =
        plan.failedPlaylists.isEmpty &&
        !document.recovered &&
        (!plan.isPartialSelection ||
            document.data['ownership_verified'] == true);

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
      onLog?.call('manifest.saved', {
        'folder': target.name,
        'tracks': tracksState.length,
      });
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
        'album': track.album.isEmpty ? (existing['album'] ?? '') : track.album,
        'coverUrl': track.coverUrl?.isNotEmpty == true
            ? track.coverUrl
            : existing['coverUrl'],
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
        plan.needTransferTracks.length +
        plan.missingMetadataTracks.length +
        plan.lyricTracks.length;
    var completed = 0;
    var copied = 0;
    var metadataUpdated = 0;
    var lyricsWritten = 0;
    final pendingTags = <String>{};
    final skipped = plan.alreadySyncedCount;
    var failed = 0;
    final failedTracks = <({Track track, String reason})>[];
    var wasCancelled = false;

    int? availableBytes;
    var downloadSpeed = 0.0;
    var writeSpeed = 0.0;
    String? deviceItem;
    String? deviceStage;
    double? writeFraction;
    String? lastTransferStage;

    void reportTransfer(String stage, String item) {
      final activeStage = deviceStage ?? stage;
      if (lastTransferStage != activeStage) {
        lastTransferStage = activeStage;
        onLog?.call('sync.stage', {
          'folder': target.name,
          'stage': activeStage,
          'completed': completed,
          'total': totalOps,
          'elapsedMs': timer.elapsedMilliseconds,
        });
      }
      onProgress?.call(
        SyncProgress(
          stage: activeStage,
          currentItem: deviceItem ?? item,
          completed: completed,
          total: totalOps,
          copiedCount: copied,
          skippedCount: skipped,
          failedCount: failed,
          metadataUpdatedCount: metadataUpdated,
          metadataPendingCount: pendingTags.length,
          availableBytes: availableBytes,
          etaSeconds: completed > 0 && totalOps > completed
              ? (timer.elapsedMilliseconds *
                        (totalOps - completed) /
                        (completed * 1000))
                    .ceil()
              : null,
          lyricsWrittenCount: lyricsWritten,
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
        onLog?.call('device.write', {
          'folder': target.name,
          'track': deviceItem,
          'elapsedMs': clock.elapsedMilliseconds,
          'bytes': lastBytes,
          'bytesPerSecond':
              lastBytes * 1000000 ~/ math.max(1, clock.elapsedMicroseconds),
          'transport': folder.isUsb
              ? 'usb'
              : folder.isSaf
              ? 'saf'
              : 'desktop',
        });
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
          fetchOnlineLyrics: allowNetworkAudio?.call(track) ?? true,
          timedLyrics: target.downloadLyrics,
        );
        if (record['metadata_complete'] == false)
          pendingTags.add(track.uniqueKey);
        tracksState[track.uniqueKey] = record;
        if (changed) {
          metadataUpdated++;
          journals.add(track.uniqueKey);
        }
        pendingMetadataWrites++;
      } catch (error) {
        if (error is DeviceVerificationException) rethrow;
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
        final localIndex = await LocalAudioIndex.scan(
          localDownloadDirectory,
          cancelToken: cancelToken,
          excludedRoots: [
            mastersDir(repoRoot).path,
            convertedDir(repoRoot).path,
          ],
        );

        final changes = TransferSignal();
        cancelToken?.whenCancelled.then((_) => changes.notify());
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
        final audioSources = <String, Map<String, String>>{};
        final localPreviews = <String>{};
        final startedAt = <String, int>{};
        void trackStage(Track track, String phase) {
          final now = timer.elapsedMilliseconds;
          final previous = startedAt[track.uniqueKey];
          startedAt[track.uniqueKey] = now;
          onLog?.call('track.stage', {
            'track': track.uniqueKey,
            'phase': phase,
            if (previous != null) 'previousStageMs': now - previous,
          });
        }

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
                if (wasCancelled || cancelToken?.isCancelled == true) break;
                final track = plan.needTransferTracks[nextIdx++];
                trackStage(track, 'prepare');
                final reusable = await _findReusableSource(
                  repoRoot: repoRoot,
                  track: track,
                  targetFormat: target.format,
                  ffmpegReady: ffmpegReady,
                  localIndex: localIndex,
                  filenameTemplate: localFilenameTemplate,
                  cancelToken: cancelToken,
                  onPreview: () => localPreviews.add(track.uniqueKey),
                );
                if (reusable != null) {
                  final previous = _downloadManager.completedDownloadFor(
                    track,
                    reusable.path,
                  );
                  if (previous?.audioSource case final source?) {
                    audioSources[track.uniqueKey] = source;
                  }
                  onLog?.call('track.cached', {
                    'folder': target.name,
                    'track': track.uniqueKey,
                  });
                  transcodeQueue.add((
                    track: track,
                    sourceFile: reusable,
                    quality: previous?.actualQuality?.id,
                    error: null,
                  ));
                  changes.notify();
                  continue;
                }
                if (allowNetworkAudio?.call(track) == false) {
                  transcodeQueue.add((
                    track: track,
                    sourceFile: null,
                    quality: null,
                    error: '没有可复用的本地歌曲。此音源暂未开放批量下载。',
                  ));
                  changes.notify();
                  continue;
                }
                trackStage(track, 'download');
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
                  if (t.audioSource case final source?) {
                    final platform = source['platformId'];
                    audioSources[t.track.uniqueKey] = source;
                    if (platform != t.track.platformId) {
                      onLog?.call('track.alternate_source', {
                        'folder': target.name,
                        'track': t.track.uniqueKey,
                        'sourcePlatform': platform,
                        'sourceSongId': source['songId'],
                      });
                    }
                  }
                  transcodeQueue.add((
                    track: t.track,
                    sourceFile: File(t.outputPath!),
                    quality: t.actualQuality?.id,
                    error: null,
                  ));
                  changes.notify();
                } else {
                  transcodeQueue.add((
                    track: t.track,
                    sourceFile: null,
                    quality: null,
                    error:
                        (t.errorMessage != null && t.errorMessage!.isNotEmpty)
                        ? (localPreviews.contains(t.track.uniqueKey)
                              ? '已有文件是试听片段。${t.errorMessage}'
                              : t.errorMessage!)
                        : '下载失败',
                  ));
                  changes.notify();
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

              if (pending.isEmpty && nextIdx == transferCount) break;
              if (wasCancelled || cancelToken?.isCancelled == true) continue;
              if (pending.any((task) => !task.isActive)) continue;
              if (nextIdx < transferCount &&
                  pending.length < maxInFlight &&
                  transcodeQueue.length + copyQueue.length <
                      maxBufferedWrites) {
                continue;
              }
              await changes.next;
            }
          } finally {
            downloadSpeed = 0;
            producerDone = true;
            changes.notify();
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
                await changes.next;
                continue;
              }
              final item = transcodeQueue.removeAt(0);
              changes.notify();
              trackStage(item.track, 'transcode');
              if (item.sourceFile == null) {
                copyQueue.add((
                  track: item.track,
                  sourceFile: null,
                  artifact: null,
                  quality: null,
                  error: item.error ?? '下载失败',
                ));
                changes.notify();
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
                var taggedTrack = item.track;
                try {
                  final tagged = await _fillTags(
                    artifact,
                    item.track,
                    originalLyrics: allowNetworkAudio?.call(item.track) ?? true,
                    timedLyrics: target.downloadLyrics,
                    cancelToken: cancelToken,
                  );
                  taggedTrack = tagged.track;
                } catch (error) {
                  cancelToken?.throwIfCancelled();
                  onLog?.call('metadata.failed', {
                    'track': item.track.uniqueKey,
                    'errorType': error.runtimeType.toString(),
                  });
                }
                copyQueue.add((
                  track: taggedTrack,
                  sourceFile: item.sourceFile,
                  artifact: artifact,
                  quality: item.quality,
                  error: null,
                ));
                changes.notify();
              } catch (e) {
                copyQueue.add((
                  track: item.track,
                  sourceFile: item.sourceFile,
                  artifact: null,
                  quality: item.quality,
                  error: e.toString(),
                ));
                changes.notify();
              }
            }
          }

          try {
            await Future.wait(List.generate(workerCount, (_) => worker()));
          } finally {
            transcodersDone = true;
            changes.notify();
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
              await changes.next;
              continue;
            }

            final item = copyQueue.removeAt(0);
            changes.notify();
            final track = item.track;
            trackStage(track, 'write');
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
              onLog?.call('track.unavailable', {
                'folder': target.name,
                'track': track.uniqueKey,
              });
              trackStage(track, 'finished');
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
                availableBytes = remainingFreeSpace;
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
              final previous = tracksState[track.uniqueKey];
              final record = <String, dynamic>{
                if (previous is Map && previous['lyrics_file'] is Map)
                  'lyrics_file': previous['lyrics_file'],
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
                if (audioSources[track.uniqueKey] case final source?)
                  'audio_source': source,
                'size': artifactLen,
                if (track.platformId == 'soda' && track.durationMs > 0)
                  'verified_duration_ms': track.durationMs,
                'sha256': digest,
                ...await _metadataState(artifact, track),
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
                  throw DeviceVerificationException(destName);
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
                final published = await folder.publishedStat(destName);
                final sizeOnDevice = published.size;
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
                  throw DeviceVerificationException(destName);
                }
                await _verifyPublishedFile(
                  folder,
                  destName,
                  digest,
                  cancelToken: cancelToken,
                );
                cancelToken?.throwIfCancelled();
                if (remainingFreeSpace != null) {
                  remainingFreeSpace = remainingFreeSpace! - artifactLen;
                  availableBytes = remainingFreeSpace;
                }
                occupied.add(destName.toLowerCase());
                if (published.modifiedMs != null) {
                  record['verified_mtime_ms'] = published.modifiedMs;
                }
                if (record['metadata_complete'] == false)
                  pendingTags.add(track.uniqueKey);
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
              final sourcePlatform =
                  audioSources[track.uniqueKey]?['platformId'];
              if (sourcePlatform != null &&
                  sourcePlatform != track.platformId) {
                audioReplacements.add((
                  track: track,
                  platformId: sourcePlatform,
                  version: audioSources[track.uniqueKey]?['version'],
                ));
              }
              onLog?.call('track.written', {
                'folder': target.name,
                'track': track.uniqueKey,
                'bytes': tracksState[track.uniqueKey]?['size'],
              });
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
              onLog?.call('track.write_failed', {
                'folder': target.name,
                'track': track.uniqueKey,
                'errorType': e.runtimeType.toString(),
              });
              if (e is DeviceVerificationException ||
                  isUsbTransportError(e) ||
                  (e is FileSystemException &&
                      await deviceUnavailable(folder, e))) {
                checkpointFailure = e;
                wasCancelled = true;
                break;
              }
              if (cancelToken?.isCancelled == true) {
                wasCancelled = true;
                break;
              }
              completed++;
              failed++;
              failedTracks.add((track: track, reason: diagnoseFailure(e)));
            } finally {
              trackStage(track, 'finished');
              deviceItem = null;
              deviceStage = null;
            }
          }
        }

        Future<void> guard(Future<void> Function() stage) async {
          try {
            await stage();
          } catch (_) {
            wasCancelled = true;
            rethrow;
          } finally {
            changes.notify();
          }
        }

        _downloadManager.addListener(changes.notify);
        try {
          await Future.wait([
            guard(producerLoop),
            guard(transcodePool),
            guard(copyWorker),
          ]);
        } finally {
          _downloadManager.removeListener(changes.notify);
        }
        if (checkpointFailure != null) throw checkpointFailure!;
      } finally {
        // Failed, paused and cancelled runs intentionally retain the reusable
        // cache. Cleanup happens only after a complete, committed sync below.
      }
    }

    if (!wasCancelled &&
        cancelToken?.isCancelled != true &&
        plan.lyricTracks.isNotEmpty) {
      // Commit audio and its recovery records before starting optional lyrics.
      await saveProgress();
      final failedKeys = failedTracks
          .map((item) => item.track.uniqueKey)
          .toSet();
      final candidates = <({Track track, Map record, String filename})>[];
      for (final track in plan.lyricTracks) {
        final record = tracksState[track.uniqueKey];
        final filename = record is Map ? record['filename'] : null;
        if (record is Map &&
            filename is String &&
            !failedKeys.contains(track.uniqueKey) &&
            DeviceFolder.validName(filename) &&
            await folder.size(filename) != null) {
          candidates.add((track: track, record: record, filename: filename));
        } else {
          completed++;
        }
      }
      final names = {
        for (final entry in await folder.list()) entry.name.toLowerCase(),
      };
      final staging = await Directory.systemTemp.createTemp('music_sync_lrc_');
      try {
        // A bounded batch overlaps lookups while device writes stay sequential.
        for (var start = 0; start < candidates.length; start += 4) {
          cancelToken?.throwIfCancelled();
          final prepared = await Future.wait(
            candidates.skip(start).take(4).map((item) async {
              final sidecar = _sidecarName(item.filename);
              if (names.contains(sidecar.toLowerCase())) {
                return (item: item, name: sidecar, lyrics: null as String?);
              }
              final request = _downloadManager.metadata.resolve(
                item.track,
                originalLyrics: _lyricsSource(
                  item.track,
                  allowNetworkAudio?.call(item.track) ?? true,
                ),
                timedLyrics: true,
              );
              final song = await (cancelToken?.waitFor(request) ?? request);
              final lyrics = SongMetadataSources.lrc(song.lyrics);
              return (item: item, name: sidecar, lyrics: lyrics);
            }),
          );
          final writes =
              <({Track track, String name, List<int> bytes, String digest})>[];
          final reserved = <String>{...names};
          for (final item in prepared) {
            cancelToken?.throwIfCancelled();
            item.item.record['lyrics_checked_at'] = DateTime.now()
                .toUtc()
                .toIso8601String();
            final Uint8List bytes;
            try {
              if (names.contains(item.name.toLowerCase())) {
                if (!document.recovered &&
                    document.data['ownership_verified'] == true &&
                    await _convertOwnedLyrics(
                      folder: folder,
                      staging: staging,
                      name: item.name,
                      record: item.item.record,
                      encoding: target.lrcEncoding,
                      cancelToken: cancelToken,
                    )) {
                  lyricsWritten++;
                }
                continue;
              }
              if (item.lyrics == null || !reserved.add(item.name.toLowerCase())) {
                continue;
              }
              bytes = LrcCodec.encode(item.lyrics!, target.lrcEncoding);
            } catch (error) {
              if (error is DeviceVerificationException ||
                  error is SyncCancelledException) {
                rethrow;
              }
              failed++;
              failedTracks.add((
                track: item.item.track,
                reason:
                    'LRC 歌词：${error is FormatException ? error.message : diagnoseFailure(error)}',
              ));
              continue;
            }
            final before = item.item.record['lyrics_file'];
            if (before is Map && before['filename'] != item.name) {
              await _deleteOwnedLyrics(folder, item.item.record);
            }
            final digest = sha256.convert(bytes).toString();
            item.item.record['lyrics_file'] = {
              'encoding': target.lrcEncoding.name,
              'filename': item.name,
              'size': bytes.length,
              'sha256': digest,
            };
            writes.add((
              track: item.item.track,
              name: item.name,
              bytes: bytes,
              digest: digest,
            ));
          }
          if (writes.isNotEmpty)
            await saveProgress(); // Retain ownership across interruption.
          for (final item in writes) {
            cancelToken?.throwIfCancelled();
            deviceItem = item.track.title;
            deviceStage = '正在同步 LRC 歌词';
            reportTransfer(deviceStage!, item.track.title);
            try {
              final file = await File(p.join(staging.path, item.name))
                  .writeAsBytes(item.bytes, flush: true);
              final staged =
                  '.music-sync-lrc-${p.basename(staging.path)}-$completed.tmp';
              try {
                await writeAudio(
                  staged,
                  file,
                  expectedSize: item.bytes.length,
                  expectedSha256: item.digest,
                );
                final before = await folder.readRange(
                  staged,
                  0,
                  item.bytes.length + 1,
                );
                if (before == null ||
                    sha256.convert(before).toString() != item.digest) {
                  throw DeviceVerificationException(item.name);
                }
                cancelToken?.throwIfCancelled();
                if (!await folder.rename(staged, item.name)) {
                  if (await folder.size(item.name) != null) {
                    // A user or another program wrote a file while lyrics were fetched.
                    continue;
                  }
                  await writeAudio(
                    item.name,
                    file,
                    expectedSize: item.bytes.length,
                    expectedSha256: item.digest,
                  );
                }
                final after = await folder.readRange(
                  item.name,
                  0,
                  item.bytes.length + 1,
                );
                if (after == null ||
                    sha256.convert(after).toString() != item.digest) {
                  throw DeviceVerificationException(item.name);
                }
                await _verifyPublishedFile(
                  folder,
                  item.name,
                  item.digest,
                  cancelToken: cancelToken,
                );
                names.add(item.name.toLowerCase());
                lyricsWritten++;
              } finally {
                await folder.delete(staged);
              }
            } catch (error) {
              if (error is DeviceVerificationException ||
                  error is SyncCancelledException ||
                  cancelToken?.isCancelled == true)
                rethrow;
              failed++;
              failedTracks.add((
                track: item.track,
                reason: 'LRC 歌词：${diagnoseFailure(error)}',
              ));
            }
          }
          completed += prepared.length;
          reportTransfer('正在同步 LRC 歌词', '');
        }
      } on SyncCancelledException {
        wasCancelled = true;
      } finally {
        deviceItem = null;
        deviceStage = null;
        await staging.delete(recursive: true);
      }
    }

    if (!wasCancelled && cancelToken?.isCancelled != true) {
      await saveProgress();
      if (allowAutomaticDeletion &&
          !plan.isPartialSelection &&
          failed == 0 &&
          plan.orphanedLyrics.isNotEmpty) {
        var removed = false;
        for (final key in plan.orphanedLyrics) {
          if (cancelToken?.isCancelled == true) break;
          final record = tracksState[key];
          if (record is Map && await _deleteOwnedLyrics(folder, record)) {
            record.remove('lyrics_file');
            record.remove('lyrics_checked_at');
            removed = true;
          }
        }
        if (removed) await saveProgress();
      }
      if (allowAutomaticDeletion &&
          !plan.isPartialSelection &&
          failed == 0 &&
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
          final size = await folder.size(orphan.filename);
          if (record is Map &&
              (size == null && record['lyrics_file'] is Map ||
                  await _matchesFile(
                    folder,
                    orphan.filename,
                    record,
                    actualSize: size,
                    isCancelled: () => cancelToken?.isCancelled == true,
                  )) &&
              cancelToken?.isCancelled != true &&
              (size == null || await folder.delete(orphan.filename))) {
            await _deleteOwnedLyrics(folder, record);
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
      stage: wasCancelled
          ? '已取消同步'
          : (completedSuccessfully ? '同步完成' : '同步未完成'),
      completed: completed,
      total: totalOps,
      copiedCount: copied,
      skippedCount: skipped,
      failedCount: failed,
      metadataUpdatedCount: metadataUpdated,
      metadataPendingCount: pendingTags.length,
      lyricsWrittenCount: lyricsWritten,
      cancelled: wasCancelled,
      failedTracks: List.unmodifiable(failedTracks),
      incompletePlaylistCount: plan.failedPlaylists.length,
      audioReplacements: List.unmodifiable(audioReplacements),
    );
    onLog?.call('sync.finished', {
      'folder': target.name,
      'elapsedMs': timer.elapsedMilliseconds,
      'copied': copied,
      'metadataUpdated': metadataUpdated,
      'metadataPending': pendingTags.length,
      'lyricsWritten': lyricsWritten,
      'skipped': skipped,
      'failed': failed,
      'cancelled': wasCancelled,
      'incompletePlaylists': plan.failedPlaylists.length,
      'audioReplacements': audioReplacements.length,
    });
    onProgress?.call(finalProgress);
    return finalProgress;
  }

  Future<bool> _fullLocalAudio(
    File file,
    Track track,
    SyncCancelToken? cancel, [
    void Function()? onPreview,
  ]) async {
    if (!await AudioIntegrity.isValidAudioFile(file)) return false;
    final expectedDuration = _downloadManager
        .completedDownloadFor(track, file.path)
        ?.audioSourceDurationMs;
    final length = await _downloadManager.inspectAudioLength(
      file,
      track,
      syncCancel: cancel,
      expectedDurationMs: expectedDuration,
    );
    if (length == AudioLength.preview) onPreview?.call();
    if ((expectedDuration ?? 0) > 0) return length == AudioLength.full;
    return DownloadManager.acceptsAudioLength(track, length);
  }

  Future<File?> _findReusableSource({
    required String repoRoot,
    required Track track,
    required DeviceTranscodeFormat targetFormat,
    required bool ffmpegReady,
    required LocalAudioIndex? localIndex,
    required String filenameTemplate,
    required SyncCancelToken? cancelToken,
    required void Function() onPreview,
  }) async {
    bool compatible(File file) =>
        _isCompatibleLocalSource(file, targetFormat, ffmpegReady);

    Future<bool> isFull(File file) =>
        _fullLocalAudio(file, track, cancelToken, onPreview);
    final convertedExt = _convertedExtension(targetFormat);
    if (convertedExt != null) {
      final converted = File(
        p.join(
          convertedDir(repoRoot).path,
          targetFormat.id,
          track.formatFilename('{artist} - {title}', convertedExt),
        ),
      );
      if (await isFull(converted)) {
        return converted;
      }
    }

    final cachedMaster = await findMasterFile(repoRoot, track);
    if (cachedMaster != null &&
        compatible(cachedMaster) &&
        await isFull(cachedMaster)) {
      return cachedMaster;
    }

    return localIndex?.find(track, filenameTemplate, compatible, isFull);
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

  static bool _deferMetadata(Map? record) {
    final retry = DateTime.tryParse(
      record?['metadata_retry_at']?.toString() ?? '',
    );
    if (retry != null) return retry.isAfter(DateTime.now());
    return _checkedRecently(record?['metadata_checked_at']);
  }

  static bool _checkedRecently(dynamic value) {
    final checked = value is String ? DateTime.tryParse(value) : null;
    return checked != null && DateTime.now().difference(checked).inHours < 24;
  }

  static Future<Map<String, dynamic>> _metadataState(
    File file,
    Track track,
  ) async {
    if (!MetadataTagger.supportedExtensions.contains(
      p.extension(file.path).toLowerCase(),
    ))
      return {};
    final missing = await MetadataTagger.missingFileFields(file);
    final complete = track.durationMs > 0
        ? missing.isEmpty
        : !missing.contains('title') &&
              (track.artists.isEmpty || !missing.contains('artist')) &&
              (track.album.isEmpty || !missing.contains('album')) &&
              (track.coverUrl?.isNotEmpty != true ||
                  !missing.contains('cover'));
    return {
      'metadata_schema': 1,
      'metadata_checked_at': DateTime.now().toUtc().toIso8601String(),
      'metadata_complete': complete,
      'missing_fields': missing.toList(),
      'metadata_retry_at': complete
          ? null
          : DateTime.now()
                .toUtc()
                .add(const Duration(hours: 24))
                .toIso8601String(),
    };
  }

  Future<SongMetadata> _fillTags(
    File file,
    Track track, {
    required bool originalLyrics,
    required bool timedLyrics,
    SyncCancelToken? cancelToken,
  }) async {
    final missing = await MetadataTagger.missingFileFields(file);
    if (missing.isEmpty &&
        track.extra['year'] == null &&
        track.extra['trackNumber'] == null) {
      return (track: track, lyrics: null);
    }
    final request = _downloadManager.metadata.resolve(
      track,
      catalogue: originalLyrics
          ? _downloadManager.catalogueLookup(track)
          : null,
      originalLyrics: _lyricsSource(track, originalLyrics),
      needLyrics: missing.contains('lyrics'),
      timedLyrics: timedLyrics && missing.contains('lyrics'),
      needCover:
          missing.contains('cover') && track.coverUrl?.isNotEmpty != true,
      needAlbum: missing.contains('album') && track.album.isEmpty,
    );
    final song = await (cancelToken?.waitFor(request) ?? request);
    await MetadataTagger.embedMetadata(
      filePath: file.path,
      track: song.track,
      lyrics: song.lyrics,
      fillMissingOnly: true,
      cancelToken: cancelToken,
    );
    return song;
  }

  Future<String?> Function()? _lyricsSource(Track track, bool enabled) {
    final adapter = enabled && SongMetadataSources.hasOriginalLyrics(track)
        ? _registry.byId(track.platformId)
        : null;
    return adapter == null ? null : () => adapter.fetchLyrics(track);
  }

  Future<bool> _repairMetadata({
    required DeviceFolder folder,
    required String filename,
    required Track track,
    required Map<String, dynamic> record,
    SyncCancelToken? cancelToken,
    required bool fetchOnlineLyrics,
    required bool timedLyrics,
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
    final extension = p.extension(filename).toLowerCase();
    final source = File(p.join(temporary.path, 'audio$extension'));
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
      if (record['sha256'] is String && record['sha256'] != before) {
        throw StateError('设备上的歌曲已变化，请先完整检查歌曲');
      }
      final SongMetadata tagged;
      try {
        tagged = await _fillTags(
          source,
          track,
          originalLyrics: fetchOnlineLyrics,
          timedLyrics: timedLyrics,
          cancelToken: cancelToken,
        );
      } catch (error) {
        cancelToken?.throwIfCancelled();
        // Only the temporary copy has been touched. Keep device I/O and
        // integrity failures outside this catch so they still stop cleanup.
        record.addAll({
          'metadata_complete': false,
          'metadata_checked_at': DateTime.now().toUtc().toIso8601String(),
          'metadata_retry_at': DateTime.now()
              .toUtc()
              .add(const Duration(hours: 1))
              .toIso8601String(),
        });
        onLog?.call('metadata.failed', {
          'track': track.uniqueKey,
          'errorType': error.runtimeType.toString(),
        });
        return false;
      }
      final updatedSize = await source.length();
      if (!await AudioIntegrity.isValidAudioFile(source)) {
        throw StateError('设备歌曲的标签写入后无法读取：$filename');
      }
      record.addAll({
        'album': tagged.track.album,
        'coverUrl': tagged.track.coverUrl,
        ...await _metadataState(source, tagged.track),
      });
      final digest = (await sha256.bind(source.openRead()).first).toString();
      if (digest == before) {
        return false;
      }

      final updated = <String, dynamic>{
        ...record,
        'filename': filename,
        'size': updatedSize,
        'sha256': digest,
      };
      // Keep the audio suffix for DocumentsProvider rename. Use unique names
      // so a backup retained after a previous interruption cannot block retry.
      final transaction = p.basename(temporary.path);
      final staged = '.music-sync-meta-$transaction-stage$extension';
      final backup = '.music-sync-meta-$transaction-backup$extension';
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
          throw DeviceVerificationException(filename);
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
        final stat = await folder.publishedStat(filename);
        updated.remove('verified_mtime_ms');
        if (stat.modifiedMs != null)
          updated['verified_mtime_ms'] = stat.modifiedMs;
        if (stat.size != updatedSize) {
          throw DeviceVerificationException(filename);
        }
        await _verifyPublishedFile(
          folder,
          filename,
          digest,
          cancelToken: cancelToken,
        );
        cancelToken?.throwIfCancelled();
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
    'download_lyrics': target.downloadLyrics,
    'lrc_encoding': target.lrcEncoding.name,
    'ownership_verified': ownershipVerified,
    'playlists': playlistRecords,
    'tracks': tracksState,
  }, revision);
}
