import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import 'platform_storage_service.dart';

const _systemStorageDirectories = {
  r'$recycle.bin',
  'recycler',
  'recycled',
  'system volume information',
  'lost.dir',
  '.trash',
  '.trashes',
  '.spotlight-v100',
  '.fseventsd',
};

bool isSystemStorageDirectory(String name) {
  final normalized = name.trim().toLowerCase();
  return _systemStorageDirectories.contains(normalized) ||
      RegExp(r'^found\.\d{3}$').hasMatch(normalized);
}

bool isUsbTransportError(Object error) {
  final message = error.toString().toLowerCase();
  return message.contains('max_recovery_attempts') ||
      message.contains('pipeexception');
}

String userFacingDeviceError(Object error) {
  if (isUsbTransportError(error)) {
    return 'USB 通信中断。请检查随身听、OTG 转接线和供电，再重新打开设备重试。';
  }
  final message = error.toString();
  if (message.contains('USB 设备已断开') || message.contains('未找到 USB 设备')) {
    return '随身听已断开，请重新连接后打开。';
  }
  return message;
}

class DeviceEntry {
  const DeviceEntry(this.name, this.directory, this.size, this.folder);
  final String name;
  final bool directory;
  final int size;
  final DeviceFolder folder;
}

/// The current mount or document-tree grant. No device identity is persisted.
class DeviceFolder {
  const DeviceFolder(
    this.location, {
    this.relativePath = '',
    this.mountRoot,
    this.mountStamp,
  });
  final String location;
  final String relativePath;
  final String? mountRoot;
  final String? mountStamp;

  static Future<DeviceFolder> openLocal(String path) async {
    final resolved = await Directory(path).resolveSymbolicLinks();
    return DeviceFolder(
      resolved,
      mountRoot: resolved,
      mountStamp: await _localStamp(resolved),
    );
  }

  static Future<String?> _localStamp(String path) async {
    if (!Platform.isLinux) return null;
    final result = await Process.run('stat', ['-c', '%d:%i', '--', path]);
    return result.exitCode == 0 ? result.stdout.toString().trim() : null;
  }

  DeviceFolder _child(String path, String name) => DeviceFolder(
    path,
    relativePath: relativePath.isEmpty ? name : '$relativePath/$name',
    mountRoot: mountRoot,
    mountStamp: mountStamp,
  );

  Future<void> _checkMount() async {
    if (mountStamp != null && await _localStamp(mountRoot!) != mountStamp) {
      throw StateError('随身听已断开或挂载位置已变化，请重新打开');
    }
  }

  bool get isUsb => PlatformStorageService.isUsbUri(location);
  bool get isSaf => PlatformStorageService.isSafUri(location);
  bool get remote => isUsb || isSaf;

  static bool validName(String name) =>
      name.isNotEmpty &&
      name != '.' &&
      name != '..' &&
      !name.contains(RegExp(r'[/\\\x00]')) &&
      !RegExp(r'^[a-zA-Z]:').hasMatch(name) &&
      (!Platform.isWindows || !RegExp(r'[:*?"<>|]|[. ]$').hasMatch(name));

  String filePath(String name) {
    if (!validName(name)) throw FormatException('无效的文件名', name);
    if (!remote) _checkLocalPath();
    return p.join(location, name);
  }

  void _checkLocalPath() {
    final actual = Directory(location).resolveSymbolicLinksSync();
    if (!p.equals(p.normalize(actual), p.normalize(p.absolute(location)))) {
      throw StateError('设备目录指向其他位置，请重新选择随身听');
    }
  }

  Future<List<DeviceEntry>> list() => entries().toList();

  Stream<DeviceEntry> entries() async* {
    if (remote) {
      final rows = await PlatformStorageService.deviceCall<List<dynamic>>(
        'deviceList',
        {'folder': location},
      );
      if (rows == null) throw StateError('无法读取设备目录');
      for (final row in rows.whereType<Map>()) {
        final name = row['name']?.toString() ?? '';
        if (!validName(name)) continue;
        final directory = row['directory'] == true;
        final child = directory
            ? _child(
                isUsb
                    ? '${location.replaceFirst(RegExp(r'/$'), '')}/$name'
                    : row['location'] as String,
                name,
              )
            : this;
        yield DeviceEntry(
          name,
          directory,
          (row['size'] as num?)?.toInt() ?? 0,
          child,
        );
      }
    } else {
      _checkLocalPath();
      final pendingFiles = <File>[];
      Future<List<DeviceEntry>> statFiles(List<File> files) => Future.wait(
        files.map((file) async {
          final name = p.basename(file.path);
          return DeviceEntry(name, false, await file.length(), this);
        }),
      );
      await for (final entry in Directory(location).list(followLinks: false)) {
        final name = p.basename(entry.path);
        if (!validName(name) || entry is Link) continue;
        if (entry is Directory) {
          yield DeviceEntry(name, true, 0, _child(entry.path, name));
        } else if (entry is File) {
          pendingFiles.add(entry);
          if (pendingFiles.length >= 32) {
            final batch = await statFiles(pendingFiles);
            for (final item in batch) {
              yield item;
            }
            pendingFiles.clear();
          }
        }
      }
      if (pendingFiles.isNotEmpty) {
        final batch = await statFiles(pendingFiles);
        for (final item in batch) {
          yield item;
        }
      }
    }
  }

  Future<Uint8List?> readRange(String name, int offset, int count) async {
    if (!validName(name) || offset < 0 || count < 0 || count > 1024 * 1024) {
      throw const FormatException('无效的文件读取范围');
    }
    if (remote) {
      return PlatformStorageService.deviceCall<Uint8List>('deviceReadRange', {
        'folder': location,
        'name': name,
        'offset': offset,
        'count': count,
      });
    }
    final path = filePath(name);
    if (await FileSystemEntity.type(path, followLinks: false) !=
        FileSystemEntityType.file)
      return null;
    final file = await File(path).open();
    try {
      await file.setPosition(offset);
      return await file.read(count);
    } finally {
      await file.close();
    }
  }

  Stream<List<int>> readStream(
    String name,
    int size, {
    int offset = 0,
    bool forPlayback = false,
  }) async* {
    for (var position = offset; position < size;) {
      // Send the first audio bytes sooner and keep USB playback reads short
      // enough to share the connection with a concurrent sync.
      final limit = forPlayback
          ? (position == offset ? 64 : 256) * 1024
          : 1024 * 1024;
      final count = (size - position).clamp(0, limit);
      final chunk = await readRange(name, position, count);
      if (chunk == null || chunk.isEmpty) throw StateError('设备文件读取中断');
      yield chunk;
      position += chunk.length;
    }
  }

  Future<Uint8List?> readBytes(String name) async {
    final first = await readRange(name, 0, 1024 * 1024);
    if (first == null || first.length < 1024 * 1024) return first;
    final builder = BytesBuilder(copy: false)..add(first);
    while (builder.length <= 32 * 1024 * 1024) {
      final next = await readRange(name, builder.length, 1024 * 1024);
      if (next == null) throw StateError('清单读取中断');
      builder.add(next);
      if (next.length < 1024 * 1024) return builder.takeBytes();
    }
    throw StateError('清单超过 32 MB，无法安全读取');
  }

  Future<int?> size(String name) async {
    if (!validName(name)) throw const FormatException('无效文件名');
    if (remote) {
      return PlatformStorageService.deviceCall<int>('deviceStat', {
        'folder': location,
        'name': name,
      });
    }
    final path = filePath(name);
    return await FileSystemEntity.type(path, followLinks: false) ==
            FileSystemEntityType.file
        ? File(path).length()
        : null;
  }

  Future<void> put(
    String name,
    File source, {
    bool replace = false,
    int? expectedSize,
    String? expectedSha256,
    void Function(int)? onBytesWritten,
  }) async {
    if (!validName(name)) throw const FormatException('无效文件名');
    await _checkMount();
    // Remote providers already perform the existence check in their native
    // write operation. Avoid a second directory round trip for every file.
    if (!replace && !remote && await size(name) != null) {
      throw StateError('文件已存在：$name');
    }
    if (remote) {
      final method = isUsb ? 'usbWriteFile' : 'safWriteFile';
      final ok = await PlatformStorageService.writeDeviceFile(method, {
        (isUsb ? 'usbUri' : 'treeUri'): location,
        'fileName': name,
        'localPath': source.path,
        'replace': replace,
        if (expectedSize != null) 'expectedSize': expectedSize,
        if (expectedSha256 != null) 'expectedSha256': expectedSha256,
      }, onBytesWritten);
      if (ok != true) throw StateError('写入失败：$name');
    } else {
      final path = filePath(name);
      if (await FileSystemEntity.type(path, followLinks: false) ==
          FileSystemEntityType.link) {
        throw StateError('无法写入链接：$name');
      }
      if (onBytesWritten == null) {
        await source.copy(path);
      } else {
        final sink = File(path).openWrite();
        var bytes = 0;
        try {
          await sink.addStream(
            source.openRead().map((chunk) {
              bytes += chunk.length;
              onBytesWritten(bytes);
              return chunk;
            }),
          );
        } finally {
          await sink.close();
        }
      }
    }
  }

  Future<bool> rename(String from, String to, {bool replace = false}) async {
    if (!validName(from) || !validName(to)) return false;
    await _checkMount();
    if (remote) {
      return await PlatformStorageService.deviceCall<bool>('deviceRename', {
            'folder': location,
            'name': from,
            'destination': to,
          }) ??
          false;
    }
    final source = filePath(from);
    final target = filePath(to);
    if (await FileSystemEntity.type(source, followLinks: false) !=
        FileSystemEntityType.file)
      return false;
    final existing = await FileSystemEntity.type(target, followLinks: false);
    if (existing != FileSystemEntityType.notFound &&
        (!replace || existing != FileSystemEntityType.file))
      return false;
    await File(source).rename(target);
    return true;
  }

  Future<bool> delete(String name) async {
    if (!validName(name)) return false;
    await _checkMount();
    if (isUsb) return PlatformStorageService.usbDelete(location, name);
    if (isSaf) return PlatformStorageService.safDelete(location, name);
    final path = filePath(name);
    if (await FileSystemEntity.type(path, followLinks: false) !=
        FileSystemEntityType.file)
      return false;
    await File(path).delete();
    return true;
  }

  Future<DeviceFolder> createFolder(String name) async {
    if (!validName(name)) throw const FormatException('无效文件夹名称');
    await _checkMount();
    final String child;
    if (remote) {
      child =
          await PlatformStorageService.deviceCall<String>(
            'deviceCreateFolder',
            {'folder': location, 'name': name},
          ) ??
          (throw StateError('无法创建文件夹'));
    } else {
      child = filePath(name);
      if (await FileSystemEntity.type(child, followLinks: false) !=
          FileSystemEntityType.notFound) {
        throw StateError('文件夹已存在');
      }
      await Directory(child).create();
    }
    return _child(child, name);
  }

  Future<bool> connected() async {
    if (!remote) {
      return await Directory(location).exists() &&
          (mountStamp == null || await _localStamp(mountRoot!) == mountStamp);
    }
    return await PlatformStorageService.deviceCall<bool>('deviceConnected', {
          'folder': location,
        }) ??
        false;
  }

  Future<bool> openInFileManager() async {
    if (Platform.isAndroid && isSaf) {
      return await PlatformStorageService.deviceCall<bool>('openSafLocation', {
            'treeUri': location,
          }) ??
          false;
    }
    if (remote) return false;
    try {
      if (Platform.isLinux) {
        await Process.start('xdg-open', [
          location,
        ], mode: ProcessStartMode.detached);
        return true;
      }
      if (Platform.isWindows) {
        await Process.start('explorer', [
          location,
        ], mode: ProcessStartMode.detached);
        return true;
      }
      if (Platform.isMacOS) {
        await Process.start('open', [
          location,
        ], mode: ProcessStartMode.detached);
        return true;
      }
    } catch (_) {}
    return false;
  }

  Future<void> beginWrites() async {
    if (remote) {
      await PlatformStorageService.deviceCall<bool>('deviceBeginWrites', {
        'folder': location,
      });
    }
  }

  Future<int?> freeSpace() async {
    if (remote) {
      return PlatformStorageService.deviceCall<int>('deviceFreeSpace', {
        'folder': location,
      });
    }
    if (Platform.isWindows) {
      final drive = p.windows.rootPrefix(location);
      if (!RegExp(r'^[A-Za-z]:[\\/]?$').hasMatch(drive)) return null;
      final result = await Process.run('powershell.exe', [
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        '[System.IO.DriveInfo]::new("${drive.substring(0, 2)}").AvailableFreeSpace',
      ]);
      return result.exitCode == 0
          ? int.tryParse(result.stdout.toString().trim())
          : null;
    }
    if (Platform.isLinux) {
      final result = await Process.run('df', ['-Pk', '--', location]);
      final lines = result.stdout.toString().trim().split('\n');
      if (result.exitCode == 0 && lines.length > 1) {
        final columns = lines.last.trim().split(RegExp(r'\s+'));
        if (columns.length > 3) return (int.tryParse(columns[3]) ?? 0) * 1024;
      }
    }
    return null;
  }
}
