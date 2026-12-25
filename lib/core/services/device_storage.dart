import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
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
      message.contains('pipeexception') ||
      message.contains('随身听 usb 传输中断');
}

Future<bool> deviceUnavailable(DeviceFolder folder, Object error) async {
  if (isUsbTransportError(error)) return true;
  try {
    return !await folder.connected().timeout(const Duration(seconds: 2));
  } catch (_) {
    return false;
  }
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

class DeviceVerificationException implements Exception {
  const DeviceVerificationException(this.filename);

  final String filename;

  @override
  String toString() => '随身听读回校验失败（$filename）。请检查设备连接和存储后重试。';
}

class DeviceEntry {
  const DeviceEntry(
    this.name,
    this.directory,
    this.size,
    this.folder, {
    this.modifiedMs,
  });
  final int? modifiedMs;
  final String name;
  final bool directory;
  final int size;
  final DeviceFolder folder;
}

class DeviceFileReadException implements Exception {
  const DeviceFileReadException(this.name, this.cause);

  final String name;
  final FileSystemException cause;

  @override
  String toString() => cause.toString();
}

/// Directory enumeration and verification yield between reads. Limit the
/// playback burst so a long seek cannot starve a pending scan.
class DeviceReadQueue {
  final _normal = <Completer<void>>[];
  final _urgent = <Completer<void>>[];
  bool _busy = false;
  int _burst = 0;

  Future<T> run<T>(Future<T> Function() action, {bool playback = false}) async {
    if (_busy) {
      final gate = Completer<void>();
      (playback ? _urgent : _normal).add(gate);
      await gate.future;
    }
    _busy = true;
    try {
      return await action();
    } finally {
      if (_urgent.isNotEmpty && (_normal.isEmpty || _burst < 4)) {
        _burst++;
        _urgent.removeAt(0).complete();
      } else if (_normal.isNotEmpty) {
        _burst = 0;
        _normal.removeAt(0).complete();
      } else {
        _busy = false;
        _burst = 0;
      }
    }
  }
}

class _MountStampCell {
  _MountStampCell(this.value);

  String? value;
  bool changed = false;

  bool takeChanged() {
    final result = changed;
    changed = false;
    return result;
  }
}

/// The current mount or document-tree grant. No device identity is persisted.
class DeviceFolder {
  const DeviceFolder(
    this.location, {
    this.relativePath = '',
    this.mountRoot,
    String? mountStamp,
    this.writeBlockReason,
    _MountStampCell? stampCell,
  }) : _initialMountStamp = mountStamp,
       _stampCell = stampCell;

  final String location;
  final String relativePath;
  final String? mountRoot;
  final String? _initialMountStamp;
  final _MountStampCell? _stampCell;
  final String? writeBlockReason;
  static final _remoteReads = DeviceReadQueue();
  static final Map<String, DeviceReadQueue> _localIoLocks = {};
  DeviceReadQueue get _io {
    final key = p.normalize(p.absolute(mountRoot ?? location));
    return _localIoLocks.putIfAbsent(key, DeviceReadQueue.new);
  }

  String? get mountStamp => _stampCell?.value ?? _initialMountStamp;

  static Future<DeviceFolder> openLocal(String path) async {
    final resolved = await Directory(path).resolveSymbolicLinks();
    final stamp = await _localStamp(resolved);
    return DeviceFolder(
      resolved,
      mountRoot: resolved,
      mountStamp: stamp,
      stampCell: _MountStampCell(stamp),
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
    writeBlockReason: writeBlockReason,
    stampCell: _stampCell,
  );

  bool consumeMountChange() => _stampCell?.takeChanged() ?? false;

  Future<bool> _revalidateMount(String? expected) async {
    final current = await _localStamp(mountRoot ?? location);
    if (current == null) return false;
    if (!await Directory(location).exists()) return false;
    if (expected != null && current != expected) {
      _stampCell?.value = current;
      _stampCell?.changed = true;
    }
    return true;
  }

  Future<void> _checkMount() async {
    final expected = mountStamp;
    if (expected == null) return;
    final current = await _localStamp(mountRoot!);
    if (current == expected) return;
    // A FUSE mount can be recreated at the same path with a new device/inode.
    // Revalidate the path before treating that as a real disconnect.
    if (!await _revalidateMount(expected)) {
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
    final String actual;
    final String root;
    try {
      actual = Directory(location).resolveSymbolicLinksSync();
      root = Directory(mountRoot ?? location).resolveSymbolicLinksSync();
    } on FileSystemException {
      throw StateError('设备目录不存在或已断开，请重新选择随身听');
    }
    final normalizedActual = p.normalize(actual);
    final normalizedRoot = p.normalize(root);
    if (!p.equals(normalizedActual, normalizedRoot) &&
        !p.isWithin(normalizedRoot, normalizedActual)) {
      throw StateError('设备目录指向其他位置，请重新选择随身听');
    }
  }

  Future<List<DeviceEntry>> list() => entries().toList();

  Stream<DeviceEntry> entries() {
    if (remote) return _remoteEntries();
    return _readLocalEntries();
  }

  Stream<DeviceEntry> _remoteEntries() async* {
    final rows = await _remoteReads.run(
      () => PlatformStorageService.deviceCall<List<dynamic>>('deviceList', {
        'folder': location,
      }),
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
        modifiedMs: (row['modifiedMs'] as num?)?.toInt(),
      );
    }
  }

  Stream<DeviceEntry> _readLocalEntries() async* {
    _checkLocalPath();
    final pendingFiles = <File>[];
    Stream<DeviceEntry> statFiles(List<File> files) async* {
      // Release the device queue between batches and before yielding entries.
      // A consumer may need to read a manifest while this stream is paused.
      final results = await _io.run(
        () => Future.wait<Object>(
          files.map((file) async {
            final name = p.basename(file.path);
            try {
              final stat = await file.stat();
              if (stat.type != FileSystemEntityType.file)
                throw FileSystemException('无法读取文件信息', file.path);
              return DeviceEntry(
                name,
                false,
                stat.size,
                this,
                modifiedMs: stat.modified.millisecondsSinceEpoch,
              );
            } on FileSystemException catch (error) {
              return DeviceFileReadException(name, error);
            }
          }),
        ),
      );
      for (final result in results) {
        if (result is DeviceEntry) {
          yield result;
        } else {
          yield* Stream<DeviceEntry>.error(result);
        }
      }
    }

    FileSystemException? listingError;
    try {
      await for (final entry in Directory(location).list(followLinks: false)) {
        final name = p.basename(entry.path);
        if (!validName(name) || entry is Link) continue;
        if (entry is Directory) {
          yield DeviceEntry(name, true, 0, _child(entry.path, name));
        } else if (entry is File) {
          pendingFiles.add(entry);
          if (pendingFiles.length >= 32) {
            yield* statFiles(pendingFiles);
            pendingFiles.clear();
          }
        }
      }
    } on FileSystemException catch (error) {
      listingError = error;
    }
    if (pendingFiles.isNotEmpty) yield* statFiles(pendingFiles);
    if (listingError != null) throw listingError;
  }

  Future<Uint8List?> readRange(String name, int offset, int count) =>
      _readRange(name, offset, count, false);

  Future<Uint8List?> _readRange(
    String name,
    int offset,
    int count,
    bool playbackRead,
  ) async {
    if (!validName(name) || offset < 0 || count < 0 || count > 1024 * 1024) {
      throw const FormatException('无效的文件读取范围');
    }
    if (remote) {
      return _remoteReads.run(
        () => PlatformStorageService.deviceCall<Uint8List>('deviceReadRange', {
          'folder': location,
          'name': name,
          'offset': offset,
          'count': count,
        }),
        playback: playbackRead,
      );
    }
    return _io.run(() async {
      final path = filePath(name);
      if (await FileSystemEntity.type(path, followLinks: false) !=
          FileSystemEntityType.file) {
        return null;
      }
      final file = await File(path).open();
      try {
        await file.setPosition(offset);
        return await file.read(count);
      } finally {
        await file.close();
      }
    }, playback: playbackRead);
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
      final chunk = forPlayback
          ? await _readRange(name, position, count, true)
          : await readRange(name, position, count);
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

  Future<bool> _usesLinuxBlockMount() async {
    if (!Platform.isLinux || remote) return false;
    final path = p.normalize(p.absolute(location));
    var mountLength = -1;
    var blockMount = false;
    for (final line in await File('/proc/self/mountinfo').readAsLines()) {
      final separator = line.indexOf(' - ');
      if (separator < 0) continue;
      final rawMount = line.substring(0, separator).split(' ')[4];
      final mount = rawMount.replaceAllMapped(
        RegExp(r'\\([0-7]{3})'),
        (match) => String.fromCharCode(int.parse(match[1]!, radix: 8)),
      );
      if (mount.length < mountLength ||
          (mount != path && !p.isWithin(mount, path))) {
        continue;
      }
      mountLength = mount.length;
      final type = line.substring(separator + 3).split(' ').first;
      blockMount = type == 'exfat' || type == 'fuseblk';
    }
    return blockMount;
  }

  /// Verify what the block-backed filesystem reads without the file page cache.
  /// A null result leaves verification to the normal path for other providers.
  Future<String?> hashOnDisk(
    String name, {
    bool flush = false,
    bool Function()? isCancelled,
  }) async {
    if (!await _usesLinuxBlockMount() || isCancelled?.call() == true) {
      return null;
    }
    await _checkMount();
    return _io.run(() async {
      final path = filePath(name);
      if (await FileSystemEntity.type(path, followLinks: false) !=
          FileSystemEntityType.file) {
        throw DeviceVerificationException(name);
      }
      try {
        if (flush) {
          final result = await Process.run('sync', ['--', path, location]);
          if (result.exitCode != 0) throw DeviceVerificationException(name);
        }
        final reader = await Process.start('dd', [
          'if=$path',
          'iflag=direct,nofollow',
          'bs=256K',
          'status=none',
        ]);
        final stderr = reader.stderr.drain<void>();
        final digest = await sha256
            .bind(
              reader.stdout.map((bytes) {
                if (isCancelled?.call() == true) reader.kill();
                return bytes;
              }),
            )
            .first;
        final code = await reader.exitCode;
        await stderr;
        if (isCancelled?.call() == true) return null;
        if (code != 0) throw DeviceVerificationException(name);
        return digest.toString();
      } on ProcessException {
        throw DeviceVerificationException(name);
      }
    });
  }

  Future<({int? size, int? modifiedMs})> publishedStat(String name) async {
    if (!validName(name)) throw const FormatException('无效文件名');
    if (!remote) {
      return _io.run(() async {
        final path = filePath(name);
        if (await FileSystemEntity.type(path, followLinks: false) !=
            FileSystemEntityType.file) {
          return (size: null, modifiedMs: null);
        }
        final stat = await File(path).stat();
        return (
          size: stat.size,
          modifiedMs: stat.modified.millisecondsSinceEpoch,
        );
      });
    }
    final result = await PlatformStorageService.deviceCall<Object>(
      'deviceStat',
      {'folder': location, 'name': name, 'details': true},
    );
    if (result is Map) {
      final modified = result['modifiedMs'] as int?;
      return (
        size: result['size'] as int?,
        modifiedMs: modified != null && modified > 0 ? modified : null,
      );
    }
    return (size: result as int?, modifiedMs: null);
  }

  Future<int?> size(String name) async {
    if (!validName(name)) throw const FormatException('无效文件名');
    if (remote) {
      return PlatformStorageService.deviceCall<int>('deviceStat', {
        'folder': location,
        'name': name,
      });
    }
    return _io.run(() => _sizeLocal(name));
  }

  Future<int?> _sizeLocal(String name) async {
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
      return;
    }
    await _io.run<void>(() async {
      if (!replace && await _sizeLocal(name) != null) {
        throw StateError('文件已存在：$name');
      }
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
    });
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
    return _io.run(() async {
      final source = filePath(from);
      final target = filePath(to);
      if (await FileSystemEntity.type(source, followLinks: false) !=
          FileSystemEntityType.file) {
        return false;
      }
      final existing = await FileSystemEntity.type(target, followLinks: false);
      if (existing != FileSystemEntityType.notFound &&
          (!replace || existing != FileSystemEntityType.file)) {
        return false;
      }
      await File(source).rename(target);
      return true;
    });
  }

  Future<bool> delete(String name) async {
    if (!validName(name)) return false;
    await _checkMount();
    if (isUsb) return PlatformStorageService.usbDelete(location, name);
    if (isSaf) return PlatformStorageService.safDelete(location, name);
    return _io.run(() async {
      final path = filePath(name);
      if (await FileSystemEntity.type(path, followLinks: false) !=
          FileSystemEntityType.file) {
        return false;
      }
      await File(path).delete();
      return true;
    });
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
      child = await _io.run(() async {
        final path = filePath(name);
        if (await FileSystemEntity.type(path, followLinks: false) !=
            FileSystemEntityType.notFound) {
          throw StateError('文件夹已存在');
        }
        await Directory(path).create();
        return path;
      });
    }
    return _child(child, name);
  }

  Future<bool> connected() async {
    if (!remote) {
      return _io.run(() async {
        if (!await Directory(location).exists()) return false;
        final expected = mountStamp;
        if (expected == null) return true;
        final current = await _localStamp(mountRoot!);
        if (current == expected) return true;
        return _revalidateMount(expected);
      });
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
    final reason = writeBlockReason;
    if (reason != null) throw StateError(reason);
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
