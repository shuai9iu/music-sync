import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../core/models/app_settings.dart';
import '../core/models/audio_quality.dart';
import '../core/models/download_task.dart';
import '../core/models/platform_account.dart';
import '../core/models/playlist.dart';
import '../core/models/sync_target.dart';
import '../core/models/track.dart';
import '../core/platform/music_platform.dart';
import '../core/platform/platform_registry.dart';
import '../core/services/config_store.dart';
import '../core/services/device_sync_service.dart';
import '../core/services/download_manager.dart';
import '../core/services/player_service.dart';
import '../core/services/update_service.dart';
import '../core/utils/file_utils.dart';
import '../platforms/bodian/bodian_platform.dart';
import '../platforms/kugou/kugou_platform.dart';
import '../platforms/kuwo/kuwo_platform.dart';
import '../platforms/netease/netease_platform.dart';
import '../platforms/qq/qq_platform.dart';
import '../platforms/soda/soda_platform.dart';

class AppState extends ChangeNotifier {
  AppState({
    ConfigStore? configStore,
    PlatformRegistry? registry,
  }) : _configStore = configStore ?? ConfigStore() {
    _registry = registry ??
        PlatformRegistry([
          NeteasePlatform(),
          QqPlatform(),
          KugouPlatform(),
          KuwoPlatform(),
          BodianPlatform(),
          SodaPlatform(),
        ]);
    _downloadManager = DownloadManager(registry: _registry);
    _downloadManager.addListener(notifyListeners);
    _playerService = PlayerService(
      registry: _registry,
      onPersistState: (state) => _configStore.savePlaybackState(state),
    );
    _syncService = DeviceSyncService(
      registry: _registry,
      downloadManager: _downloadManager,
    );
    _activePlatformId = _registry.all.first.id;
  }

  final ConfigStore _configStore;
  late final PlatformRegistry _registry;
  late final DownloadManager _downloadManager;
  late final PlayerService _playerService;
  late final DeviceSyncService _syncService;

  bool _initialized = false;
  AppSettings _settings = const AppSettings();
  late String _activePlatformId;
  List<SyncTarget> _targets = [];
  List<PlaylistSummary> _bookmarkedPlaylists = [];
  ReleaseInfo? _latestRelease;
  bool _checkingUpdate = false;

  bool get initialized => _initialized;
  PlatformRegistry get registry => _registry;
  DownloadManager get downloadManager => _downloadManager;
  PlayerService get playerService => _playerService;
  DeviceSyncService get syncService => _syncService;
  AppSettings get settings => _settings;
  List<SyncTarget> get targets => List.unmodifiable(_targets);
  List<PlaylistSummary> get bookmarkedPlaylists =>
      List.unmodifiable(_bookmarkedPlaylists);
  ReleaseInfo? get latestRelease => _latestRelease;
  bool get checkingUpdate => _checkingUpdate;

  Future<ReleaseInfo?> checkForUpdates() async {
    if (_checkingUpdate) return _latestRelease;
    _checkingUpdate = true;
    notifyListeners();
    try {
      final info = await UpdateService.checkLatestRelease();
      _latestRelease = info;
      return info;
    } finally {
      _checkingUpdate = false;
      notifyListeners();
    }
  }

  MusicPlatformAdapter get activePlatform =>
      _registry.byId(_activePlatformId) ?? _registry.all.first;

  Future<void> init() async {
    if (_initialized) return;
    _settings = await _configStore.loadSettings();
    if (_settings.preferredQuality.priority > AudioQuality.hires.priority) {
      _settings = _settings.copyWith(preferredQuality: AudioQuality.hires);
    }
    _downloadManager.setMaxConcurrent(_settings.maxConcurrentDownloads);
    _applyPlatformSettings(_settings);

    final sessions = await _configStore.loadSessions();
    for (final adapter in _registry.all) {
      final saved = sessions[adapter.id];
      if (saved is Map<String, dynamic>) {
        await adapter.restoreSession(saved);
      } else {
        await adapter.restoreSession(null);
      }
    }

    _targets = await _configStore.loadSyncTargets();
    _bookmarkedPlaylists = await _configStore.loadBookmarkedPlaylists();
    final savedPlayback = await _configStore.loadPlaybackState();
    if (savedPlayback != null) {
      _playerService.restoreState(savedPlayback);
    }
    _initialized = true;
    notifyListeners();

    // Background refresh of logged-in accounts
    for (final adapter in _registry.all) {
      if (adapter.isLoggedIn) {
        adapter.refreshAccount().then((_) async {
          await persistSessions();
          notifyListeners();
        }).catchError((_) {});
      }
    }
  }

  void setActivePlatform(String platformId) {
    if (_registry.byId(platformId) == null) return;
    _activePlatformId = platformId;
    notifyListeners();
  }

  void _applyPlatformSettings(AppSettings s) {
    final soda = _registry.byId('soda');
    if (soda is SodaPlatform) {
      soda.configureSigner(
        url: s.sodaSignerUrl,
        token: s.sodaSignerToken,
      );
    }
  }

  Future<void> updateSettings(AppSettings next) async {
    _settings = next;
    _downloadManager.setMaxConcurrent(next.maxConcurrentDownloads);
    _applyPlatformSettings(next);
    await _configStore.saveSettings(next);
    notifyListeners();
  }

  Future<void> persistSessions() async {
    final map = <String, dynamic>{};
    for (final adapter in _registry.all) {
      final exported = adapter.exportSession();
      if (exported != null) {
        map[adapter.id] = exported;
      }
    }
    await _configStore.saveSessions(map);
  }

  Future<void> completeQrLogin() async {
    await persistSessions();
    notifyListeners();
  }

  Future<PlatformAccount> loginWithCookie(
    MusicPlatformAdapter adapter,
    String cookie,
  ) async {
    final account = await adapter.loginWithCookie(cookie);
    await persistSessions();
    notifyListeners();
    return account;
  }

  Future<PlatformAccount> loginWithSmsCode(
    MusicPlatformAdapter adapter,
    String phone,
    String code,
  ) async {
    final account = await adapter.loginWithSmsCode(phone, code);
    await persistSessions();
    notifyListeners();
    return account;
  }

  Future<PlatformAccount> loginWithPassword(
    MusicPlatformAdapter adapter,
    String accountName,
    String password,
  ) async {
    final account = await adapter.loginWithPassword(accountName, password);
    await persistSessions();
    notifyListeners();
    return account;
  }

  Future<void> logoutPlatform(MusicPlatformAdapter adapter) async {
    await adapter.logout();
    await persistSessions();
    notifyListeners();
  }

  Future<void> addOrUpdateTarget(SyncTarget target) async {
    final idx = _targets.indexWhere((t) => t.id == target.id);
    if (idx >= 0) {
      _targets[idx] = target;
    } else {
      _targets.add(target);
    }
    await _configStore.saveSyncTargets(_targets);
    notifyListeners();
  }

  Future<void> removeTarget(String targetId) async {
    _targets.removeWhere((t) => t.id == targetId);
    await _configStore.saveSyncTargets(_targets);
    notifyListeners();
  }

  DownloadTask downloadTrack(Track track, {String? subfolder, AudioQuality? quality}) {
    final dir = (subfolder != null && subfolder.isNotEmpty && _settings.autoCreatePlaylistSubfolder)
        ? p.join(_settings.downloadDirectory, safeFileName(subfolder))
        : _settings.downloadDirectory;
    return _downloadManager.enqueue(
      track: track,
      targetDirectory: dir,
      quality: quality ?? _settings.preferredQuality,
      filenameTemplate: _settings.filenameTemplate,
    );
  }

  List<DownloadTask> downloadPlaylistTracks(
    List<Track> tracks, {
    String? playlistTitle,
    AudioQuality? quality,
  }) {
    final dir = (playlistTitle != null &&
            playlistTitle.isNotEmpty &&
            _settings.autoCreatePlaylistSubfolder)
        ? p.join(_settings.downloadDirectory, safeFileName(playlistTitle))
        : _settings.downloadDirectory;
    return _downloadManager.enqueueBatch(
      tracks: tracks,
      targetDirectory: dir,
      quality: quality ?? _settings.preferredQuality,
      filenameTemplate: _settings.filenameTemplate,
    );
  }

  bool isPlaylistBookmarked(String uniqueKey) {
    return _bookmarkedPlaylists.any((p) => p.uniqueKey == uniqueKey);
  }

  Future<bool> toggleBookmarkPlaylist(PlaylistSummary summary) async {
    final idx =
        _bookmarkedPlaylists.indexWhere((p) => p.uniqueKey == summary.uniqueKey);
    final added = idx < 0;
    if (added) {
      _bookmarkedPlaylists.insert(0, summary);
    } else {
      _bookmarkedPlaylists.removeAt(idx);
    }
    await _configStore.saveBookmarkedPlaylists(_bookmarkedPlaylists);
    notifyListeners();
    return added;
  }

  Future<void> addBookmarkPlaylist(PlaylistSummary summary) async {
    final idx =
        _bookmarkedPlaylists.indexWhere((p) => p.uniqueKey == summary.uniqueKey);
    if (idx >= 0) {
      _bookmarkedPlaylists[idx] = summary;
    } else {
      _bookmarkedPlaylists.insert(0, summary);
    }
    await _configStore.saveBookmarkedPlaylists(_bookmarkedPlaylists);
    notifyListeners();
  }

  Future<void> removeBookmarkPlaylist(String uniqueKey) async {
    _bookmarkedPlaylists.removeWhere((p) => p.uniqueKey == uniqueKey);
    await _configStore.saveBookmarkedPlaylists(_bookmarkedPlaylists);
    notifyListeners();
  }

  @override
  void dispose() {
    _downloadManager.removeListener(notifyListeners);
    _playerService.dispose();
    super.dispose();
  }
}
