import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:m3e_collection/m3e_collection.dart';
import 'package:path/path.dart' as p;

import '../../core/services/device_storage.dart';
import '../../core/services/platform_storage_service.dart';
import '../../core/utils/file_utils.dart';
import 'adaptive_controls.dart';
import 'ui_dialog.dart';

class AndroidDirectoryBrowserDialog extends StatefulWidget {
  const AndroidDirectoryBrowserDialog({super.key, this.initialPath});

  final String? initialPath;

  @override
  State<AndroidDirectoryBrowserDialog> createState() =>
      _AndroidDirectoryBrowserDialogState();
}

class _AndroidDirectoryBrowserDialogState
    extends State<AndroidDirectoryBrowserDialog> {
  static const _audioExts = {
    '.mp3',
    '.flac',
    '.m4a',
    '.aac',
    '.ogg',
    '.opus',
    '.wav',
  };

  bool _hasPerm = true;
  bool _loading = true;
  bool _authorizingUsb = false;
  String _currentPath = '/storage/emulated/0';
  List<({String label, String path, bool isExternal})> _roots = [];
  List<UsbOtgDevice> _usbDevices = [];
  final Map<String, UsbOtgPartition> _usbPartitions = {};
  List<({String name, String path})> _subdirs = [];
  int _audioCount = 0;
  bool _hasSyncManifest = false;
  String? _error;
  UsbOtgDevice? _lastFailedUsbDevice;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    final perm = await PlatformStorageService.hasStoragePermission();
    final volumes = await PlatformStorageService.listExternalVolumes();
    final usbDevices = await PlatformStorageService.listUsbOtgDevices();

    final roots = <({String label, String path, bool isExternal})>[
      (label: '内置存储', path: '/storage/emulated/0', isExternal: false),
    ];
    final seenPaths = <String>{'/storage/emulated/0'};

    for (final v in volumes) {
      final vp = v.path;
      if (vp != null && vp.isNotEmpty && seenPaths.add(vp)) {
        roots.add((
          label: v.description.isNotEmpty ? v.description : p.basename(vp),
          path: vp,
          isExternal: true,
        ));
      }
    }

    try {
      final storageRoot = Directory('/storage');
      if (await storageRoot.exists()) {
        await for (final entity in storageRoot.list()) {
          if (entity is Directory) {
            final name = p.basename(entity.path);
            if (name == 'emulated' || name == 'self' || name.startsWith('.')) {
              continue;
            }
            if (seenPaths.add(entity.path)) {
              roots.add((
                label: '外接存储 ($name)',
                path: entity.path,
                isExternal: true,
              ));
            }
          }
        }
      }
    } catch (_) {}

    var start = widget.initialPath;
    if (start == null ||
        start.isEmpty ||
        PlatformStorageService.isSafUri(start) ||
        (!PlatformStorageService.isUsbUri(start) &&
            !await Directory(start).exists())) {
      start = roots.first.path;
    }

    if (!mounted) return;
    setState(() {
      _hasPerm = perm;
      _roots = roots;
      _usbDevices = usbDevices;
      _currentPath = start!;
    });
    await _loadDir(start);
  }

  Future<void> _openUsbDevice(UsbOtgDevice dev) async {
    setState(() {
      _loading = true;
      _authorizingUsb = !dev.hasPermission;
      _error = null;
      _lastFailedUsbDevice = null;
    });
    try {
      final granted =
          dev.hasPermission ||
          await PlatformStorageService.requestUsbOtgPermission(
            dev.vendorId,
            dev.productId,
            instance: dev.instance,
          );
      if (!mounted) return;
      setState(() => _authorizingUsb = false);

      if (!granted) {
        _lastFailedUsbDevice = dev;
        throw StateError('未获得 USB 访问权限（可能弹窗超时、被拦截或点击了拒绝）');
      }
      final partitions = await PlatformStorageService.openUsbOtgPartitions(
        dev.vendorId,
        dev.productId,
        instance: dev.instance,
      );
      if (partitions.isEmpty) {
        _lastFailedUsbDevice = dev;
        throw StateError('未识别到 FAT32 分区（设备可能为空卡槽或非 FAT32 格式）');
      }
      for (final part in partitions) {
        _usbPartitions[part.uri] = part;
      }
      var targetPartition = partitions.first;
      if (partitions.length > 1 && mounted) {
        final chosen = await showUiDialog<UsbOtgPartition>(
          context: context,
          builder: (ctx) => UiDialog(
            title: const Text('选择 USB 分区'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final part in partitions)
                  ListTile(
                    leading: const Icon(Icons.usb_rounded),
                    title: Text(part.label),
                    subtitle: Text(
                      '可用 ${formatBytes(part.freeSpace)} / 共 ${formatBytes(part.capacity)}',
                    ),
                    onTap: () => Navigator.of(ctx).pop(part),
                  ).forUi(context),
              ],
            ),
          ),
        );
        if (chosen == null) {
          if (mounted) setState(() => _loading = false);
          return;
        }
        targetPartition = chosen;
      }
      // Refresh device permission badge
      final refreshed = await PlatformStorageService.listUsbOtgDevices();
      if (mounted) {
        setState(() => _usbDevices = refreshed);
      }
      await _loadDir(targetPartition.uri);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _authorizingUsb = false;
        _subdirs = [];
        _audioCount = 0;
        _hasSyncManifest = false;
        _error = userFacingDeviceError(e);
        _loading = false;
      });
    }
  }

  Future<void> _loadDir(String path) async {
    setState(() {
      _loading = true;
      _error = null;
      _lastFailedUsbDevice = null;
      _currentPath = path;
    });
    try {
      if (PlatformStorageService.isUsbUri(path)) {
        final info = await PlatformStorageService.usbInspectDirectory(path);
        final base = path.endsWith('/') ? path : '$path/';
        if (!mounted) return;
        setState(() {
          _subdirs = [
            for (final n in info.dirs)
              if (!isSystemStorageDirectory(n)) (name: n, path: '$base$n'),
          ];
          _audioCount = info.audioCount;
          _hasSyncManifest = info.hasManifest;
          _loading = false;
        });
        return;
      }

      final dir = Directory(path);
      if (!await dir.exists()) {
        throw StateError('目录不存在或未挂载：$path');
      }
      final list = <Directory>[];
      var audioCnt = 0;
      var hasManifest = false;
      await for (final entity in dir.list(followLinks: false)) {
        final name = p.basename(entity.path);
        if (entity is Directory) {
          if (name.startsWith('.') || isSystemStorageDirectory(name)) continue;
          list.add(entity);
        } else if (entity is File) {
          if (name == '.music-sync.json') {
            hasManifest = true;
          } else if (_audioExts.contains(p.extension(name).toLowerCase())) {
            audioCnt++;
          }
        }
      }
      list.sort(
        (a, b) => p
            .basename(a.path)
            .toLowerCase()
            .compareTo(p.basename(b.path).toLowerCase()),
      );
      if (!mounted) return;
      setState(() {
        _subdirs = [
          for (final d in list) (name: p.basename(d.path), path: d.path),
        ];
        _audioCount = audioCnt;
        _hasSyncManifest = hasManifest;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _subdirs = [];
        _audioCount = 0;
        _hasSyncManifest = false;
        _error = userFacingDeviceError(e);
        _loading = false;
      });
    }
  }

  bool get _canGoUp {
    if (PlatformStorageService.isUsbUri(_currentPath)) {
      final afterScheme = _currentPath.substring('usb://'.length);
      final slashIdx = afterScheme.indexOf('/');
      if (slashIdx < 0) return false;
      final sub = afterScheme.substring(slashIdx + 1);
      return sub.split('/').where((e) => e.isNotEmpty).isNotEmpty;
    }
    return _roots.every((r) => r.path != _currentPath) &&
        p.dirname(_currentPath) != _currentPath;
  }

  void _goUp() {
    if (PlatformStorageService.isUsbUri(_currentPath)) {
      final trimmed = _currentPath.endsWith('/')
          ? _currentPath.substring(0, _currentPath.length - 1)
          : _currentPath;
      final lastSlash = trimmed.lastIndexOf('/');
      if (lastSlash > 'usb://'.length) {
        final parent = trimmed.substring(0, lastSlash);
        final afterScheme = parent.substring('usb://'.length);
        _loadDir(afterScheme.contains('/') ? parent : '$parent/');
      }
      return;
    }
    _loadDir(p.dirname(_currentPath));
  }

  Future<void> _fallbackToSaf() async {
    final uri = await PlatformStorageService.pickSafDirectory(
      preferDocumentsUi: true,
    );
    if (uri != null && uri.isNotEmpty && mounted) {
      Navigator.of(context).pop(uri);
    }
  }

  Future<void> _createFolder() async {
    final ctrl = TextEditingController();
    final name = await showUiDialog<String>(
      context: context,
      builder: (ctx) => UiDialog(
        title: const Text('新建文件夹'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: '文件夹名称',
            hintText: '例如：MP3音乐',
          ),
        ).forUi(context),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(ctrl.text.trim()),
            child: const Text('创建'),
          ).forUi(context, primary: true),
        ],
      ),
    );
    if (name == null || name.isEmpty) return;
    try {
      if (PlatformStorageService.isUsbUri(_currentPath)) {
        final createdPath = await PlatformStorageService.usbCreateDirectory(
          _currentPath,
          name,
        );
        await _loadDir(createdPath);
      } else {
        final created = await Directory(p.join(_currentPath, name)).create();
        await _loadDir(created.path);
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('创建失败：${userFacingDeviceError(e)}')),
      );
    }
  }

  UsbOtgPartition? _currentUsbPartition() {
    if (!PlatformStorageService.isUsbUri(_currentPath)) return null;
    for (final entry in _usbPartitions.entries) {
      if (_currentPath.startsWith(entry.key)) return entry.value;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final media = MediaQuery.of(context);
    final isUsb = PlatformStorageService.isUsbUri(_currentPath);
    final usbPart = _currentUsbPartition();
    final availableHeight =
        media.size.height -
        media.viewInsets.vertical -
        media.viewPadding.vertical;
    final browserHeight = math
        .min(460.0, availableHeight * .46)
        .clamp(160.0, 460.0)
        .toDouble();
    final browserWidth = math.min(480.0, media.size.width - 32).toDouble();

    return UiDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      constraints: BoxConstraints(maxHeight: availableHeight * .88),
      title: Row(
        children: [
          Icon(Icons.folder_copy_rounded, size: 20, color: scheme.primary),
          const SizedBox(width: 8),
          const Expanded(
            child: Text(
              '选择目录',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 18),
            ),
          ),
          IconButtonM3E(
            size: IconButtonM3ESize.xs,
            onPressed: _init,
            tooltip: '刷新设备',
            icon: const Icon(Icons.refresh_rounded),
          ).forUi(context),
          IconButtonM3E(
            size: IconButtonM3ESize.xs,
            onPressed: _createFolder,
            tooltip: '新建文件夹',
            icon: const Icon(Icons.create_new_folder_outlined),
          ).forUi(context),
          IconButtonM3E(
            size: IconButtonM3ESize.xs,
            onPressed: _fallbackToSaf,
            tooltip: '改用系统 SAF（备用）',
            icon: const Icon(Icons.sd_card_outlined),
          ).forUi(context),
        ],
      ),
      content: SizedBox(
        width: browserWidth,
        height: browserHeight,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!_hasPerm && !isUsb)
              Container(
                margin: const EdgeInsets.only(bottom: 10),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: scheme.errorContainer.withValues(alpha: 0.6),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.lock_outline_rounded,
                      size: 18,
                      color: scheme.error,
                    ),
                    const SizedBox(width: 8),
                    const Expanded(
                      child: Text(
                        '需授予「所有文件访问权限」才能直接读写本地目录',
                        style: TextStyle(fontSize: 12),
                      ),
                    ),
                    TextButton(
                      onPressed: () async {
                        final ok =
                            await PlatformStorageService.requestStoragePermission();
                        if (!mounted) return;
                        setState(() => _hasPerm = ok);
                        await _init();
                      },
                      child: const Text('去授权'),
                    ),
                  ],
                ),
              ),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final r in _roots) ...[
                    ChoiceChip(
                      avatar: Icon(
                        r.isExternal
                            ? Icons.sd_card_rounded
                            : Icons.phone_android_rounded,
                        size: 16,
                      ),
                      label: Text(r.label),
                      selected:
                          !isUsb &&
                          (_currentPath == r.path ||
                              _currentPath.startsWith('${r.path}/')),
                      onSelected: (_) => _loadDir(r.path),
                    ).forUi(context),
                    const SizedBox(width: 8),
                  ],
                  for (final dev in _usbDevices) ...[
                    ChoiceChip(
                      avatar: Icon(
                        dev.hasPermission
                            ? Icons.usb_rounded
                            : Icons.lock_open_rounded,
                        size: 16,
                      ),
                      label: Text(
                        dev.hasPermission
                            ? 'USB：${dev.productName}'
                            : '授权 USB：${dev.productName}',
                      ),
                      selected: _currentPath.startsWith(
                        'usb://${dev.vendorId}:${dev.productId}:',
                      ),
                      onSelected: (_) => _openUsbDevice(dev),
                    ).forUi(context),
                    const SizedBox(width: 8),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHighest.withValues(alpha: 0.6),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      if (_canGoUp)
                        IconButtonM3E(
                          size: IconButtonM3ESize.xs,
                          onPressed: _goUp,
                          icon: const Icon(
                            Icons.arrow_upward_rounded,
                            size: 18,
                          ),
                          tooltip: '上一级',
                        ).forUi(context),
                      Expanded(
                        child: Text(
                          _currentPath,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (!_loading && _error == null) ...[
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        if (_hasSyncManifest)
                          _metaBadge(
                            scheme,
                            '已含同步配置',
                            scheme.primaryContainer,
                            scheme.onPrimaryContainer,
                          ),
                        if (_audioCount > 0)
                          _metaBadge(
                            scheme,
                            '$_audioCount 首音频',
                            scheme.secondaryContainer,
                            scheme.onSecondaryContainer,
                          ),
                        if (usbPart != null && usbPart.capacity > 0)
                          _metaBadge(
                            scheme,
                            '可用 ${formatBytes(usbPart.freeSpace)}',
                            scheme.surfaceContainerHigh,
                            scheme.onSurfaceVariant,
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 8),
            if (_roots.length <= 1 && _usbDevices.isEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  '未检测到外接盘：插上 MP3 后请点右上角刷新；若系统抢先弹出「文件管理」，可取消后点上方「授权 USB」。',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: scheme.onSurfaceVariant,
                    height: 1.35,
                  ),
                ),
              ),
            Expanded(
              child: _loading
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const UiLoadingIndicator(size: 44, expressive: true),
                          if (_authorizingUsb) ...[
                            const SizedBox(height: 12),
                            const Text(
                              '正在请求 USB 权限，请在系统弹窗点「允许」…',
                              style: TextStyle(fontSize: 12.5),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              '（若 15 秒未弹窗将自动超时返回，可重试或改用 SAF）',
                              style: TextStyle(
                                fontSize: 11.5,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ],
                      ),
                    )
                  : _error != null
                  ? Center(
                      child: SingleChildScrollView(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.usb_off_rounded,
                              size: 36,
                              color: scheme.error,
                            ),
                            const SizedBox(height: 8),
                            Text(
                              _error!,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 12.5,
                                color: scheme.error,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              '排查建议：\n1. 在手机「设置 → 其他设置」确认 OTG 连接已开启\n2. 拔掉 MP3 重插一次再点重试',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 11.5,
                                color: scheme.onSurfaceVariant,
                                height: 1.4,
                              ),
                            ),
                            const SizedBox(height: 12),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              alignment: WrapAlignment.center,
                              children: [
                                if (_lastFailedUsbDevice != null)
                                  FilledButton.tonalIcon(
                                    onPressed: () =>
                                        _openUsbDevice(_lastFailedUsbDevice!),
                                    icon: const Icon(
                                      Icons.refresh_rounded,
                                      size: 18,
                                    ),
                                    label: const Text('重新授权 USB'),
                                  ).forUi(context)
                                else if (isUsb)
                                  FilledButton.tonalIcon(
                                    onPressed: () => _loadDir(_currentPath),
                                    icon: const Icon(
                                      Icons.refresh_rounded,
                                      size: 18,
                                    ),
                                    label: const Text('重试连接'),
                                  ).forUi(context),
                                OutlinedButton.icon(
                                  onPressed: _fallbackToSaf,
                                  icon: const Icon(
                                    Icons.sd_card_outlined,
                                    size: 18,
                                  ),
                                  label: const Text('改用系统 SAF'),
                                ).forUi(context),
                              ],
                            ),
                          ],
                        ),
                      ),
                    )
                  : _subdirs.isEmpty
                  ? Center(
                      child: Text(
                        '该目录下没有子文件夹\n可直接点击下方「选择此目录」或右上角新建',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    )
                  : ListView.builder(
                      itemCount: _subdirs.length,
                      itemBuilder: (_, i) {
                        final d = _subdirs[i];
                        return ListTile(
                          dense: true,
                          leading: Icon(
                            Icons.folder_rounded,
                            color: scheme.primary,
                          ),
                          title: Text(
                            d.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: const Icon(
                            Icons.chevron_right_rounded,
                            size: 18,
                          ),
                          onTap: () => _loadDir(d.path),
                        ).forUi(context);
                      },
                    ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton.icon(
          onPressed: _error == null && !_loading
              ? () => Navigator.of(context).pop(_currentPath)
              : null,
          icon: const Icon(Icons.check_rounded, size: 18),
          label: const Text('选择此目录'),
        ).forUi(context, primary: true),
      ],
    );
  }

  Widget _metaBadge(ColorScheme scheme, String label, Color bg, Color fg) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: fg),
      ),
    );
  }
}
