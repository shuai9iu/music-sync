import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../../core/services/platform_storage_service.dart';

class AndroidDirectoryBrowserDialog extends StatefulWidget {
  const AndroidDirectoryBrowserDialog({super.key, this.initialPath});

  final String? initialPath;

  @override
  State<AndroidDirectoryBrowserDialog> createState() =>
      _AndroidDirectoryBrowserDialogState();
}

class _AndroidDirectoryBrowserDialogState
    extends State<AndroidDirectoryBrowserDialog> {
  bool _hasPerm = true;
  bool _loading = true;
  String _currentPath = '/storage/emulated/0';
  List<({String label, String path, bool isExternal})> _roots = [];
  List<UsbOtgDevice> _usbDevices = [];
  List<({String name, String path})> _subdirs = [];
  String? _error;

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
      _error = null;
    });
    try {
      final granted = dev.hasPermission ||
          await PlatformStorageService.requestUsbOtgPermission(
            dev.vendorId,
            dev.productId,
          );
      if (!granted) {
        throw StateError('未获得 USB 设备访问权限，请在系统弹窗中点击确定');
      }
      final partitions = await PlatformStorageService.openUsbOtgPartitions(
        dev.vendorId,
        dev.productId,
      );
      if (partitions.isEmpty) {
        throw StateError('未识别到 FAT32 分区（设备可能为空卡槽或非 FAT32 格式）');
      }
      var targetPartition = partitions.first;
      if (partitions.length > 1 && mounted) {
        final chosen = await showDialog<UsbOtgPartition>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('选择 USB 分区'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final part in partitions)
                  ListTile(
                    leading: const Icon(Icons.usb_rounded),
                    title: Text(part.label),
                    subtitle: Text(part.uri),
                    onTap: () => Navigator.of(ctx).pop(part),
                  ),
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
      await _loadDir(targetPartition.uri);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _subdirs = [];
        _error = e.toString();
        _loading = false;
      });
    }
  }

  Future<void> _loadDir(String path) async {
    setState(() {
      _loading = true;
      _error = null;
      _currentPath = path;
    });
    try {
      if (PlatformStorageService.isUsbUri(path)) {
        final names = await PlatformStorageService.usbListDirectories(path);
        final base = path.endsWith('/') ? path : '$path/';
        if (!mounted) return;
        setState(() {
          _subdirs = [
            for (final n in names) (name: n, path: '$base$n'),
          ];
          _loading = false;
        });
        return;
      }

      final dir = Directory(path);
      if (!await dir.exists()) {
        throw StateError('目录不存在或未挂载：$path');
      }
      final list = <Directory>[];
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is Directory) {
          final name = p.basename(entity.path);
          if (name.startsWith('.')) continue;
          list.add(entity);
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
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _subdirs = [];
        _error = e.toString();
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

  Future<void> _createFolder() async {
    final ctrl = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('新建文件夹'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: '文件夹名称',
            hintText: '例如：MP3音乐',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(ctrl.text.trim()),
            child: const Text('创建'),
          ),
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
        SnackBar(content: Text('创建失败：$e')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isUsb = PlatformStorageService.isUsbUri(_currentPath);

    return AlertDialog(
      title: Row(
        children: [
          const Icon(Icons.folder_copy_rounded, size: 22),
          const SizedBox(width: 8),
          const Expanded(child: Text('内置目录浏览器')),
          IconButton(
            onPressed: _init,
            tooltip: '刷新设备',
            icon: const Icon(Icons.refresh_rounded),
          ),
          IconButton(
            onPressed: _createFolder,
            tooltip: '新建文件夹',
            icon: const Icon(Icons.create_new_folder_outlined),
          ),
        ],
      ),
      content: SizedBox(
        width: 460,
        height: 450,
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
                    Icon(Icons.lock_outline_rounded,
                        size: 18, color: scheme.error),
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
                      selected: !isUsb &&
                          (_currentPath == r.path ||
                              _currentPath.startsWith('${r.path}/')),
                      onSelected: (_) => _loadDir(r.path),
                    ),
                    const SizedBox(width: 8),
                  ],
                  for (final dev in _usbDevices) ...[
                    ChoiceChip(
                      avatar: const Icon(Icons.usb_rounded, size: 16),
                      label: Text('USB 直连：${dev.productName}'),
                      selected: _currentPath.startsWith(
                        'usb://${dev.vendorId}:${dev.productId}:',
                      ),
                      onSelected: (_) => _openUsbDevice(dev),
                    ),
                    const SizedBox(width: 8),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHighest.withValues(alpha: 0.6),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                children: [
                  if (_canGoUp)
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      onPressed: _goUp,
                      icon: const Icon(Icons.arrow_upward_rounded, size: 18),
                      tooltip: '上一级',
                    ),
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
            ),
            const SizedBox(height: 8),
            if (_roots.length <= 1 && _usbDevices.isEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  '提示：插上外接 MP3 后可点右上角刷新；支持通过 USB 直连（FAT32）或标准存储卷直接读写。',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: scheme.onSurfaceVariant,
                    height: 1.35,
                  ),
                ),
              ),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : _error != null
                      ? Center(
                          child: Text(
                            '无法读取该目录：\n$_error',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 12.5,
                              color: scheme.error,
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
                                  leading: Icon(Icons.folder_rounded,
                                      color: scheme.primary),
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
                                );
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
          onPressed: () => Navigator.of(context).pop(_currentPath),
          icon: const Icon(Icons.check_rounded, size: 18),
          label: const Text('选择此目录'),
        ),
      ],
    );
  }
}
