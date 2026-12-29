import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' show FontFeature;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart' as mx;
import 'package:m3e_collection/m3e_collection.dart';

import '../../app/app_state.dart';
import '../../app/ui_style.dart';
import '../../core/models/audio_quality.dart';
import '../../core/models/playlist.dart';
import '../../core/models/sync_target.dart';
import '../../core/services/device_health.dart';
import '../../core/services/device_manifest.dart';
import '../../core/services/device_storage.dart';
import '../../core/services/device_sync_batch.dart';
import '../../core/services/platform_storage_service.dart';
import '../../core/services/player_service.dart';
import '../../core/utils/file_utils.dart' show formatBytes;
import '../widgets/md3_polygon_refresh.dart';
import '../widgets/adaptive_controls.dart';
import '../widgets/artwork_route.dart';
import '../widgets/audio_replacement_badge.dart';
import '../widgets/cached_cover_image.dart';
import '../widgets/device_dialog.dart';
import '../widgets/device_sync_confirmation.dart';
import '../widgets/device_sync_failure_dialog.dart';
import '../widgets/folder_queue_sheet.dart';
import '../widgets/md3_pill_switcher.dart';
import '../widgets/miuix_icons.dart';
import '../widgets/ui_dialog.dart';
import 'playlist_detail_page.dart';

typedef DeviceConfigEditor = Future<bool> Function(
  SyncTarget target,
  DeviceManifest document,
  DeviceFolder folder, {
  required bool addPlaylist,
});

class DeviceLibraryView extends StatefulWidget {
  const DeviceLibraryView({
    super.key,
    required this.app,
    required this.root,
    required this.name,
    required this.editConfig,
    required this.onSwitchDevice,
    required this.onHelp,
    required this.onScanComplete,
  });

  final AppState app;
  final DeviceFolder root;
  final String name;
  final DeviceConfigEditor editConfig;
  final VoidCallback onSwitchDevice;
  final VoidCallback onHelp;
  final Future<List<DeviceFolder>> Function(Map<DeviceFolder, DeviceManifest>)
  onScanComplete;

  static Future<({DeviceFolder root, String name})?> open(
    BuildContext context,
  ) async {
    return showDeviceDialog<({DeviceFolder root, String name})>(
      context: context,
      barrierDismissible: false,
      builder: (_) => Platform.isAndroid
          ? const _AndroidDevicePicker()
          : const _DesktopDevicePicker(),
    );
  }

  static Future<DeviceFolder?> pickFolder(
    BuildContext context,
    DeviceFolder root,
  ) => showDeviceDialog<DeviceFolder>(
    context: context,
    builder: (_) => _DeviceFolderPicker(root: root),
  );

  static Future<void> showDeviceLocation(
    BuildContext context,
    DeviceFolder folder,
  ) => showDeviceDialog<void>(
    context: context,
    builder: (_) => _DeviceFolderPicker(
      root: folder,
      allowCreate: false,
      locationOnly: true,
    ),
  );

  @override
  State<DeviceLibraryView> createState() => _DeviceLibraryViewState();
}

class _AndroidDevicePicker extends StatefulWidget {
  const _AndroidDevicePicker();

  @override
  State<_AndroidDevicePicker> createState() => _AndroidDevicePickerState();
}

class _AndroidDevicePickerState extends State<_AndroidDevicePicker> {
  late Future<List<UsbOtgDevice>> _devices =
      PlatformStorageService.listUsbOtgDevices();
  List<UsbOtgPartition>? _partitions;
  String _deviceName = '';
  bool _busy = false;
  String? _error;

  Future<void> _openUsb(UsbOtgDevice device) async {
    if (device.mountedBySystem) {
      await _openSafForVolume(
        device.mountedVolumeUuid,
        fallbackName: device.productName,
      );
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (!device.hasPermission &&
          !await PlatformStorageService.requestUsbOtgPermission(
            device.vendorId,
            device.productId,
            instance: device.instance,
          )) {
        throw StateError('USB 授权未完成，可重试或使用系统文件选择器');
      }
      final parts = await PlatformStorageService.openUsbOtgPartitions(
        device.vendorId,
        device.productId,
        instance: device.instance,
      );
      if (parts.isEmpty) throw StateError('没有可读取的 USB 分区');
      if (!mounted) return;
      _deviceName = device.productName;
      if (parts.length == 1) {
        _selectPartition(parts.single);
      } else {
        setState(() => _partitions = parts);
      }
    } catch (error) {
      if (!mounted) return;
      final message = '$error';
      if (message.contains('系统已挂载') ||
          message.contains('系统正在使用') ||
          message.contains('系统文件授权')) {
        setState(() => _busy = false);
        await _openSafForVolume(
          device.mountedVolumeUuid,
          fallbackName: device.productName,
        );
        return;
      }
      setState(() => _error = message);
    } finally {
      if (mounted && _busy) setState(() => _busy = false);
    }
  }

  void _selectPartition(UsbOtgPartition partition) {
    Navigator.pop(context, (
      root: DeviceFolder(
        partition.uri,
        writeBlockReason: partition.writeBlockReason,
      ),
      name: '$_deviceName · ${partition.label}',
    ));
  }

  Future<void> _openSafForVolume(
    String? volumeUuid, {
    String? fallbackName,
  }) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final uri = await PlatformStorageService.pickSafDirectory(
        volumeUuid: volumeUuid,
      );
      if (uri == null || !mounted) return;
      final name = await PlatformStorageService.safDisplayName(uri);
      if (mounted) {
        Navigator.pop(context, (
          root: DeviceFolder(uri),
          name: name ?? fallbackName ?? '已授权随身听',
        ));
      }
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openSaf() => _openSafForVolume(null);

  @override
  Widget build(BuildContext context) {
    final refresh = _busy
        ? null
        : () => setState(() {
            _partitions = null;
            _devices = PlatformStorageService.listUsbOtgDevices();
          });
    return PopScope(
      canPop: !_busy,
      child: UiDialog(
        title: const Text('打开随身听'),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_busy) const LinearProgressIndicator().forUi(context),
                if (_partitions != null)
                  for (final partition in _partitions!)
                    ListTile(
                      leading: const Icon(Icons.sd_storage_outlined),
                      title: Text(partition.label),
                      onTap: _busy ? null : () => _selectPartition(partition),
                    ).forUi(context)
                else
                  FutureBuilder(
                    future: _devices,
                    builder: (context, snapshot) {
                      if (!snapshot.hasData)
                        return const LinearProgressIndicator().forUi(context);
                      final devices = snapshot.data!;
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          const Text('检测到随身听'),
                          if (devices.isEmpty) const Text('插入随身听后刷新设备列表。'),
                          for (final device in devices)
                            ListTile(
                              leading: Icon(
                                device.mountedBySystem
                                    ? Icons.sd_storage_outlined
                                    : Icons.usb_rounded,
                              ),
                              title: Text(device.productName),
                              subtitle: Text(
                                device.mountedBySystem
                                    ? '系统已挂载 · 轻触授权整盘访问'
                                    : device.hasPermission
                                    ? '已授权 · USB 直连'
                                    : '轻触授权并打开',
                              ),
                              onTap: _busy ? null : () => _openUsb(device),
                            ).forUi(context),
                        ],
                      );
                    },
                  ),
                if (_error != null)
                  Text(
                    _error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                const Divider(),
                ListTile(
                  leading: const Icon(Icons.folder_open_outlined),
                  title: const Text('使用系统文件选择器'),
                  subtitle: const Text('可选时授权整个盘，也可以授权其中一个目录'),
                  onTap: _busy ? null : _openSaf,
                ).forUi(context),
              ],
            ),
          ),
        ),
        actions: [
          if (!AppUi.isMiuix(context))
            TextButton(onPressed: refresh, child: const Text('刷新设备')),
          TextButton(
            onPressed: _busy ? null : () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          if (AppUi.isMiuix(context))
            FilledButton(onPressed: refresh, child: const Text('刷新设备')),
        ],
      ),
    );
  }
}

class _DesktopDevicePicker extends StatefulWidget {
  const _DesktopDevicePicker();

  @override
  State<_DesktopDevicePicker> createState() => _DesktopDevicePickerState();
}

class _DesktopDevicePickerState extends State<_DesktopDevicePicker> {
  late Future<List<String>> _locations = _mountedLocations();
  bool _busy = false;
  String? _error;

  Future<List<String>> _mountedLocations() async {
    final locations = <String>{};
    if (Platform.isLinux) {
      try {
        final lines = await File('/proc/self/mountinfo').readAsLines();
        for (final line in lines) {
          final fields = line.split(' ');
          if (fields.length < 6) continue;
          final mount = fields[4].replaceAllMapped(
            RegExp(r'\\([0-7]{3})'),
            (match) => String.fromCharCode(int.parse(match[1]!, radix: 8)),
          );
          if (mount.startsWith('/run/media/') ||
              mount.startsWith('/media/') ||
              mount == '/mnt' ||
              mount.startsWith('/mnt/')) {
            locations.add(mount);
          }
        }
      } on FileSystemException {
        // Standard directory shortcuts are still available.
      }
    } else if (Platform.isWindows) {
      final drives = await Future.wait([
        for (var code = 65; code <= 90; code++)
          Directory('${String.fromCharCode(code)}:/').exists().then(
            (exists) => exists ? '${String.fromCharCode(code)}:/' : null,
          ),
      ]);
      locations.addAll(drives.whereType<String>());
    } else if (Platform.isMacOS && await Directory('/Volumes').exists()) {
      await for (final volume in Directory(
        '/Volumes',
      ).list(followLinks: false)) {
        if (volume is Directory) locations.add(volume.path);
      }
    }
    return locations.toList()..sort();
  }

  String _name(String path) =>
      Directory(path).uri.pathSegments
          .where((part) => part.isNotEmpty)
          .lastOrNull ??
      path;

  Future<void> _choose(String path) =>
      _pick(() async => DeviceFolder.openLocal(path));

  Future<void> _browse(String path) => _pick(() async {
    final root = await DeviceFolder.openLocal(path);
    if (!mounted) return null;
    return showDeviceDialog<DeviceFolder>(
      context: context,
      builder: (_) => _DeviceFolderPicker(root: root, allowCreate: false),
    );
  });

  Future<void> _pick(Future<DeviceFolder?> Function() select) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final folder = await select();
      if (folder != null && mounted) {
        Navigator.pop(context, (root: folder, name: _name(folder.location)));
      }
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final home =
        Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'];
    final refresh = _busy
        ? null
        : () => setState(() => _locations = _mountedLocations());
    return PopScope(
      canPop: !_busy,
      child: UiDialog(
        title: const Text('选择设备'),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                FutureBuilder(
                  future: _locations,
                  builder: (_, snapshot) {
                    if (snapshot.connectionState != ConnectionState.done) {
                      return const LinearProgressIndicator().forUi(context);
                    }
                    final locations = snapshot.data ?? const <String>[];
                    if (locations.isEmpty) {
                      return const Padding(
                        padding: EdgeInsets.symmetric(vertical: 8),
                        child: Text('没有检测到已挂载的随身听。可以刷新设备，或浏览文件夹。'),
                      );
                    }
                    return Column(
                      children: [
                        for (final path in locations)
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: const Icon(Icons.sd_storage_outlined),
                            title: Text(_name(path)),
                            subtitle: Text(
                              path,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            onTap: _busy ? null : () => _choose(path),
                            trailing: IconButtonM3E(
                              size: IconButtonM3ESize.xs,
                              tooltip: '浏览 ${_name(path)}',
                              onPressed: _busy ? null : () => _browse(path),
                              icon: const Icon(Icons.chevron_right),
                            ).forUi(context),
                          ).forUi(context),
                      ],
                    );
                  },
                ),
                if (_error != null)
                  Text(
                    _error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                if (!AppUi.isMiuix(context)) const Divider(),
                if (home != null)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.folder_open_outlined),
                    title: const Text('浏览文件夹'),
                    onTap: _busy ? null : () => _browse(home),
                  ).forUi(context),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.open_in_new),
                  title: const Text('使用系统文件选择器'),
                  onTap: _busy
                      ? null
                      : () => _pick(() async {
                          final uri = await FilePicker.pickDirectory(
                            dialogTitle: '选择随身听所在的盘或文件夹',
                          );
                          return uri == null
                              ? null
                              : DeviceFolder.openLocal(uri.toFilePath());
                        }),
                ).forUi(context),
              ],
            ),
          ),
        ),
        actions: [
          if (!AppUi.isMiuix(context))
            TextButton(onPressed: refresh, child: const Text('刷新设备')),
          TextButton(
            onPressed: _busy ? null : () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          if (AppUi.isMiuix(context))
            FilledButton(onPressed: refresh, child: const Text('刷新设备')),
        ],
      ),
    );
  }
}

class _DeviceLibraryViewState extends State<DeviceLibraryView>
    with SingleTickerProviderStateMixin {
  late final _tabs = TabController(length: 2, vsync: this);
  final _records = <String, ({DeviceFolder folder, DeviceManifest document})>{};
  final _shown = <String>{};
  final _audioPattern = RegExp(
    r'\.(mp3|flac|m4a|aac|ogg|opus|wav|wma|aiff)$',
    caseSensitive: false,
  );
  final _audioByFolder = <String, Map<String, DeviceAudio>>{};
  final _scannedFolders = <String>{};
  final _scanIssues = <String, ({DeviceFolder folder, List<String> details})>{};
  Future<void>? _scanTask;
  var _scanId = 0;
  var _stoppingScan = false;
  var _refreshingAfterSync = false;
  var _scanning = false;
  int? _pullingTab;
  var _migrating = false;
  bool get _hasUnreadable => _scanIssues.isNotEmpty;
  var _scanComplete = false;
  String _query = '';
  Timer? _connectionTimer;
  bool _checkingConnection = false;
  bool _disconnected = false;

  @override
  void initState() {
    super.initState();
    unawaited(_scan());
    _connectionTimer = Timer.periodic(
      const Duration(seconds: 3),
      (_) => _checkConnection(),
    );
  }

  Future<void> _checkConnection() async {
    if (_checkingConnection) return;
    _checkingConnection = true;
    try {
      var connected = await widget.root.connected();
      if (!mounted) return;
      if (!connected) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
        connected = await widget.root.connected();
        if (!mounted) return;
      }
      if (connected) {
        final remounted = widget.root.consumeMountChange();
        if (_disconnected) {
          if (widget.app.isSyncing || _scanTask != null) return;
          setState(() {
            _disconnected = false;
            _scanComplete = false;
          });
          widget.app.logDevice('device.reconnected', {
            'usb': widget.root.isUsb,
          });
          _notice('随身听已重新连接，正在刷新设备');
          unawaited(_scan());
        } else if (remounted) {
          _notice('随身听挂载已刷新，已自动继续连接');
        }
        return;
      }
      if (_disconnected) return;
      widget.app.logDevice('device.disconnected', {
        'usb': widget.root.isUsb,
        'syncing': widget.app.isSyncing,
      });
      _scanId++;
      setState(() {
        _scanning = false;
        _scanComplete = false;
        _disconnected = true;
      });
      widget.app.disconnectDevice();
      await widget.app.playerService.closeDevicePlayback();
      _notice('随身听连接已断开，同步已停止，正在等待重新连接');
    } catch (error) {
      widget.app.logDevice('device.probe_failed', {
        'usb': widget.root.isUsb,
        'errorType': error.runtimeType.toString(),
        'reasonCode': error is TimeoutException ? 'timeout' : 'probe',
      });
      // Providers can transiently fail to query metadata during a transfer.
      // Surface operation failures through scanning or sync feedback.
    } finally {
      _checkingConnection = false;
    }
  }

  @override
  void dispose() {
    _scanId++;
    _connectionTimer?.cancel();
    _tabs.dispose();
    super.dispose();
  }

  Future<void> _scan() async {
    if (_disconnected || _scanTask != null || widget.app.isSyncing) return;
    final task = _readDevice();
    _scanTask = task;
    try {
      await task;
    } finally {
      _scanTask = null;
      if (mounted && _stoppingScan) {
        setState(() {
          _scanning = false;
          _stoppingScan = false;
        });
      }
    }
  }

  Future<void> _stopScan() async {
    final task = _scanTask;
    if (task == null) return;
    if (_scanning && !_stoppingScan) {
      _scanId++;
      setState(() => _stoppingScan = true);
    }
    await task;
  }

  Future<void> _refreshFolder(DeviceFolder folder) async {
    await _stopScan();
    if (!mounted || _disconnected) return;
    await _readDevice(onlyFolder: folder);
  }

  Future<void> _readDevice({DeviceFolder? onlyFolder}) async {
    final fullScan = onlyFolder == null;
    final id = ++_scanId;
    bool current() => mounted && id == _scanId;
    if (fullScan) {
      setState(() {
        _scanning = true;
        _scanComplete = false;
        _scanIssues.clear();
        _scannedFolders.clear();
      });
    }
    final previousFolders = _records.keys.toSet();
    final pending = Queue<DeviceFolder>.of([onlyFolder ?? widget.root]);
    final visited = <String>{};
    final migrationFolders = <DeviceFolder, DeviceManifest>{};
    final legacyPaths = widget.app.targets
        .map((target) => target.targetPath)
        .toSet();
    Future<void> scanFolder(DeviceFolder folder) async {
      final audio = <String, DeviceAudio>{};
      final issues = <String>[];
      var chunk = <String, DeviceAudio>{};
      var hasManifest = false;
      var listingFailed = false;
      DeviceManifest? early;
      Future<void> readEarly() async {
        try {
          early = await DeviceManifest.load(folder);
          if (!current() || early!.revision == null) return;
          setState(
            () =>
                _records[folder.location] = (folder: folder, document: early!),
          );
        } catch (_) {
          // The full scan below handles unreadable manifests and backups.
        }
      }

      if (fullScan && previousFolders.contains(folder.location))
        await readEarly();
      try {
        await for (final item in folder.entries().handleError((Object error) {
          final failure = error as DeviceFileReadException;
          issues.add('${failure.name} · ${_scanError(failure.cause)}');
        }, test: (error) => error is DeviceFileReadException)) {
          if (!current()) return;
          if (item.directory) {
            final androidPrivateDirectory =
                folder.relativePath.toLowerCase() == 'android' &&
                const {'data', 'obb'}.contains(item.name.toLowerCase());
            if (fullScan &&
                !androidPrivateDirectory &&
                !isSystemStorageDirectory(item.name)) {
              if (previousFolders.contains(item.folder.location)) {
                pending.addFirst(item.folder);
              } else {
                pending.add(item.folder);
              }
            }
            continue;
          }
          if (const {
            DeviceManifest.filename,
            '${DeviceManifest.filename}.bak',
            '${DeviceManifest.filename}.v2.bak',
          }.contains(item.name)) {
            if (fullScan && !hasManifest && early == null) await readEarly();
            hasManifest = true;
          }
          if (item.size <= 0 ||
              item.name.startsWith('.music-sync-meta-') ||
              !_audioPattern.hasMatch(item.name)) {
            continue;
          }
          final file = DeviceAudio(
            folder: folder,
            name: item.name,
            size: item.size,
          );
          audio[item.name] = file;
          if (!fullScan) continue;
          chunk[item.name] = file;
          if (chunk.length >= 32) {
            setState(
              () => _audioByFolder
                  .putIfAbsent(folder.location, () => {})
                  .addAll(chunk),
            );
            chunk = {};
            // Yield to the frame loop without adding a fixed sleep per batch.
            await Future<void>.delayed(Duration.zero);
            if (!current()) return;
          }
        }
      } catch (error) {
        listingFailed = true;
        issues.add('目录列表 · ${_scanError(error)}');
      }
      if (!current()) return;
      DeviceManifest? record;
      if (hasManifest || (listingFailed && !folder.remote)) {
        try {
          final loaded = early ?? await DeviceManifest.load(folder);
          if (hasManifest ||
              loaded.revision != null ||
              loaded.data.isNotEmpty) {
            record = loaded;
          }
        } catch (error) {
          issues.add('歌单配置 · ${_scanError(error)}');
        }
      }
      if (!current()) return;
      if (fullScan &&
          issues.isEmpty &&
          (record != null || legacyPaths.contains(folder.location))) {
        migrationFolders[folder] = record ?? const DeviceManifest({}, null);
      }
      if (record != null) {
        final tracks = record.data['tracks'];
        if (tracks is Map) {
          for (final entry in tracks.entries) {
            final raw = entry.value;
            if (raw is! Map) continue;
            final filename = raw['filename']?.toString();
            final existing = filename == null ? null : audio[filename];
            if (existing == null) continue;
            audio[existing.name] = existing.withRecord(
              entry.key.toString(),
              raw,
            );
          }
        }
      }
      setState(() {
        if (audio.isEmpty) {
          _audioByFolder.remove(folder.location);
        } else {
          _audioByFolder[folder.location] = audio;
        }
        if (record != null) {
          _records[folder.location] = (folder: folder, document: record);
        } else if (issues.isEmpty) {
          _records.remove(folder.location);
        }
        if (issues.isEmpty) {
          _scanIssues.remove(folder.location);
          _scannedFolders.add(folder.location);
        } else {
          _scanIssues[folder.location] = (folder: folder, details: issues);
          _scannedFolders.remove(folder.location);
        }
      });
    }

    // Scan each breadth-first level in bounded batches. This avoids timers and
    // polling, so idle UI stays settleable, while still overlapping slow USB
    // directory reads.
    final batchSize = widget.root.isUsb || !widget.root.remote ? 1 : 4;
    while (pending.isNotEmpty && current()) {
      final batch = <DeviceFolder>[];
      while (pending.isNotEmpty && batch.length < batchSize) {
        final folder = pending.removeFirst();
        if (visited.add(folder.location)) batch.add(folder);
      }
      if (batch.isEmpty) continue;
      await Future.wait(batch.map(scanFolder));
    }

    if (!current() || !fullScan) return;
    setState(() {
      _scanning = false;
      _scanComplete = true;
      if (!_hasUnreadable) {
        _records.removeWhere((location, _) => !visited.contains(location));
        _audioByFolder.removeWhere(
          (location, _) => !visited.contains(location),
        );
      }
    });

    if (widget.root.writeBlockReason != null ||
        widget.app.targets.isEmpty ||
        migrationFolders.isEmpty) {
      return;
    }
    setState(() => _migrating = true);
    try {
      final migrated = await widget.onScanComplete(migrationFolders);
      for (final folder in migrated) {
        if (!current()) return;
        if (!visited.contains(folder.location)) continue;
        try {
          final document = await DeviceManifest.load(folder);
          if (current()) {
            setState(
              () => _records[folder.location] = (
                folder: folder,
                document: document,
              ),
            );
          }
        } catch (_) {
          // A removed device will be reflected by the connection check.
        }
      }
    } finally {
      if (mounted) setState(() => _migrating = false);
    }
  }

  List<({DeviceFolder folder, DeviceManifest document})> _sortedRecords() {
    final entries = _records.values.toList();
    entries.sort(
      (a, b) => a.folder.relativePath.compareTo(b.folder.relativePath),
    );
    return entries;
  }

  void _notice(String text) {
    if (!mounted) return;
    final reconnect =
        isUsbTransportError(text) ||
        text.contains('USB 设备已断开') ||
        text.contains('未找到 USB 设备');
    final messenger = ScaffoldMessenger.of(context)..hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(userFacingDeviceError(text)),
        duration: const Duration(seconds: 8),
        action: reconnect
            ? SnackBarAction(
                label: '重新连接',
                onPressed: () {
                  if (!widget.app.isSyncing) widget.onSwitchDevice();
                },
              )
            : null,
      ),
    );
  }

  String _scanError(Object error) {
    if (error is FileSystemException) {
      final osError = error.osError;
      if (!Platform.isWindows && osError?.errorCode == 5) {
        return '系统返回读写错误（I/O）';
      }
      return osError?.message ?? error.message;
    }
    return userFacingDeviceError(error);
  }

  Future<void> _showScanIssues() => showDeviceDialog<void>(
    context: context,
    builder: (dialog) => UiDialog(
      icon: const Icon(Icons.folder_off_outlined),
      title: const Text('目录读取明细'),
      scrollable: true,
      content: SizedBox(
        width: 420,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final issue in _scanIssues.values)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(
                  issue.folder.relativePath.isEmpty
                      ? '设备根目录'
                      : issue.folder.relativePath,
                ),
                subtitle: Text(issue.details.join('\n')),
              ).forUi(context),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialog),
          child: const Text('关闭'),
        ),
      ],
    ),
  );

  Future<void> _addPlaylist() async {
    if (_records.isEmpty) {
      await _addFolder();
      return;
    }
    final choice = await showDeviceDialog<({DeviceFolder? folder})>(
      context: context,
      builder: (ctx) => UiDialog(
        icon: const Icon(Icons.playlist_add_rounded),
        title: const Text('添加歌单'),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final entry in _sortedRecords())
                  if (!entry.document.readOnly &&
                      _scannedFolders.contains(entry.folder.location))
                    ListTile(
                      leading: const Icon(Icons.folder_special_outlined),
                      title: Text(_folderName(entry.folder, entry.document)),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () => Navigator.pop(ctx, (folder: entry.folder)),
                    ).forUi(context),
                ListTile(
                  leading: const Icon(Icons.create_new_folder_outlined),
                  title: const Text('选择其他文件夹'),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => Navigator.pop(ctx, (folder: null)),
                ).forUi(context),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
        ],
      ),
    );
    if (!mounted || choice == null) return;
    await _addFolder(selectedFolder: choice.folder);
  }

  String _folderName(DeviceFolder folder, DeviceManifest doc) =>
      doc.data['name']?.toString() ??
      (folder.relativePath.isEmpty
          ? widget.name
          : folder.relativePath.split('/').last);

  Future<void> _addFolder({DeviceFolder? selectedFolder}) async {
    if (widget.app.isSyncing) return;
    final folder =
        selectedFolder ??
        await DeviceLibraryView.pickFolder(context, widget.root);
    if (!mounted || folder == null) return;
    if (_scanIssues.containsKey(folder.location)) {
      _notice('该文件夹未完整读取，请重新扫描后再添加');
      return;
    }

    try {
      final document = await widget.app.syncService.readManifest(
        folder.location,
      );
      if (!mounted) return;
      if (document.readOnly) throw StateError(document.readOnlyMessage);
      final current = document.data.isNotEmpty
          ? widget.app.syncService.targetFromManifest(folder.location, document)
          : SyncTarget(
              id: DateTime.now().microsecondsSinceEpoch.toString(),
              name:
                  folder.relativePath.split('/').lastOrNull?.isNotEmpty == true
                  ? folder.relativePath.split('/').last
                  : widget.name,
              targetPath: folder.location,
              format: DeviceTranscodeFormat.mp3_192,
            );
      final saved = await widget.editConfig(
        current,
        document,
        folder,
        addPlaylist: true,
      );
      if (!saved || !mounted) return;
      await _refreshFolder(folder);
    } catch (error) {
      _notice('$error');
    }
  }

  Future<void> _checkHealth(
    DeviceFolder folder,
    DeviceManifest document,
  ) async {
    if (widget.app.isSyncing || _disconnected) return;
    widget.app.setSyncChecking('health', '正在读取设备歌曲');
    final token = widget.app.syncCancelToken!;
    late final DeviceHealthReport report;
    try {
      await _stopScan();
      report = await widget.app.syncService.checkHealth(
        folder,
        document,
        token,
        widget.app.updateSyncProgress,
      );
    } catch (error) {
      if (mounted && !token.isCancelled) _notice(userFacingDeviceError(error));
      return;
    } finally {
      widget.app.clearSyncChecking();
    }
    if (!mounted || _disconnected) return;
    final repair = await showDeviceDialog<bool>(
      context: context,
      builder: (ctx) => UiDialog(
        icon: const Icon(Icons.health_and_safety_outlined),
        title: Text('已检查 ${report.checked} 首'),
        scrollable: true,
        content: SizedBox(
          width: 400,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.check_circle_outline_rounded),
                title: Text('检查通过 ${report.healthy} 首'),
              ).forUi(context),
              if (!report.decoded)
                const Text('部分歌曲无法逐帧解码，已按文件结构、可用时长和同步校验值检查。'),
              for (final issue in report.issues.entries)
                ExpansionTile(
                  title: Text('${issue.key} · ${issue.value.length} 首'),
                  children: [
                    for (final name in issue.value)
                      ListTile(dense: true, title: Text(name)).forUi(context),
                  ],
                ),
              if (report.canRepair) const Text('按当前歌单重新检查并补齐歌曲和信息，保留内容异常的原文件。'),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('关闭'),
          ),
          if (report.canRepair &&
              !document.readOnly &&
              folder.writeBlockReason == null)
            FilledButton.icon(
              onPressed: () => Navigator.pop(ctx, true),
              icon: const Icon(Icons.auto_fix_high_rounded),
              label: const Text('检查并修复'),
            ).forUi(context, primary: true),
        ],
      ),
    );
    if (repair == true && mounted)
      await _sync(folder, document, repair: report);
  }

  Future<void> _sync(
    DeviceFolder folder,
    DeviceManifest document, {
    DeviceHealthReport? repair,
    Set<String>? onlyTracks,
  }) async {
    if (widget.app.isSyncing ||
        folder.writeBlockReason != null ||
        _migrating ||
        _disconnected ||
        !_scannedFolders.contains(folder.location)) {
      return;
    }
    final target = widget.app.syncService.targetFromManifest(
      folder.location,
      document,
    );
    widget.app.setSyncChecking(
      target.id,
      _scanning ? '正在结束设备扫描' : '正在检查歌单和设备文件',
    );
    final token = widget.app.syncCancelToken!;
    Set<String>? retryTracks;
    var reconnectRequested = false;
    try {
      await _stopScan();
      token.throwIfCancelled();
      if (!mounted || _disconnected) return;
      widget.app.setSyncChecking(target.id, '正在检查歌单和设备文件');
      await folder.beginWrites();
      token.throwIfCancelled();
      var plan = await widget.app.syncService.buildPlan(
        repoRoot: widget.app.settings.repositoryDirectory,
        target: target,
        expectedManifest: document,
        repair: repair,
        allowAutomaticDeletion: repair == null && onlyTracks == null,
        storage: folder,
        cancelToken: token,
        onProgress: widget.app.updateSyncProgress,
      );
      if (onlyTracks != null) plan = plan.forTracks(onlyTracks);
      token.throwIfCancelled();
      if (!mounted) return;
      var playlistRecordsUpdated = false;
      if (plan.canFinishAtCheck(document)) {
        playlistRecordsUpdated = await widget.app.syncService
            .finishPlaylistCheck(plan, folder, cancelToken: token);
        if (!mounted) return;
        if (playlistRecordsUpdated) {
          final updated = await DeviceManifest.load(folder);
          if (!mounted) return;
          setState(
            () =>
                _records[folder.location] = (folder: folder, document: updated),
          );
        }
      }
      token.throwIfCancelled();
      widget.app.hideSyncCheckProgress();
      final confirmed = await showDeviceDialog<bool>(
        context: context,
        builder: (_) => DeviceSyncConfirmation(
          plan: plan,
          document: document,
          playlistRecordsUpdated: playlistRecordsUpdated,
        ),
      );
      if (confirmed != true || !mounted) return;
      var cleanup = false;
      if (plan.requiresDeletionConfirmation) {
        cleanup =
            await showDeviceDialog<bool>(
              context: context,
              builder: (ctx) => UiDialog(
                title: const Text('确认大批量清理'),
                content: Text(
                  '新增歌曲全部写入后，将清理 ${plan.orphanedTracks.length} 首设备上的歌曲。',
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(ctx, false),
                    child: const Text('保留旧歌并同步'),
                  ),
                  FilledButton(
                    onPressed: () => Navigator.pop(ctx, true),
                    child: const Text('同意清理'),
                  ).forUi(context, primary: true),
                ],
              ),
            ) ??
            false;
      }
      if (!mounted) return;
      token.throwIfCancelled();
      final result = await widget.app.runSingleSync(
        target: target,
        plan: plan,
        persistTarget: false,
        approveLargeDeletion: cleanup,
        storage: folder,
      );
      if (mounted && !_disconnected && !result.cancelled) {
        _refreshingAfterSync = true;
        widget.app.updateSyncProgress(
          const SyncProgress(stage: '正在刷新同步文件夹', completed: 0, total: 0),
        );
        await _refreshFolder(folder);
        widget.app.hideSyncCheckProgress();
      }
      if (!mounted) return;
      final counts = [
        '已传输 ${result.copiedCount} 首',
        '设备已有 ${result.skippedCount} 首',
        if (result.metadataPendingCount > 0)
          '信息待补 ${result.metadataPendingCount} 首',
        if (result.metadataUpdatedCount > 0)
          '补全信息 ${result.metadataUpdatedCount} 首',
        if (result.lyricsWrittenCount > 0)
          '已写入 LRC 歌词 ${result.lyricsWrittenCount} 首',
      ].join(' · ');
      if (!result.cancelled &&
          (result.failedTracks.isNotEmpty || plan.failedPlaylists.isNotEmpty)) {
        retryTracks = await showDeviceDialog<Set<String>>(
          context: context,
          builder: (_) => DeviceSyncFailureDialog(
            result: result,
            folderName: target.name,
            failedPlaylists: plan.failedPlaylists,
            allowRetry: !_disconnected,
            platformName: _platformName,
          ),
        );
      } else if (result.audioReplacements.isNotEmpty) {
        await showDeviceDialog<void>(
          context: context,
          builder: (dialogContext) => UiDialog(
            icon: Icon(
              result.cancelled
                  ? Icons.stop_circle_outlined
                  : Icons.task_alt_rounded,
            ),
            title: Text(result.cancelled ? '已停止同步' : '「${target.name}」同步完成'),
            scrollable: true,
            content: SizedBox(
              width: 400,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(counts),
                  SyncAudioReplacements(
                    replacements: result.audioReplacements,
                    platformName: _platformName,
                  ),
                ],
              ),
            ),
            actions: [
              ButtonM3E(
                onPressed: () => Navigator.pop(dialogContext),
                label: const Text('完成'),
              ).forUi(context),
            ],
          ),
        );
      } else {
        _notice('${result.cancelled ? '已停止同步' : '同步完成'} · $counts');
      }
    } catch (error) {
      if (!mounted) return;
      final reconnect =
          _disconnected ||
          isUsbTransportError(error) ||
          widget.app.interruptedFolders.any(
            (item) => item.folder.location == folder.location,
          );
      if (token.isCancelled && !reconnect) {
        _notice('已停止同步');
      } else {
        retryTracks = await showDeviceDialog<Set<String>>(
          context: context,
          builder: (dialogContext) => DeviceSyncFailureDialog(
            folderName: target.name,
            problem: syncErrorMessage(error),
            allowRetry: !reconnect,
            onReconnect: reconnect
                ? () {
                    reconnectRequested = true;
                    Navigator.pop(dialogContext);
                  }
                : null,
          ),
        );
      }
    } finally {
      _refreshingAfterSync = false;
      widget.app.clearSyncChecking();
    }
    if (!mounted) return;
    if (reconnectRequested) {
      widget.onSwitchDevice();
    } else if (!_disconnected && retryTracks != null) {
      if (retryTracks.isEmpty) await _refreshFolder(folder);
      if (!mounted) return;
      final current = _records[folder.location];
      if (current != null) {
        await _sync(
          current.folder,
          current.document,
          onlyTracks: retryTracks.isEmpty ? null : retryTracks,
        );
      }
    }
  }

  String _platformName(String id) =>
      widget.app.registry.byId(id)?.displayName ?? id;

  List<DeviceSyncSelection> _batchCandidates() => _sortedRecords()
      .where(
        (entry) =>
            !entry.document.readOnly &&
            entry.folder.writeBlockReason == null &&
            _scannedFolders.contains(entry.folder.location) &&
            widget.app.syncService
                .targetFromManifest(entry.folder.location, entry.document)
                .boundPlaylists
                .isNotEmpty,
      )
      .toList();

  Future<void> _resumeFolders(List<DeviceSyncSelection> previous) async {
    if (widget.app.isSyncing || _disconnected || _scanning) return;
    final available = _batchCandidates();
    final selected = <DeviceSyncSelection>[];
    for (final job in previous) {
      final matches = available
          .where(
            (current) =>
                current.folder.relativePath == job.folder.relativePath &&
                sameFolderRules(job.document, current.document),
          )
          .toList();
      if (matches.length != 1) {
        _notice('未找到匹配的同步文件夹，或歌单设置已变化。请重新选择设备并检查配置。');
        return;
      }
      selected.add(matches.single);
    }
    if (selected.isEmpty) return;
    if (identical(previous, widget.app.interruptedFolders))
      widget.app.interruptedFolders = [];
    try {
      final results = await widget.app.runDeviceBatch(selected);
      await _showBatchResult(results);
    } catch (error) {
      if (mounted) _notice(syncErrorMessage(error));
    }
  }

  Future<void> _chooseBatch() async {
    if (widget.app.isSyncing || _disconnected || _migrating) return;
    final candidates = _batchCandidates();
    final selected = {for (final entry in candidates) entry.folder.location};
    final confirmed = await showDeviceDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, update) => UiDialog(
          icon: const Icon(Icons.playlist_play_rounded),
          title: const Text('批量同步歌单'),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final entry in candidates)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: selected.contains(entry.folder.location),
                  title: Text(_folderName(entry.folder, entry.document)),
                  onChanged: (checked) => update(() {
                    if (checked == true) {
                      selected.add(entry.folder.location);
                    } else {
                      selected.remove(entry.folder.location);
                    }
                  }),
                ).forUi(context),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('取消'),
            ),
            ButtonM3E(
              onPressed: selected.isEmpty
                  ? null
                  : () => Navigator.pop(dialogContext, true),
              icon: const Icon(Icons.sync_rounded),
              label: Text('同步 ${selected.length} 个文件夹'),
            ).forUi(context),
          ],
        ),
      ),
    );
    if (confirmed != true || !mounted || _disconnected || widget.app.isSyncing)
      return;
    try {
      await _stopScan();
      if (!mounted || _disconnected || widget.app.isSyncing) return;
      final results = await widget.app.runDeviceBatch(
        candidates
            .where((entry) => selected.contains(entry.folder.location))
            .toList(),
      );
      await _showBatchResult(results);
    } catch (error) {
      _notice(syncErrorMessage(error));
    }
  }

  Future<void> _showBatchResult(List<DeviceSyncBatchItem> results) async {
    if (!mounted || results.isEmpty) return;
    final disconnected = _disconnected || widget.app.folderQueue.disconnected;
    final allCurrent = results.every(
      (item) =>
          item.state == FolderJobState.done &&
          item.result?.alreadyUpToDate == true,
    );
    final hasFailures = results.any(
      (item) => item.state == FolderJobState.failed,
    );
    final details = results
        .where(
          (item) =>
              item.state == FolderJobState.failed ||
              (item.result?.audioReplacements.isNotEmpty ?? false),
        )
        .toList();
    final summary = widget.app.lastSyncSummary ?? '批量同步已结束';
    if (!allCurrent && details.isEmpty && !disconnected) {
      _notice(summary);
      await _scan();
      return;
    }
    DeviceSyncSelection? retry;
    final reconnect = await showDeviceDialog<bool>(
      context: context,
      builder: (dialogContext) => UiDialog(
        icon: allCurrent
            ? const SyncCelebrationIcon()
            : Icon(
                hasFailures || disconnected
                    ? Icons.error_outline_rounded
                    : Icons.task_alt_rounded,
              ),
        title: Text(
          allCurrent
              ? syncedCelebrationTitle
              : hasFailures || disconnected
              ? '批量同步未完成'
              : '批量同步结果',
        ),
        scrollable: true,
        content: SizedBox(
          width: 400,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                allCurrent
                    ? '选中的 ${results.length} 个文件夹歌曲都齐了，1 首也不用补！'
                    : summary,
              ),
              if (disconnected) const Text('随身听已断开，重新连接后可继续未完成的任务。'),
              for (final item in details)
                ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  title: Text(
                    _folderName(item.selection.folder, item.selection.document),
                  ),
                  subtitle: Text(
                    [
                      if (item.error != null) item.error!,
                      if ((item.result?.failedCount ?? 0) > 0)
                        '${item.result!.failedCount} 首处理失败',
                      if ((item.plan?.failedPlaylists.length ?? 0) > 0)
                        '${item.plan!.failedPlaylists.length} 个在线歌单未读全',
                      if ((item.result?.audioReplacements.length ?? 0) > 0)
                        '已换音源 ${item.result!.audioReplacements.length} 首',
                    ].join(' · '),
                  ),
                  children: [
                    for (final failure
                        in item.plan?.failedPlaylists ?? const <String>[])
                      ListTile(
                        dense: true,
                        title: Text(syncErrorMessage(failure)),
                      ).forUi(context),
                    if (item.result case final result?) ...[
                      SyncFailedSongs(songs: result.failedTracks),
                      if (result.audioReplacements.isNotEmpty)
                        SyncAudioReplacements(
                          replacements: result.audioReplacements,
                          platformName: _platformName,
                        ),
                    ],
                    if (item.state == FolderJobState.failed && !disconnected)
                      Align(
                        alignment: AlignmentDirectional.centerEnd,
                        child: TextButton.icon(
                          onPressed: () {
                            retry = item.selection;
                            Navigator.pop(dialogContext);
                          },
                          icon: const Icon(Icons.refresh_rounded),
                          label: const Text('重试此文件夹'),
                        ),
                      ),
                  ],
                ),
            ],
          ),
        ),
        actions: [
          ButtonM3E(
            onPressed: () => Navigator.pop(dialogContext, disconnected),
            icon: Icon(disconnected ? Icons.usb_rounded : Icons.check_rounded),
            label: Text(
              disconnected
                  ? '重新连接'
                  : allCurrent
                  ? '太棒了'
                  : '完成',
            ),
          ).forUi(context),
        ],
      ),
    );
    if (!mounted) return;
    if (reconnect == true) {
      widget.onSwitchDevice();
    } else if (!disconnected) {
      await _scan();
      if (mounted && retry != null) await _resumeFolders([retry!]);
    }
  }

  Future<bool?> _confirmSyncRemoval({
    required String title,
    required String description,
  }) => showDeviceDialog<bool>(
    context: context,
    builder: (ctx) => UiDialog(
      icon: const Icon(Icons.delete_outline_rounded),
      title: Text(title),
      content: Text(description),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('取消'),
        ),
        FilledButton.tonal(
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('保留歌曲'),
        ).forUi(context),
        TextButton(
          style: TextButton.styleFrom(
            foregroundColor: Theme.of(ctx).colorScheme.error,
          ),
          onPressed: () => Navigator.pop(ctx, true),
          child: const Text('同时删除歌曲'),
        ),
      ],
    ),
  );

  Future<void> _removeFolderSync(
    DeviceFolder folder,
    DeviceManifest document,
  ) async {
    final deleteAudio = await _confirmSyncRemoval(
      title: '移除文件夹同步？',
      description: '将移除此文件夹的同步配置。你可以同时删除能确认归属的已同步歌曲，手动拷入的歌曲会保留。',
    );
    if (deleteAudio == null || !mounted) return;
    try {
      final deleted = await widget.app.syncService.removeFolderSync(
        folder,
        document,
        deleteAudio: deleteAudio,
      );
      if (!mounted) return;
      setState(() => _records.remove(folder.location));
      _notice(deleted > 0 ? '已移除同步，删除 $deleted 首歌曲' : '已移除同步配置');
      await _refreshFolder(folder);
    } on StateError catch (error) {
      _notice(error.message);
    } catch (error) {
      _notice('$error');
    }
  }

  List<DeviceAudio> _recordedAudio(
    DeviceFolder folder,
    DeviceManifest doc, {
    List<dynamic>? orderedIds,
  }) {
    final files = _audioByFolder[folder.location] ?? {};
    final tracks = doc.data['tracks'];
    if (tracks is! Map) return [];
    final result = <DeviceAudio>[];
    final seen = <String>{};
    for (final id in orderedIds ?? tracks.keys) {
      final record = tracks[id];
      if (record is! Map) continue;
      final audio = files[record['filename']];
      if (audio == null || (orderedIds == null && !seen.add(audio.name)))
        continue;
      result.add(audio.withRecord(id.toString(), record));
    }
    return result;
  }

  Future<void> _play(
    DeviceAudio file,
    List<DeviceAudio> queue, {
    String? playlistTitle,
  }) async {
    if (_disconnected) return;
    await widget.app.playerService.playDeviceAudio(
      file,
      queue,
      sourceLabel: playlistTitle == null
          ? widget.name
          : '${widget.name} · $playlistTitle',
    );
  }

  Widget _playlistTile(
    DeviceFolder folder,
    DeviceManifest doc,
    Map row, {
    required bool enabled,
  }) {
    final summary = PlaylistSummary.fromJson(Map<String, dynamic>.from(row));
    final orderedIds = row['track_ids'];
    final hasOrder = orderedIds is List;
    final audio = _recordedAudio(
      folder,
      doc,
      orderedIds: hasOrder ? orderedIds : null,
    );
    final incomplete = _scanIssues.containsKey(folder.location);
    final subtitle = incomplete
        ? audio.isEmpty
              ? '目录未完整读取 · 暂无法确认设备曲目'
              : '目录未完整读取 · 已找到 ${audio.length} 首'
        : hasOrder
        ? '设备已有 ${audio.length} / ${orderedIds.length} 首'
        : audio.isNotEmpty
        ? '文件夹已同步 ${audio.length} 首 · 待补歌单顺序'
        : AppUi.isMiuix(context)
        ? '暂无同步歌曲'
        : '设备上还没有同步歌曲';
    final adapter = widget.app.registry.byId(summary.platformId);
    final saved = widget.app.isPlaylistBookmarked(summary.uniqueKey);
    final bookmarkedSummary = widget.app.bookmarkedPlaylists
        .where((playlist) => playlist.uniqueKey == summary.uniqueKey)
        .firstOrNull;
    final visibleSummary = summary.coverUrl == null && bookmarkedSummary != null
        ? PlaylistSummary(
            platformId: summary.platformId,
            playlistId: summary.playlistId,
            title: summary.title,
            coverUrl: bookmarkedSummary.coverUrl,
            trackCount: summary.trackCount,
            creatorName: summary.creatorName,
            description: summary.description,
          )
        : summary;
    return ListTile(
      leading: CachedCoverImage(
        url: visibleSummary.coverUrl,
        width: 40,
        height: 40,
        borderRadius: 12,
        fallbackIcon: Icons.queue_music_rounded,
      ),
      title: Text(summary.title),
      subtitle: Text(subtitle),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButtonM3E(
            size: IconButtonM3ESize.xs,
            isSelected: saved,
            tooltip: saved ? '取消收藏' : '收藏在线歌单',
            icon: const Icon(Icons.bookmark_outline),
            selectedIcon: const Icon(Icons.bookmark_rounded),
            onPressed: () async {
              try {
                await widget.app.toggleBookmarkPlaylist(visibleSummary);
                if (mounted) setState(() {});
              } catch (error) {
                _notice('收藏保存失败 · $error');
              }
            },
          ).forUi(context),
          if (!doc.readOnly &&
              folder.writeBlockReason == null &&
              _scannedFolders.contains(folder.location))
            UiActionMenu<String>(
              tooltip: '歌单操作',
              enabled: enabled,
              onSelected: (_) =>
                  _removePlaylistBinding(folder, doc, summary.uniqueKey),
              items: const [
                (
                  action: 'delete',
                  icon: Icons.delete_outline_rounded,
                  label: '删除',
                ),
              ],
            ),
        ],
      ),
      onTap: () => showDeviceList(
        context: context,
        title: summary.title,
        icon: audio.isEmpty
            ? Icons.queue_music_rounded
            : Icons.library_music_rounded,
        content: (ctx, scroll) => SizedBox(
          width: math.min(460.0, MediaQuery.sizeOf(ctx).width - 40).toDouble(),
          height: scroll != null
              ? double.infinity
              : audio.isEmpty
              ? null
              : math
                    .min(
                      400.0,
                      math.max(150.0, MediaQuery.sizeOf(ctx).height * .4),
                    )
                    .toDouble(),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (audio.isEmpty)
                Text(
                  incomplete
                      ? '这个文件夹未完整读取，暂无法确认设备上的曲目。'
                      : hasOrder && orderedIds.isEmpty
                      ? '在线歌单在上次检查时没有曲目。可以查看在线歌单，或重新检查更新。'
                      : '这份歌单还没有可播放的设备曲目。点「检查并同步」查看需要传入的歌曲。',
                )
              else ...[
                if (!hasOrder)
                  const Padding(
                    padding: EdgeInsets.only(bottom: 8),
                    child: Text(
                      '旧清单没有保存歌单顺序。这里先显示同一文件夹里已同步的歌曲，检查并同步后可按歌单顺序播放。',
                    ),
                  ),
                Flexible(
                  child: ListView.builder(
                    padding: EdgeInsets.zero,
                    shrinkWrap: true,
                    controller: scroll,
                    itemCount: audio.length,
                    itemBuilder: (context, index) {
                      final file = audio[index];
                      void playFile() {
                        Navigator.pop(ctx);
                        unawaited(
                          _play(
                            file,
                            audio,
                            playlistTitle: hasOrder ? summary.title : null,
                          ),
                        );
                      }

                      return ListTile(
                        dense: true,
                        minVerticalPadding: 4,
                        leading: IconButtonM3E(
                          size: IconButtonM3ESize.xs,
                          tooltip: '播放 ${file.track.title}',
                          onPressed: playFile,
                          icon: const Icon(Icons.play_arrow_rounded),
                        ).forUi(context),
                        title: Text(
                          file.track.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: file.artist?.isNotEmpty == true
                            ? Text(
                                file.artist!,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              )
                            : null,
                        onTap: playFile,
                      ).forUi(context);
                    },
                  ),
                ),
              ],
            ],
          ),
        ),
        actions: (ctx) => [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('关闭'),
          ),
          if (adapter != null)
            TextButton(
              onPressed: () {
                Navigator.pop(ctx);
                Navigator.of(context).push(
                  ArtworkRoute(
                    context: context,
                    builder: (_) => PlaylistDetailPage(
                      appState: widget.app,
                      adapter: adapter,
                      initialSummary: summary,
                      playlistId: summary.playlistId,
                    ),
                  ),
                );
              },
              child: const Text('查看在线歌单'),
            ),
          if (!doc.readOnly &&
              folder.writeBlockReason == null &&
              !_disconnected &&
              !widget.app.isSyncing &&
              !_migrating &&
              _scannedFolders.contains(folder.location) &&
              (!hasOrder || audio.isEmpty))
            ButtonM3E(
              style: audio.isEmpty
                  ? ButtonM3EStyle.filled
                  : ButtonM3EStyle.tonal,
              icon: const Icon(Icons.sync_rounded),
              label: const Text('检查并同步'),
              onPressed: () {
                Navigator.pop(ctx);
                unawaited(_sync(folder, doc));
              },
            ).forUi(context),
          if (audio.isNotEmpty)
            ButtonM3E(
              icon: const Icon(Icons.play_arrow_rounded),
              label: Text(hasOrder ? '播放歌单' : '播放文件夹歌曲'),
              onPressed: () {
                Navigator.pop(ctx);
                unawaited(
                  _play(
                    audio.first,
                    audio,
                    playlistTitle: hasOrder ? summary.title : null,
                  ),
                );
              },
            ).forUi(context),
        ],
      ),
    ).forUi(context);
  }

  Future<void> _removePlaylistBinding(
    DeviceFolder folder,
    DeviceManifest document,
    String playlistKey,
  ) async {
    if (widget.app.isSyncing) return;
    final deleteUnreferencedAudio = await _confirmSyncRemoval(
      title: '移除同步歌单？',
      description: '将从此文件夹移除此同步歌单。你可以同时删除只属于它且能确认归属的歌曲，其他歌单共用的歌曲会保留。',
    );
    if (deleteUnreferencedAudio == null || !mounted) return;
    try {
      await widget.app.syncService.removePlaylistBinding(
        folder,
        document,
        playlistKey,
        deleteUnreferencedAudio: deleteUnreferencedAudio,
      );
      if (mounted) {
        _notice('已移除同步歌单');
        await _refreshFolder(folder);
      }
    } on StateError catch (error) {
      _notice(error.message);
    } catch (error) {
      _notice('$error');
    }
  }

  Widget _withDeviceRefresh(Widget child, bool busy) {
    if (!AppUi.isMiuix(context) || busy || _disconnected) return child;
    return Md3PolygonRefreshIndicator(
      onRefresh: () async {
        if (_scanTask != null || _scanning) return;
        _pullingTab = _tabs.index;
        try {
          await _scan();
        } finally {
          if (mounted) setState(() => _pullingTab = null);
        }
      },
      failed: () => _hasUnreadable || !_scanComplete,
      child: child,
    );
  }

  Widget _emptyDeviceList(Widget child) =>
      AppUi.isMiuix(context) ? refreshPlaceholder(child) : child;

  Widget _playlists(bool syncing) {
    final records = _records.values.toList();
    if (records.isEmpty && _scanning) return const _ScanSkeleton();
    if (records.isEmpty) {
      return _emptyDeviceList(
        Center(
          child: Text(
            _scanning
                ? '正在查找歌单…'
                : _hasUnreadable
                ? '扫描范围未能完整读取'
                : !_scanComplete
                ? '扫描尚未完成'
                : widget.root.writeBlockReason != null
                ? '设备上没有同步歌单'
                : '还没有同步歌单，点右下角添加',
          ),
        ),
      );
    }
    return ListView.builder(
      key: const PageStorageKey('device-playlists'),
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 88),
      itemCount: records.length,
      itemBuilder: (context, index) {
        final entry = records[index];
        final folder = entry.folder;
        final doc = entry.document;
        final rows = doc.data['playlists'];
        final scheme = Theme.of(context).colorScheme;
        final enabled = !syncing && !_disconnected;
        final canChange =
            !doc.readOnly &&
            folder.writeBlockReason == null &&
            _scannedFolders.contains(folder.location);
        return _ScanArrival(
          key: ValueKey(folder.location),
          firstAppearance: () => _shown.add('folder:${folder.location}'),
          index: index,
          child: Card.filled(
            margin: const EdgeInsets.symmetric(vertical: 5),
            color: AppUi.isMiuix(context) ? null : scheme.surfaceContainerLow,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(26),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Material(
                  color: AppUi.isMiuix(context)
                      ? Colors.transparent
                      : scheme.secondaryContainer.withValues(alpha: .63),
                  child: ListTile(
                    leading: _tonalIcon(context, Icons.folder_special_rounded),
                    title: Text(
                      _folderName(folder, doc),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    subtitle: doc.readOnly
                        ? Text(doc.readOnlyMessage)
                        : doc.recovered
                        ? const Text('已恢复部分记录')
                        : Text('${rows is List ? rows.length : 0} 个歌单'),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (canChange)
                          IconButtonM3E(
                            variant: IconButtonM3EVariant.tonal,
                            size: IconButtonM3ESize.sm,
                            tooltip: '检查并同步',
                            onPressed:
                                enabled &&
                                    _scannedFolders.contains(folder.location)
                                ? () => _sync(folder, doc)
                                : null,
                            icon: const Icon(Icons.sync_rounded),
                          ).forUi(context),
                        UiActionMenu<String>(
                          tooltip: '文件夹设置',
                          enabled: enabled,
                          separateLast: canChange,
                          onSelected: (action) async {
                            if (widget.app.isSyncing) return;
                            if (action == 'health') {
                              await _checkHealth(folder, doc);
                            } else if (action == 'edit') {
                              final saved = await widget.editConfig(
                                widget.app.syncService.targetFromManifest(
                                  folder.location,
                                  doc,
                                ),
                                doc,
                                folder,
                                addPlaylist: false,
                              );
                              if (saved && mounted)
                                await _refreshFolder(folder);
                            } else if (action == 'path') {
                              if (Platform.isAndroid && folder.isUsb) {
                                await DeviceLibraryView.showDeviceLocation(
                                  context,
                                  folder,
                                );
                              } else if (!await folder.openInFileManager()) {
                                _notice(
                                  folder.isUsb
                                      ? 'USB 直连目录无法交给系统文件管理器打开'
                                      : '无法打开该文件夹，请检查授权',
                                );
                              }
                            } else if (action == 'delete') {
                              await _removeFolderSync(folder, doc);
                            }
                          },
                          items: [
                            (
                              action: 'health',
                              icon: Icons.health_and_safety_outlined,
                              label: '完整检查歌曲',
                            ),
                            if (canChange)
                              (
                                action: 'edit',
                                icon: Icons.tune_rounded,
                                label: '编辑同步设置',
                              ),
                            (
                              action: 'path',
                              icon: Icons.folder_open_rounded,
                              label: '查看文件夹位置',
                            ),
                            if (canChange)
                              (
                                action: 'delete',
                                icon: Icons.delete_outline_rounded,
                                label: '删除',
                              ),
                          ],
                        ),
                      ],
                    ),
                  ).forUi(context),
                ),
                if (rows is List)
                  for (final row in rows.whereType<Map>())
                    if (row['platformId'] is String &&
                        row['playlistId'] != null)
                      _ScanArrival(
                        key: ValueKey(
                          '${row['platformId']}:${row['playlistId']}',
                        ),
                        firstAppearance: () => _shown.add(
                          'playlist:${folder.location}:${row['platformId']}:${row['playlistId']}',
                        ),
                        index: index,
                        child: _playlistTile(
                          folder,
                          doc,
                          row,
                          enabled: enabled,
                        ),
                      ),
              ],
            ),
          ).forUi(context),
        );
      },
    );
  }

  Widget _music() {
    final files = _audioByFolder.values
        .expand((folder) => folder.values)
        .where(
          (file) => _query.isEmpty || file.name.toLowerCase().contains(_query),
        )
        .toList();
    return Column(
      children: [
        Padding(
          padding: AppUi.isMiuix(context)
              ? const EdgeInsets.fromLTRB(16, 10, 16, 12)
              : const EdgeInsets.all(12),
          child: TextField(
            decoration: const InputDecoration(
              prefixIcon: Icon(Icons.search),
              labelText: '搜索设备音乐',
            ),
            onChanged: (value) =>
                setState(() => _query = value.trim().toLowerCase()),
          ).forUi(context),
        ),
        Expanded(
          child: AnimatedSwitcher(
            duration: MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : const Duration(milliseconds: 180),
            child: files.isEmpty
                ? _scanning
                      ? const _ScanSkeleton()
                      : _emptyDeviceList(
                          const Center(child: Text('当前范围没有匹配的音乐')),
                        )
                : ListView.builder(
                    key: const PageStorageKey('device-music'),
                    padding: const EdgeInsets.only(bottom: 88),
                    itemCount: files.length,
                    itemBuilder: (context, i) {
                      final file = files[i];
                      return _ScanArrival(
                        key: ValueKey(file.track.uniqueKey),
                        firstAppearance: () =>
                            _shown.add('audio:${file.track.uniqueKey}'),
                        index: i,
                        child: ListTile(
                          leading: CachedCoverImage(
                            url: file.track.coverUrl,
                            width: 42,
                            height: 42,
                            borderRadius: 10,
                            fallbackIcon: Icons.music_note_outlined,
                          ),
                          title: Text(
                            file.track.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          onTap: () => _play(file, files),
                        ).forUi(context),
                      );
                    },
                  ),
          ),
        ),
      ],
    );
  }

  Widget _tonalIcon(BuildContext context, IconData icon) {
    if (AppUi.isMiuix(context)) return miuixIcon(Icon(icon), size: 24);
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.primaryContainer,
      borderRadius: BorderRadius.circular(14),
      child: SizedBox.square(
        dimension: 40,
        child: Icon(icon, size: 22, color: colors.onPrimaryContainer),
      ),
    );
  }

  Widget _scanStatus(BuildContext context) {
    var playlists = 0;
    for (final location in _scannedFolders) {
      final rows = _records[location]?.document.data['playlists'];
      if (rows is List) playlists += rows.length;
    }
    final stage = _stoppingScan
        ? '正在停止扫描'
        : _scanning
        ? '正在扫描设备'
        : '扫描已停止';
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(Icons.manage_search_rounded, size: 18),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '$stage · 已找到 $playlists 个歌单 · 已扫描 ${_scannedFolders.length} 个文件夹',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            ],
          ),
          if (_scanning) ...[
            const SizedBox(height: 6),
            const LinearProgressIndicator(minHeight: 4).forUi(context),
          ],
        ],
      ),
    );
  }

  Widget _syncStatus(BuildContext context, SyncProgress progress) {
    final checking = progress.phase == SyncProgressPhase.checking;
    final stopping = widget.app.syncCancelToken?.isCancelled == true;
    final theme = Theme.of(context);
    final itemProgress = progress.itemProgress;
    final total = progress.total;
    final completed = total > 0 ? progress.completed.clamp(0, total) : 0;
    final figures = theme.textTheme.labelMedium?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    String rate(double bytes) {
      if (stopping || bytes <= 0) return '—';
      return bytes >= 1024 * 1024
          ? '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB/s'
          : '${(bytes / 1024).toStringAsFixed(1)} KB/s';
    }

    return Padding(
      key: const ValueKey('sync-status'),
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: Material(
        color: theme.colorScheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(22),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 12, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  _tonalIcon(
                    context,
                    checking ? Icons.manage_search_rounded : Icons.sync_rounded,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      stopping ? '正在停止同步' : progress.stage,
                      style: theme.textTheme.titleSmall,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  Tooltip(
                    message: checking ? '停止检查' : '停止同步',
                    child: ButtonM3E(
                      style: ButtonM3EStyle.tonal,
                      onPressed: stopping || _refreshingAfterSync
                          ? null
                          : widget.app.cancelActiveSync,
                      icon: const Icon(Icons.stop_rounded),
                      label: const Text('停止'),
                    ).forUi(context),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      stopping
                          ? '等待当前设备操作结束'
                          : progress.currentItem.isEmpty
                          ? ' '
                          : progress.currentItem,
                      style: theme.textTheme.bodySmall,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (total > 0) ...[
                    const SizedBox(width: 8),
                    Text('$completed / $total', style: figures),
                  ],
                ],
              ),
              const SizedBox(height: 8),
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: LinearProgressIndicator(
                  minHeight: 5,
                  value: stopping || total == 0 ? null : completed / total,
                ).forUi(context),
              ),
              if (!checking) ...[
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '下载 ${rate(progress.downloadBytesPerSecond)}',
                        style: figures,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    Expanded(
                      child: Text(
                        '写入 ${rate(progress.transferBytesPerSecond)}',
                        style: figures,
                        textAlign: TextAlign.end,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
                Text(
                  stopping
                      ? ' '
                      : [
                          if (itemProgress != null)
                            '当前歌曲 ${(itemProgress.clamp(0.0, 1.0) * 100).round()}%',
                          if (progress.availableBytes case final bytes?)
                            '可用 ${formatBytes(bytes)}',
                          if (progress.etaSeconds case final seconds?)
                            seconds < 60
                                ? '约 $seconds 秒'
                                : '约 ${(seconds / 60).ceil()} 分钟',
                          ' ',
                        ].join('  ').trimRight(),
                  style: figures,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.app,
    builder: (context, _) {
      final checking = widget.app.isSyncing || _migrating;
      return Material(
        type: MaterialType.transparency,
        child: Column(
          children: [
            if (AppUi.isMiuix(context))
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 12, 12),
                child: Row(
                  children: [
                    Expanded(
                      child: mx.MiuixText(
                        widget.name,
                        fontWeight: FontWeight.w600,
                        fontSize: 24,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    Tooltip(
                      message: '切换设备',
                      child: mx.MiuixIconButton(
                        onPressed: checking ? null : widget.onSwitchDevice,
                        child: mx.MiuixIcon(vector: mx.MiuixIcons.os4.replace),
                      ),
                    ),
                    Tooltip(
                      message: '随身听同步使用说明',
                      child: mx.MiuixIconButton(
                        onPressed: widget.onHelp,
                        child: mx.MiuixIcon(vector: mx.MiuixIcons.os4.help),
                      ),
                    ),
                  ],
                ),
              )
            else
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.surfaceContainer,
                    borderRadius: BorderRadius.circular(25),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(8),
                    child: Row(
                      children: [
                        _tonalIcon(context, Icons.sd_storage_rounded),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            widget.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                        ),
                        Tooltip(
                          message: '切换设备',
                          child: ButtonM3E(
                            style: ButtonM3EStyle.tonal,
                            icon: const Icon(Icons.swap_horiz_rounded),
                            label: const Text('切换设备'),
                            onPressed: checking ? null : widget.onSwitchDevice,
                          ).forUi(context),
                        ),
                        IconButtonM3E(
                          size: IconButtonM3ESize.sm,
                          tooltip: '随身听同步使用说明',
                          icon: const Icon(Icons.help_outline_rounded),
                          onPressed: widget.onHelp,
                        ).forUi(context),
                      ],
                    ),
                  ),
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 12, 5),
              child: Row(
                children: [
                  Expanded(
                    child: ListenableBuilder(
                      listenable: _tabs,
                      builder: (_, _) => Md3PillSwitcher<int>(
                        compact: true,
                        expanded: true,
                        segments: const [
                          Md3PillSegment(
                            value: 0,
                            label: '歌单',
                            icon: Icons.queue_music_rounded,
                          ),
                          Md3PillSegment(
                            value: 1,
                            label: '设备音乐',
                            icon: Icons.library_music_rounded,
                          ),
                        ],
                        selected: _tabs.index,
                        onChanged: _tabs.animateTo,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  if (widget.app.folderQueue.items.isNotEmpty)
                    IconButton(
                      tooltip: '同步任务',
                      icon: const Icon(Icons.list_alt_rounded),
                      onPressed: () => showFolderQueue(
                        context,
                        widget.app.folderQueue,
                        (job) => _resumeFolders([job]),
                      ),
                    ).forUi(context),
                  if (_batchCandidates().length > 1 && !checking)
                    ListenableBuilder(
                      listenable: _tabs,
                      builder: (_, _) => _tabs.index == 0
                          ? IconButtonM3E(
                              size: IconButtonM3ESize.sm,
                              tooltip: '批量同步歌单',
                              icon: const Icon(Icons.playlist_play_rounded),
                              onPressed: checking || _disconnected
                                  ? null
                                  : _chooseBatch,
                            ).forUi(context)
                          : const SizedBox.shrink(),
                    ),
                  IconButtonM3E(
                    size: IconButtonM3ESize.sm,
                    isSelected: _scanning,
                    tooltip: _stoppingScan
                        ? '正在停止扫描'
                        : _scanning
                        ? '停止扫描'
                        : '重新扫描',
                    icon: Icon(
                      _scanning
                          ? Icons.stop_circle_outlined
                          : Icons.refresh_rounded,
                    ),
                    onPressed: checking || _disconnected || _stoppingScan
                        ? null
                        : _scanning
                        ? () => unawaited(_stopScan())
                        : () => unawaited(_scan()),
                  ).forUi(context),
                ],
              ),
            ),
            if (widget.app.interruptedFolders.isNotEmpty)
              ListTile(
                leading: const Icon(Icons.usb_off_rounded),
                title: Text('${widget.app.interruptedFolders.length} 个任务等待恢复'),
                subtitle: Text(
                  _disconnected ? '重新连接后可继续，已写入的歌曲会重新核对' : '继续前将核对文件夹和歌单设置',
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: '结束任务',
                      onPressed: () =>
                          setState(() => widget.app.interruptedFolders = []),
                      icon: const Icon(Icons.close_rounded),
                    ).forUi(context),
                    FilledButton(
                      onPressed: checking || _scanning
                          ? null
                          : _disconnected
                          ? widget.onSwitchDevice
                          : () => _resumeFolders(widget.app.interruptedFolders),
                      child: Text(_disconnected ? '重新连接' : '继续'),
                    ).forUi(context, primary: true),
                  ],
                ),
              ).forUi(context)
            else if (_disconnected)
              ListTile(
                leading: Icon(Icons.usb_off),
                title: Text('设备已断开，可以切换设备'),
              ).forUi(context),
            if (!_disconnected && widget.root.writeBlockReason != null)
              ListTile(
                leading: const Icon(Icons.lock_outline_rounded),
                title: const Text('设备只读'),
                subtitle: Text(widget.root.writeBlockReason!),
              ).forUi(context),
            if (!_disconnected &&
                (!checking || _scanning) &&
                !_scanComplete &&
                _pullingTab != _tabs.index)
              _scanStatus(context),
            if (_hasUnreadable && !_disconnected)
              ListTile(
                leading: const Icon(Icons.folder_off_outlined),
                title: Text('${_scanIssues.length} 个文件夹未完整读取'),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: _showScanIssues,
              ).forUi(context)
            else if (widget.root.isSaf)
              Padding(
                padding: const EdgeInsets.all(8),
                child: const Text('显示系统已授权范围内的歌单和音乐'),
              ),
            ValueListenableBuilder<SyncProgress?>(
              valueListenable: widget.app.syncProgressListenable,
              builder: (context, progress, _) => AnimatedSwitcher(
                duration: MediaQuery.disableAnimationsOf(context)
                    ? Duration.zero
                    : const Duration(milliseconds: 220),
                child: progress == null
                    ? const SizedBox.shrink(key: ValueKey('idle'))
                    : _syncStatus(context, progress),
              ),
            ),
            Expanded(
              child: Stack(
                children: [
                  Positioned.fill(
                    child: TabBarView(
                      controller: _tabs,
                      children: [
                        _withDeviceRefresh(
                          AnimatedSwitcher(
                            duration: MediaQuery.disableAnimationsOf(context)
                                ? Duration.zero
                                : const Duration(milliseconds: 180),
                            child: _playlists(checking),
                          ),
                          checking,
                        ),
                        _withDeviceRefresh(_music(), checking),
                      ],
                    ),
                  ),
                  if (!checking &&
                      !_disconnected &&
                      widget.root.writeBlockReason == null)
                    Positioned(
                      right: 18,
                      bottom: 16,
                      child: AppUi.isMiuix(context)
                          ? ListenableBuilder(
                              listenable: _tabs,
                              builder: (context, _) => _tabs.index != 0
                                  ? const SizedBox.shrink()
                                  : mx.MiuixButton(
                                      colors:
                                          mx.MiuixButtonDefaults.buttonColorsPrimary(
                                            context,
                                          ),
                                      minHeight: 46,
                                      cornerRadius: 24,
                                      onPressed: _addPlaylist,
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          mx.MiuixIcon(
                                            vector: mx.MiuixIcons.os4.add,
                                            size: 20,
                                          ),
                                          const SizedBox(width: 8),
                                          const Text('添加歌单'),
                                        ],
                                      ),
                                    ),
                            )
                          : ExtendedFabM3E(
                              icon: const Icon(Icons.playlist_add_rounded),
                              label: const Text('添加歌单'),
                              onPressed: _addPlaylist,
                            ),
                    ),
                ],
              ),
            ),
          ],
        ),
      );
    },
  );
}

class _ScanSkeleton extends StatelessWidget {
  const _ScanSkeleton();
  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.surfaceContainerHighest;
    return ExcludeSemantics(
      child: ListView.builder(
        itemCount: 4,
        physics: const NeverScrollableScrollPhysics(),
        itemBuilder: (context, index) => ListTile(
          leading: Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(12),
            ),
          ),
          title: FractionallySizedBox(
            alignment: Alignment.centerLeft,
            widthFactor: index.isEven ? .5 : .68,
            child: Divider(height: 24, thickness: 10, color: color),
          ),
          subtitle: FractionallySizedBox(
            alignment: Alignment.centerLeft,
            widthFactor: .3,
            child: Divider(height: 20, thickness: 6, color: color),
          ),
        ).forUi(context),
      ),
    );
  }
}

class _ScanArrival extends StatefulWidget {
  const _ScanArrival({
    super.key,
    required this.firstAppearance,
    required this.index,
    required this.child,
  });
  final bool Function() firstAppearance;
  final int index;
  final Widget child;

  @override
  State<_ScanArrival> createState() => _ScanArrivalState();
}

class _ScanArrivalState extends State<_ScanArrival> {
  late final bool _first = widget.firstAppearance();

  @override
  Widget build(BuildContext context) {
    if (!_first || MediaQuery.disableAnimationsOf(context)) return widget.child;
    final delay = (widget.index % 6) * .07;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: const Duration(milliseconds: 285),
      curve: Interval(delay, 1, curve: Curves.easeOutCubic),
      child: widget.child,
      builder: (context, value, child) => Opacity(
        opacity: value,
        child: Transform.translate(
          offset: Offset(0, 8 * (1 - value)),
          child: child,
        ),
      ),
    );
  }
}

class _DeviceFolderPicker extends StatefulWidget {
  const _DeviceFolderPicker({
    required this.root,
    this.allowCreate = true,
    this.locationOnly = false,
  });
  final DeviceFolder root;
  final bool allowCreate;
  final bool locationOnly;

  @override
  State<_DeviceFolderPicker> createState() => _DeviceFolderPickerState();
}

class _DeviceFolderPickerState extends State<_DeviceFolderPicker> {
  late final _stack = [widget.root];
  late Future<List<DeviceEntry>> _entries = _stack.last.list();

  void _refreshEntries() {
    _entries = _stack.last.list();
  }

  Future<void> _up() async {
    if (_stack.length > 1) {
      setState(() {
        _stack.removeLast();
        _refreshEntries();
      });
    } else if (!widget.allowCreate && !_stack.last.remote) {
      final parent = Directory(_stack.last.location).parent.path;
      try {
        final folder = await DeviceFolder.openLocal(parent);
        if (mounted) {
          setState(() {
            _stack[0] = folder;
            _refreshEntries();
          });
        }
      } on FileSystemException catch (error) {
        if (mounted)
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text('$error')));
      }
    }
  }

  Future<void> _create() async {
    String folderName = '';
    final name = await showDeviceDialog<String>(
      context: context,
      builder: (ctx) => UiDialog(
        title: const Text('新建文件夹'),
        content: TextField(
          onChanged: (value) => folderName = value,
          autofocus: true,
          decoration: const InputDecoration(labelText: '文件夹名称'),
        ).forUi(context),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, folderName.trim()),
            child: const Text('新建'),
          ).forUi(context, primary: true),
        ],
      ),
    );
    if (!mounted || name == null || name.isEmpty) return;
    try {
      final folder = await _stack.last.createFolder(name);
      if (mounted) {
        setState(() {
          _stack.add(folder);
          _refreshEntries();
        });
      }
    } catch (error) {
      if (mounted)
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$error')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final folder = _stack.last;
    final media = MediaQuery.of(context);
    final availableHeight =
        media.size.height -
        media.viewInsets.vertical -
        media.viewPadding.vertical;
    final listHeight = math
        .max(120.0, math.min(300.0, availableHeight * .34))
        .toDouble();
    return UiDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      constraints: BoxConstraints(maxHeight: availableHeight * .88),
      scrollable: !AppUi.isMiuix(context),
      icon: const Icon(Icons.folder_open_rounded),
      title: Text(
        !widget.allowCreate
            ? folder.location
            : folder.relativePath.isEmpty
            ? '选择同步文件夹'
            : folder.relativePath,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      content: SizedBox(
        width: math.min(420.0, media.size.width - 32).toDouble(),
        height: AppUi.isMiuix(context) ? null : listHeight,
        child: FutureBuilder(
          future: _entries,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return Center(
                child: Text(
                  '无法读取此文件夹\n${userFacingDeviceError(snapshot.error!)}',
                  textAlign: TextAlign.center,
                ),
              );
            }
            if (!snapshot.hasData)
              return const Center(child: UiLoadingIndicator());
            final folders =
                snapshot.data!
                    .where(
                      (entry) =>
                          entry.directory &&
                          !isSystemStorageDirectory(entry.name),
                    )
                    .toList()
                  ..sort((a, b) => a.name.compareTo(b.name));
            return ListView(
              shrinkWrap: AppUi.isMiuix(context),
              children: [
                if (_stack.length > 1 ||
                    (!widget.allowCreate &&
                        !folder.remote &&
                        Directory(folder.location).parent.path !=
                            folder.location))
                  ListTile(
                    dense: true,
                    minVerticalPadding: 6,
                    leading: const Icon(Icons.arrow_upward),
                    title: const Text('上一级'),
                    onTap: _up,
                  ).forUi(context),
                for (final entry in folders)
                  ListTile(
                    dense: true,
                    minVerticalPadding: 6,
                    leading: const Icon(Icons.folder_outlined),
                    title: Text(entry.name),
                    onTap: () => setState(() {
                      _stack.add(entry.folder);
                      _refreshEntries();
                    }),
                  ).forUi(context),
              ],
            );
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        if (widget.locationOnly)
          FilledButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('关闭'),
          ).forUi(context, primary: true)
        else if (widget.allowCreate)
          TextButton(onPressed: _create, child: const Text('新建文件夹')),
        if (!widget.locationOnly)
          FilledButton(
            onPressed: () => Navigator.pop(context, folder),
            child: const Text('使用此文件夹'),
          ).forUi(context, primary: true),
      ],
    );
  }
}
