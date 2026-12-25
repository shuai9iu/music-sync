import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/app_settings.dart';
import '../models/download_task.dart';
import '../models/playlist.dart';
import '../models/sync_target.dart';
import 'platform_storage_service.dart';

class ConfigStore {
  ConfigStore({Directory? baseDirectory}) : _overrideDir = baseDirectory;

  final Directory? _overrideDir;
  Directory? _resolvedDir;
  final Map<String, Future<void>> _writeChains = {};
  int _writeSequence = 0;

  Future<Directory> getBaseDirectory() async {
    if (_resolvedDir != null) return _resolvedDir!;
    if (_overrideDir != null) {
      await _overrideDir.create(recursive: true);
      _resolvedDir = _overrideDir;
      return _resolvedDir!;
    }
    final dir = await getApplicationSupportDirectory();
    await dir.create(recursive: true);
    _resolvedDir = dir;
    return dir;
  }

  static const String androidDownloadFolderName = 'music-sync';
  static const String androidPackageName = 'dev.musicsync.music_sync';

  Future<String> getDefaultDownloadDirectory() async {
    if (_overrideDir != null) {
      return p.join(_overrideDir.path, 'downloads');
    }
    if (!kIsWeb && Platform.isAndroid) {
      final nativePath =
          await PlatformStorageService.getDefaultDownloadDirectory();
      if (nativePath != null && nativePath.isNotEmpty) return nativePath;
      final external = Platform.environment['EXTERNAL_STORAGE'];
      if (external != null && external.isNotEmpty) {
        return p.join(external, 'Download', androidDownloadFolderName);
      }
    }
    try {
      final dl = await getDownloadsDirectory();
      if (dl != null) {
        return p.join(dl.path, 'MusicSync');
      }
    } catch (_) {}
    final home =
        Platform.environment['HOME'] ??
        Platform.environment['USERPROFILE'] ??
        '.';
    return p.join(home, 'Music', 'MusicSync');
  }

  static bool isLegacyAndroidDownloadDirectory(String path) {
    final normalized = p.posix.normalize(path.replaceAll('\\', '/'));
    final root =
        '/Android/data/$androidPackageName/files/Download/'
        'MusicSync';
    return normalized.endsWith(root) ||
        normalized.endsWith(
          '/Android/data/$androidPackageName/files/Download/'
          '$androidDownloadFolderName',
        );
  }

  static bool isLegacyAndroidRepositoryDirectory(String path) {
    final normalized = p.posix.normalize(path.replaceAll('\\', '/'));
    final root =
        '/Android/data/$androidPackageName/files/Download/'
        'MusicSync/Repository';
    return normalized.endsWith(root) ||
        normalized.endsWith(
          '/Android/data/$androidPackageName/files/Download/'
          '$androidDownloadFolderName/Repository',
        );
  }

  Future<String> getDefaultRepositoryDirectory() async {
    final dl = await getDefaultDownloadDirectory();
    return p.join(dl, 'Repository');
  }

  Future<Map<String, dynamic>> _readJsonMap(String filename) async {
    final base = await getBaseDirectory();
    final file = File(p.join(base.path, filename));
    if (!await file.exists()) return {};
    try {
      final raw = await file.readAsString();
      final decoded = jsonDecode(raw);
      return decoded is Map<String, dynamic> ? decoded : {};
    } catch (_) {
      return {};
    }
  }

  Future<void> _writeJson(String filename, Object data) {
    final previous = _writeChains[filename] ?? Future<void>.value();
    late final Future<void> current;
    current = previous.catchError((_) {}).then((_) async {
      final base = await getBaseDirectory();
      await base.create(recursive: true);
      final file = File(p.join(base.path, filename));
      final tmp = File(
        '${file.path}.${DateTime.now().microsecondsSinceEpoch}.${_writeSequence++}.tmp',
      );
      try {
        await tmp.writeAsString(
          const JsonEncoder.withIndent('  ').convert(data),
          flush: true,
        );
        await tmp.rename(file.path);
      } catch (_) {
        try {
          if (await tmp.exists()) await tmp.delete();
        } catch (_) {}
        rethrow;
      }
    });
    _writeChains[filename] = current;
    return current.whenComplete(() {
      if (identical(_writeChains[filename], current)) {
        _writeChains.remove(filename);
      }
    });
  }

  Future<AppSettings> loadSettings() async {
    final map = await _readJsonMap('settings.json');
    var settings = AppSettings.fromJson(map);
    final defaultDownloadDirectory = await getDefaultDownloadDirectory();
    final previousDownload = settings.downloadDirectory;
    final isAndroid = !kIsWeb && Platform.isAndroid;
    final shouldMigrateDownload =
        previousDownload.isEmpty ||
        (isAndroid && isLegacyAndroidDownloadDirectory(previousDownload));
    final shouldMigrateRepository =
        settings.repositoryDirectory.isEmpty ||
        (isAndroid &&
            isLegacyAndroidRepositoryDirectory(settings.repositoryDirectory));
    if (shouldMigrateDownload) {
      settings = settings.copyWith(downloadDirectory: defaultDownloadDirectory);
    }
    if (shouldMigrateRepository) {
      settings = settings.copyWith(
        repositoryDirectory: p.join(defaultDownloadDirectory, 'Repository'),
      );
    }
    return settings;
  }

  Future<void> saveSettings(AppSettings settings) async {
    await _writeJson('settings.json', settings.toJson());
  }

  Future<Map<String, dynamic>> loadSessions() async {
    return _readJsonMap('sessions.json');
  }

  Future<void> saveSessions(Map<String, dynamic> sessions) async {
    await _writeJson('sessions.json', sessions);
  }

  Future<List<SyncTarget>> loadSyncTargets() async {
    final base = await getBaseDirectory();
    final file = File(p.join(base.path, 'targets.json'));
    if (!await file.exists()) return [];
    try {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! List) return [];
      return decoded
          .whereType<Map<String, dynamic>>()
          .map(SyncTarget.fromJson)
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> saveSyncTargets(List<SyncTarget> targets) async {
    await _writeJson('targets.json', targets.map((t) => t.toJson()).toList());
  }

  Future<List<PlaylistSummary>> loadBookmarkedPlaylists() async {
    final base = await getBaseDirectory();
    final file = File(p.join(base.path, 'bookmarked_playlists.json'));
    if (!await file.exists()) return [];
    try {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! List) return [];
      return decoded
          .whereType<Map<String, dynamic>>()
          .map(PlaylistSummary.fromJson)
          .where((pl) => pl.platformId.isNotEmpty && pl.playlistId.isNotEmpty)
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> saveBookmarkedPlaylists(List<PlaylistSummary> playlists) async {
    await _writeJson(
      'bookmarked_playlists.json',
      playlists.map((pl) => pl.toJson()).toList(),
    );
  }

  Future<Map<String, dynamic>?> loadPlaybackState() async {
    final map = await _readJsonMap('playback_state.json');
    return map.isEmpty ? null : map;
  }

  Future<void> savePlaybackState(Map<String, dynamic> state) async {
    await _writeJson('playback_state.json', state);
  }

  Future<List<DownloadTask>> loadDownloadTasks() async {
    final base = await getBaseDirectory();
    final file = File(p.join(base.path, 'download_tasks.json'));
    if (!await file.exists()) return [];
    try {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! List) return [];
      return decoded
          .whereType<Map<String, dynamic>>()
          .map(DownloadTask.fromJson)
          .where((t) => t.id.isNotEmpty && t.track.songId.isNotEmpty)
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> saveDownloadTasks(List<DownloadTask> tasks) async {
    final capped = tasks.take(300).toList();
    await _writeJson(
      'download_tasks.json',
      capped.map((t) => t.toJson()).toList(),
    );
  }
}
