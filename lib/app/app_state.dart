import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart' show CancelToken;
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
import '../core/services/device_sync_batch.dart';
import '../core/services/device_manifest.dart';
import '../core/services/device_storage.dart';
import '../core/services/download_manager.dart';
import '../core/services/platform_storage_service.dart';
import '../core/services/player_service.dart';
import '../core/services/portable_session_token.dart';
import '../core/services/sync_log.dart';
import '../core/services/update_service.dart';
import '../core/utils/file_utils.dart';
import '../platforms/bodian/bodian_platform.dart';
import '../platforms/kugou/kugou_platform.dart';
import '../platforms/kuwo/kuwo_platform.dart';
import '../platforms/netease/netease_platform.dart';
import '../platforms/qq/qq_platform.dart';
import '../platforms/soda/soda_platform.dart';

class LegacyMigrationResult {
  const LegacyMigrationResult(this.migrated, this.remaining);
  final List<({String name, DeviceFolder folder})> migrated;
  final List<String> remaining;
}

class AppState extends ChangeNotifier {
  AppState({ConfigStore? configStore, PlatformRegistry? registry})
    : _configStore = configStore ?? ConfigStore() {
    _registry =
        registry ??
        PlatformRegistry([
          NeteasePlatform(),
          QqPlatform(),
          KugouPlatform(),
          KuwoPlatform(),
          BodianPlatform(),
          SodaPlatform(),
        ]);
    _downloadManager = DownloadManager(
      registry: _registry,
      onPersistTasks: (tasks) => _configStore.saveDownloadTasks(tasks),
    );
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
  UpdateDownloadState? _updateDownload;
  CancelToken? _updateCancelToken;
  bool _disposed = false;
  SyncLog? _syncLog;
  void logDevice(String event, Map<String, Object?> values) =>
      _syncLog?.event(event, values);

  Map<String, Object?> diagnostics({bool includeEvents = false}) => {
    'version': UpdateService.currentVersion,
    'os': Platform.operatingSystem,
    'player': _playerService.diagnostics,
    'accounts': {
      for (final adapter in _registry.all)
        adapter.id: {
          'signedIn': adapter.currentAccount != null,
          'reportedVip': adapter.currentAccount?.isVip,
        },
    },
    'syncing': isSyncing,
    'activeDownloads': _downloadManager.activeCount,
    if (includeEvents) 'events': _syncLog?.recent ?? [],
  };

  String? get syncLogPath => _syncLog?.file.path;

  String? _syncingTargetId;
  final _syncProgressNotifier = ValueNotifier<SyncProgress?>(null);
  SyncProgress? get _syncProgress => _syncProgressNotifier.value;
  set _syncProgress(SyncProgress? progress) {
    if (!_disposed) _syncProgressNotifier.value = progress;
  }

  ValueListenable<SyncProgress?> get syncProgressListenable =>
      _syncProgressNotifier;
  SyncCancelToken? _syncCancelToken;
  String? _lastSyncSummary;
  List<({Track track, String reason})> _lastSyncFailedTracks = const [];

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
  UpdateDownloadState? get updateDownload => _updateDownload;
  bool get downloadingUpdate => _updateDownload?.isActive ?? false;

  String? get syncingTargetId => _syncingTargetId;
  SyncProgress? get syncProgress => _syncProgress;
  SyncCancelToken? get syncCancelToken => _syncCancelToken;
  bool get isSyncing => _syncingTargetId != null;
  String? get lastSyncSummary => _lastSyncSummary;
  List<({Track track, String reason})> get lastSyncFailedTracks =>
      _lastSyncFailedTracks;

  void clearLastSyncSummary() {
    _lastSyncSummary = null;
    _lastSyncFailedTracks = const [];
    notifyListeners();
  }

  void setSyncChecking(String targetId, String stage) {
    _syncCancelToken ??= SyncCancelToken();
    _syncingTargetId = targetId;
    _syncProgress = SyncProgress(
      stage: stage,
      completed: 0,
      total: 0,
      phase: SyncProgressPhase.checking,
    );
    notifyListeners();
  }

  void hideSyncCheckProgress() {
    if (_syncProgress == null) return;
    _syncProgress = null;
    notifyListeners();
  }

  void clearSyncChecking() {
    _activeFolders = [];
    _syncCancelToken = null;
    _syncingTargetId = null;
    _syncProgress = null;
    notifyListeners();
  }

  void updateSyncProgress(SyncProgress progress) {
    if (_syncingTargetId == null) return;
    _syncProgress = progress;
  }

  void cancelActiveSync() {
    final token = _syncCancelToken;
    if (token == null || token.isCancelled) return;
    token.cancel();
    unawaited(PlatformStorageService.usbCancelWrite());
    notifyListeners();
  }

  final folderQueue = FolderQueue(
    onInterrupt: () => unawaited(PlatformStorageService.usbCancelWrite()),
  );
  List<DeviceSyncSelection> interruptedFolders = [];
  List<DeviceSyncSelection> _activeFolders = [];
  void disconnectDevice() {
    if (_activeFolders.isNotEmpty && _syncCancelToken?.isCancelled == false) {
      interruptedFolders = _activeFolders
          .where(
            (entry) =>
                _syncingTargetId != 'batch' ||
                folderQueue.items.any(
                  (item) =>
                      item.selection == entry &&
                      const {
                        FolderJobState.running,
                        FolderJobState.queued,
                        FolderJobState.checking,
                      }.contains(item.state),
                ),
          )
          .toList();
    }
    cancelActiveSync();
  }

  Future<List<DeviceSyncBatchItem>> runDeviceBatch(
    List<DeviceSyncSelection> selections, {
    bool planOnly = false,
  }) async {
    if (isSyncing) throw StateError('已有同步任务正在运行');
    if (selections.isEmpty) return [];
    _activeFolders = planOnly ? [] : selections;
    setSyncChecking('batch', '正在检查同步文件夹');
    _lastSyncSummary = null;
    _lastSyncFailedTracks = const [];
    final token = _syncCancelToken!;
    try {
      final items = await syncDeviceFolders(
        service: _syncService,
        selections: selections,
        settings: _settings,
        token: token,
        planOnly: planOnly,
        queue: folderQueue,
        onProgress: updateSyncProgress,
      );
      if (planOnly) return items;
      if (folderQueue.disconnected) {
        interruptedFolders = [
          for (final item in items)
            if (item.state != FolderJobState.done) item.selection,
        ];
      }
      final results = items.map((item) => item.result).nonNulls.toList();
      final copied = results.fold(0, (sum, result) => sum + result.copiedCount);
      final finished = results
          .where(
            (result) =>
                !result.cancelled &&
                result.failedCount == 0 &&
                result.incompletePlaylistCount == 0,
          )
          .length;
      final status = token.isCancelled
          ? '批量同步已停止'
          : (finished == items.length ? '批量同步完成' : '批量同步未完成');
      _lastSyncSummary =
          '$status · 已传 $copied 首 · 完成 $finished/${items.length} 个文件夹';
      _lastSyncFailedTracks = [
        for (final result in results) ...result.failedTracks,
      ];
      return items;
    } finally {
      clearSyncChecking();
    }
  }

  Future<SyncProgress> runSingleSync({
    required SyncTarget target,
    required SyncPlan plan,
    bool persistTarget = true,
    bool approveLargeDeletion = false,
    DeviceFolder? storage,
  }) async {
    if (storage != null) {
      _activeFolders = [
        (
          folder: storage,
          document: DeviceManifest({
            'target_id': target.id,
            'format': target.format.id,
            'playlists': target.boundPlaylists.map((p) => p.toJson()).toList(),
            'delete_orphaned': target.deleteOrphanedOnDevice,
            'download_lyrics': target.downloadLyrics,
            'lrc_encoding': target.lrcEncoding.name,
          }, plan.revision),
        ),
      ];
    }
    final needsSetup = _syncCancelToken == null;
    final token = _syncCancelToken ??= SyncCancelToken();
    _syncingTargetId = target.id;
    _lastSyncSummary = null;
    _lastSyncFailedTracks = const [];
    _syncProgress = const SyncProgress(stage: '正在准备同步', completed: 0, total: 0);
    notifyListeners();

    try {
      if (needsSetup) {
        await (storage ?? DeviceFolder(target.targetPath)).beginWrites();
      }
      final result = await _syncService.executeSync(
        repoRoot: _settings.repositoryDirectory,
        plan: plan,
        masterQuality: _settings.preferredQuality,
        keepLocalCache: _settings.keepSyncLocalCache,
        localDownloadDirectory: _settings.downloadDirectory,
        localFilenameTemplate: _settings.filenameTemplate,
        cancelToken: token,
        approveLargeDeletion: approveLargeDeletion,
        storage: storage,
        onProgress: updateSyncProgress,
      );
      if (persistTarget &&
          !result.cancelled &&
          result.failedCount == 0 &&
          result.incompletePlaylistCount == 0) {
        await addOrUpdateTarget(target.copyWith(lastSyncedAt: DateTime.now()));
      }
      _lastSyncFailedTracks = result.failedTracks;
      final incomplete = result.incompletePlaylistCount;
      _lastSyncSummary = result.cancelled
          ? '已停止「${target.name}」同步（已完成 ${result.copiedCount} 首，跳过 ${result.skippedCount} 首，失败 ${result.failedCount} 首）'
          : '「${target.name}」${result.stage}：传输 ${result.copiedCount} 首，跳过 ${result.skippedCount} 首，失败 ${result.failedCount} 首'
                '${incomplete == 0 ? '' : '，$incomplete 个在线歌单未读全'}';
      return result;
    } catch (e) {
      if (!token.isCancelled &&
          storage != null &&
          await deviceUnavailable(storage, e)) {
        disconnectDevice();
      }
      _syncService.onLog?.call('sync.failed', {
        'folder': target.name,
        'errorType': e.runtimeType.toString(),
      });
      _lastSyncSummary = '「${target.name}」同步失败：$e';
      rethrow;
    } finally {
      if (needsSetup) clearSyncChecking();
    }
  }

  Future<
    ({
      int copied,
      int skipped,
      int failed,
      bool cancelled,
      List<({Track track, String reason})> failedTracks,
    })
  >
  runAllSyncs() async {
    final snapshot = List<SyncTarget>.from(_targets);
    final token = SyncCancelToken();
    _syncCancelToken = token;
    _syncingTargetId = snapshot.isEmpty ? null : snapshot.first.id;
    _lastSyncSummary = null;
    _lastSyncFailedTracks = const [];

    var totalCopied = 0;
    var totalSkipped = 0;
    var totalFailed = 0;
    var incompletePlaylists = 0;
    final allFailed = <({Track track, String reason})>[];
    var cancelled = false;
    final repoRoot = _settings.repositoryDirectory;

    try {
      for (final target in snapshot) {
        if (token.isCancelled) {
          cancelled = true;
          break;
        }
        _syncingTargetId = target.id;
        _syncProgress = SyncProgress(
          stage: '正在检查「${target.name}」…',
          completed: 0,
          total: 1,
          phase: SyncProgressPhase.checking,
        );
        notifyListeners();

        await DeviceFolder(target.targetPath).beginWrites();
        token.throwIfCancelled();
        final plan = await _syncService.buildPlan(
          repoRoot: repoRoot,
          target: target,
          cancelToken: token,
          onProgress: updateSyncProgress,
        );
        final res = await _syncService.executeSync(
          repoRoot: repoRoot,
          plan: plan,
          masterQuality: _settings.preferredQuality,
          keepLocalCache: _settings.keepSyncLocalCache,
          localDownloadDirectory: _settings.downloadDirectory,
          localFilenameTemplate: _settings.filenameTemplate,
          cancelToken: token,
          onProgress: updateSyncProgress,
        );
        totalCopied += res.copiedCount;
        totalSkipped += res.skippedCount;
        totalFailed += res.failedCount;
        incompletePlaylists += res.incompletePlaylistCount;
        allFailed.addAll(res.failedTracks);
        if (res.cancelled) {
          cancelled = true;
          break;
        }
        if (res.failedCount == 0 && res.incompletePlaylistCount == 0) {
          await addOrUpdateTarget(
            target.copyWith(lastSyncedAt: DateTime.now()),
          );
        }
      }
      _lastSyncFailedTracks = List.unmodifiable(allFailed);
      final status = totalFailed == 0 && incompletePlaylists == 0
          ? '全部同步完成'
          : '同步未完成';
      _lastSyncSummary = cancelled
          ? '已停止全部同步：已传输 $totalCopied 首，跳过 $totalSkipped 首，失败 $totalFailed 首'
          : '$status：传输 $totalCopied 首，跳过 $totalSkipped 首，失败 $totalFailed 首'
                '${incompletePlaylists == 0 ? '' : '，$incompletePlaylists 个在线歌单未读全'}';
      return (
        copied: totalCopied,
        skipped: totalSkipped,
        failed: totalFailed,
        cancelled: cancelled,
        failedTracks: allFailed,
      );
    } catch (e) {
      _lastSyncSummary = '批量同步中断：$e';
      rethrow;
    } finally {
      _activeFolders = [];
      _syncCancelToken = null;
      _syncingTargetId = null;
      _syncProgress = null;
      notifyListeners();
    }
  }

  Future<ReleaseInfo?> checkForUpdates() async {
    if (_checkingUpdate) return _latestRelease;
    _checkingUpdate = true;
    notifyListeners();
    try {
      final info = await UpdateService.checkLatestRelease();
      _latestRelease = info;
      if (info != null && info.hasUpdate) {
        final current = _updateDownload;
        if (current != null &&
            current.release.version == info.version &&
            current.isActive) {
          return info;
        }
        final existingPath = await UpdateService.findDownloadedUpdate(info);
        if (existingPath != null) {
          _updateDownload = UpdateDownloadState(
            release: info,
            status: UpdateDownloadStatus.ready,
            stage: '更新包已下载并校验完成',
            filePath: existingPath,
            usingMirror: info.mirrorRecommended,
          );
        } else if (current?.release.version != info.version ||
            current?.status == UpdateDownloadStatus.ready) {
          _updateDownload = null;
        }
      } else if (_updateDownload?.isActive != true) {
        _updateDownload = null;
      }
      return info;
    } finally {
      _checkingUpdate = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> downloadUpdate(ReleaseInfo release) async {
    if (_disposed) return;
    final current = _updateDownload;
    if (current != null && current.release.version == release.version) {
      if (current.isActive) return;
      if (current.status == UpdateDownloadStatus.ready &&
          current.filePath != null &&
          await File(current.filePath!).exists()) {
        return;
      }
    }

    _updateCancelToken?.cancel('restart');
    final token = CancelToken();
    _updateCancelToken = token;
    _updateDownload = UpdateDownloadState(
      release: release,
      status: UpdateDownloadStatus.downloading,
      stage: '正在准备下载更新',
      totalBytes: release.preferredAsset?.size ?? 0,
      usingMirror: release.mirrorRecommended,
    );
    notifyListeners();

    try {
      final result = await UpdateService.downloadUpdate(
        release,
        cancelToken: token,
        onProgress: (progress) {
          if (_disposed || _updateCancelToken != token) return;
          final verifying = progress.stage.contains('校验');
          _updateDownload = UpdateDownloadState(
            release: release,
            status: verifying
                ? UpdateDownloadStatus.verifying
                : UpdateDownloadStatus.downloading,
            stage: progress.stage,
            receivedBytes: progress.receivedBytes,
            totalBytes: progress.totalBytes,
            speedBytesPerSecond: progress.speedBytesPerSecond,
            usingMirror: progress.usingMirror,
          );
          notifyListeners();
        },
      );
      if (_disposed || _updateCancelToken != token) return;
      _updateDownload = UpdateDownloadState(
        release: release,
        status: UpdateDownloadStatus.ready,
        stage: '更新包已下载并校验完成',
        receivedBytes: result.size,
        totalBytes: result.size,
        usingMirror: result.usedMirror,
        filePath: result.filePath,
      );
    } on UpdateDownloadCancelled {
      if (_disposed || _updateCancelToken != token) return;
      _updateDownload = UpdateDownloadState(
        release: release,
        status: UpdateDownloadStatus.cancelled,
        stage: '已取消下载更新',
      );
    } catch (error) {
      if (_disposed || _updateCancelToken != token) return;
      _updateDownload = UpdateDownloadState(
        release: release,
        status: UpdateDownloadStatus.failed,
        stage: '更新下载失败',
        errorMessage: error.toString(),
      );
    } finally {
      if (_updateCancelToken == token) _updateCancelToken = null;
      if (!_disposed) notifyListeners();
    }
  }

  void cancelUpdateDownload() {
    final token = _updateCancelToken;
    if (token == null || token.isCancelled) return;
    token.cancel('user');
    notifyListeners();
  }

  Future<bool> openUpdatePackage() async {
    final path = _updateDownload?.filePath;
    if (path == null || path.isEmpty) return false;
    final current = _updateDownload!;
    if (await UpdateService.findDownloadedUpdate(current.release) != path) {
      if (_updateDownload == current) {
        _updateDownload = UpdateDownloadState(
          release: current.release,
          status: UpdateDownloadStatus.failed,
          stage: '更新包校验失败，请重新下载',
        );
        notifyListeners();
      }
      return false;
    }
    if (_updateDownload != current) return false;
    return UpdateService.openDownloadedUpdate(path);
  }

  Future<void> dismissUpdate(ReleaseInfo release) async {
    if (_settings.dismissedUpdateVersion == release.version) return;
    await updateSettings(
      _settings.copyWith(dismissedUpdateVersion: release.version),
    );
  }

  MusicPlatformAdapter get activePlatform =>
      _registry.byId(_activePlatformId) ?? _registry.all.first;

  Future<void> init() async {
    if (_initialized) return;
    _settings = await _configStore.loadSettings();
    try {
      final data = await _configStore.getBaseDirectory();
      final logs = await Directory(p.join(data.path, 'logs')).create();
      _syncLog = SyncLog(
        File(
          p.join(
            logs.path,
            'sync-${DateTime.now().millisecondsSinceEpoch}-$pid.jsonl',
          ),
        ),
        verbose: kDebugMode,
      );
      _syncService.onLog = _syncLog!.event;
      _playerService.onLog = _syncLog!.event;
      _downloadManager.onLog = _syncLog!.event;
      _syncLog!.event('session.started', {'debug': kDebugMode});
    } on FileSystemException {
      // An unavailable log directory must not prevent application startup.
    }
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
    final savedDownloads = await _configStore.loadDownloadTasks();
    if (savedDownloads.isNotEmpty) {
      _downloadManager.restoreTasks(savedDownloads);
    }
    final savedPlayback = await _configStore.loadPlaybackState();
    if (savedPlayback != null) {
      _playerService.restoreState(savedPlayback);
    }
    _initialized = true;
    notifyListeners();

    // Background refresh of logged-in accounts
    for (final adapter in _registry.all) {
      if (adapter.isLoggedIn) {
        adapter
            .refreshAccount()
            .then((_) async {
              await persistSessions();
              notifyListeners();
            })
            .catchError((_) {});
      }
    }
  }

  void setActivePlatform(String platformId) {
    if (_registry.byId(platformId) == null) return;
    _activePlatformId = platformId;
    notifyListeners();
  }

  void _applyPlatformSettings(AppSettings s) {
    _downloadManager.metadata.includeTranslations = s.includeTranslatedLyrics;
    _downloadManager.autoReplaceAudioSource = s.autoReplaceAudioSource;
    _downloadManager.audioFallbackSourceIds = s.audioFallbackSourceIds;
    final soda = _registry.byId('soda');
    if (soda is SodaPlatform) {
      soda.configureSigner(url: s.sodaSignerUrl, token: s.sodaSignerToken);
    }
  }

  Future<void> updateSettings(AppSettings next) async {
    _settings = next;
    _applyPlatformSettings(next);
    _downloadManager.setMaxConcurrent(next.maxConcurrentDownloads);
    await _configStore.saveSettings(next);
    notifyListeners();
  }

  Future<void> persistSessions() async {
    await _playerService.accountChanged();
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

  String? exportPortableSessionToken(MusicPlatformAdapter adapter) {
    final account = adapter.currentAccount;
    final session = adapter.exportSession();
    if (account == null || session == null) return null;
    return PortableSessionToken.encode(
      platformId: adapter.id,
      session: session,
      account: account.toJson(),
    );
  }

  Future<PlatformAccount> importPortableSessionToken(String rawToken) async {
    final payload = PortableSessionToken.decode(rawToken);
    final adapter = _registry.byId(payload.platformId);
    if (adapter == null) {
      throw PlatformException('当前版本不支持登录令牌中的平台：${payload.platformId}');
    }
    final previousSession = adapter.exportSession();
    try {
      await adapter.restoreSession(payload.session);
      final strictVerifier = adapter is StrictSessionVerificationSource
          ? adapter as StrictSessionVerificationSource
          : null;
      final account = strictVerifier != null
          ? await strictVerifier.verifyRestoredSession()
          : await adapter.refreshAccount();
      if (account == null) {
        throw PlatformException('登录令牌已失效，平台未接受该会话');
      }
      final expectedUserId =
          payload.account?['userId']?.toString().trim() ?? '';
      if (expectedUserId.isNotEmpty && account.userId != expectedUserId) {
        throw PlatformException('登录令牌对应的账号与服务器返回账号不一致');
      }
      await persistSessions();
      notifyListeners();
      return account;
    } catch (_) {
      await adapter.restoreSession(previousSession);
      notifyListeners();
      rethrow;
    }
  }

  Future<PlatformAccount> loginWithCookie(
    MusicPlatformAdapter adapter,
    String cookie,
  ) async {
    try {
      final account = await adapter.loginWithCookie(cookie);
      await persistSessions();
      notifyListeners();
      return account;
    } catch (_) {
      await _persistIdentityAfterFailedLogin();
      rethrow;
    }
  }

  Future<PlatformAccount> loginWithSmsCode(
    MusicPlatformAdapter adapter,
    String phone,
    String code,
  ) async {
    try {
      final account = await adapter.loginWithSmsCode(phone, code);
      await persistSessions();
      notifyListeners();
      return account;
    } catch (_) {
      await _persistIdentityAfterFailedLogin();
      rethrow;
    }
  }

  Future<PlatformAccount> loginWithPassword(
    MusicPlatformAdapter adapter,
    String accountName,
    String password,
  ) async {
    try {
      final account = await adapter.loginWithPassword(accountName, password);
      await persistSessions();
      notifyListeners();
      return account;
    } catch (_) {
      await _persistIdentityAfterFailedLogin();
      rethrow;
    }
  }

  Future<void> _persistIdentityAfterFailedLogin() async {
    // Guest identity, NMTID and CSRF cookies can change even when the final
    // credential request is rejected. Persisting must never hide that error.
    try {
      await persistSessions();
    } catch (_) {}
    notifyListeners();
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

  Future<void> _legacyMigrationQueue = Future<void>.value();

  Future<LegacyMigrationResult> autoMigrateLegacyTargets({
    Map<DeviceFolder, DeviceManifest> folders = const {},
  }) {
    final work = _legacyMigrationQueue.then(
      (_) => _autoMigrateLegacyTargets(folders),
    );
    _legacyMigrationQueue = work.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return work;
  }

  Future<LegacyMigrationResult> _autoMigrateLegacyTargets(
    Map<DeviceFolder, DeviceManifest> folders,
  ) async {
    final migrated = <({String name, DeviceFolder folder})>[];
    if (isSyncing || _targets.isEmpty || folders.isEmpty)
      return LegacyMigrationResult(migrated, const []);
    final claimedLocations = <String>{};
    for (final legacy in targets) {
      try {
        final exact = folders.entries
            .where(
              (entry) =>
                  entry.key.location == legacy.targetPath ||
                  (!entry.key.remote &&
                      p.isAbsolute(legacy.targetPath) &&
                      p.equals(
                        p.normalize(entry.key.location),
                        p.normalize(legacy.targetPath),
                      )),
            )
            .firstOrNull;
        final sameId = folders.entries
            .where(
              (entry) =>
                  entry.value.data['target_id'] == legacy.id &&
                  matchesLegacyTarget(legacy, entry.value, entry.key),
            )
            .toList();
        final compatible = folders.entries
            .where(
              (entry) =>
                  matchesLegacyTarget(legacy, entry.value, entry.key) &&
                  _targets
                          .where(
                            (candidate) => matchesLegacyTarget(
                              candidate,
                              entry.value,
                              entry.key,
                            ),
                          )
                          .length ==
                      1,
            )
            .toList();
        final match = sameId.length == 1
            ? sameId.single
            : sameId.isNotEmpty
            ? null
            : exact ?? (compatible.length == 1 ? compatible.single : null);
        if (sameId.length > 1) continue;
        final folder = match?.key;
        if (folder == null || claimedLocations.contains(folder.location))
          continue;
        final current = await DeviceManifest.load(folder);
        await migrateLegacyTarget(legacy, folder, current);
        claimedLocations.add(folder.location);
        migrated.add((name: legacy.name, folder: folder));
      } on Object {
        // An unavailable, ambiguous or unrelated destination leaves its old
        // rule in the queue. It can be picked up when that device is opened.
      }
    }
    return LegacyMigrationResult(
      migrated,
      _targets.map((t) => t.name).toList(),
    );
  }

  bool matchesLegacyTarget(
    SyncTarget legacy,
    DeviceManifest document,
    DeviceFolder folder,
  ) {
    if (document.data.isEmpty || document.readOnly || document.recovered)
      return false;
    if (document.data['target_id'] == legacy.id) return true;
    final device = _syncService.targetFromManifest(folder.location, document);
    final legacyKeys = legacy.boundPlaylists
        .map((playlist) => playlist.uniqueKey)
        .toSet();
    final deviceKeys = device.boundPlaylists
        .map((playlist) => playlist.uniqueKey)
        .toSet();
    return legacyKeys.isNotEmpty &&
        device.format == legacy.format &&
        setEquals(legacyKeys, deviceKeys);
  }

  Future<void> migrateLegacyTarget(
    SyncTarget legacy,
    DeviceFolder folder,
    DeviceManifest confirmed,
  ) async {
    if (!_targets.any((target) => target.id == legacy.id)) return;
    if (!await folder.connected()) throw StateError('随身听已经断开，请重新打开');
    final current = await DeviceManifest.load(folder);
    if (current.revision != confirmed.revision ||
        current.data.isEmpty != confirmed.data.isEmpty) {
      throw StateError('设备上的同步规则已变化，请重新选择');
    }
    if (current.readOnly) throw StateError('这份设备配置暂时无法安全写入');
    if (current.data.isEmpty) {
      await _syncService.saveFolderConfig(
        legacy.copyWith(targetPath: folder.location),
        current,
        storage: folder,
      );
    } else {
      if (!matchesLegacyTarget(legacy, current, folder)) {
        throw StateError('该文件夹已有其他规则，请选择与旧规则对应的位置，或选择空文件夹');
      }
      if (current.schema < DeviceManifest.version) {
        final device = _syncService.targetFromManifest(
          folder.location,
          current,
        );
        await _syncService.saveFolderConfig(device, current, storage: folder);
      }
    }
    await removeTarget(legacy.id);
  }

  Future<void> removeTarget(String targetId) async {
    final remaining = _targets
        .where((target) => target.id != targetId)
        .toList();
    await _configStore.saveSyncTargets(remaining);
    _targets = remaining;
    notifyListeners();
  }

  DownloadTask downloadTrack(
    Track track, {
    String? subfolder,
    AudioQuality? quality,
    String? targetDirectory,
    bool allowSourceFallback = true,
  }) {
    final dir = (targetDirectory != null && targetDirectory.isNotEmpty)
        ? targetDirectory
        : (subfolder != null &&
              subfolder.isNotEmpty &&
              _settings.autoCreatePlaylistSubfolder)
        ? p.join(_settings.downloadDirectory, safeFileName(subfolder))
        : _settings.downloadDirectory;
    return _downloadManager.enqueue(
      track: track,
      targetDirectory: dir,
      quality: quality ?? _settings.preferredQuality,
      filenameTemplate: _settings.filenameTemplate,
      allowSourceFallback: allowSourceFallback,
    );
  }

  List<DownloadTask> downloadPlaylistTracks(
    List<Track> tracks, {
    String? playlistTitle,
    AudioQuality? quality,
    String? targetDirectory,
  }) {
    final dir = (targetDirectory != null && targetDirectory.isNotEmpty)
        ? targetDirectory
        : (playlistTitle != null &&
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
    final idx = _bookmarkedPlaylists.indexWhere(
      (p) => p.uniqueKey == summary.uniqueKey,
    );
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
    final idx = _bookmarkedPlaylists.indexWhere(
      (p) => p.uniqueKey == summary.uniqueKey,
    );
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
    _disposed = true;
    _updateCancelToken?.cancel('dispose');
    folderQueue.dispose();
    _syncService.onLog = null;
    unawaited(_syncLog?.close());
    _playerService.dispose();
    _syncProgressNotifier.dispose();
    super.dispose();
  }
}
