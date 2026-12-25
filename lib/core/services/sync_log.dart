import 'dart:collection';
import 'dart:convert';
import 'dart:io';

/// Keep the diagnostic export bounded, even during a long transfer.
class SyncLog {
  SyncLog(
    this.file, {
    required this.verbose,
    this.maxFileBytes = 4 * 1024 * 1024,
  });

  final int maxFileBytes;

  final File file;
  final bool verbose;
  final _recent = Queue<Map<String, Object?>>();
  IOSink? _output;
  bool _closed = false;
  bool _failed = false;
  Future<void> _pending = Future.value();
  int _queued = 0;
  int _written = 0;
  int _sinceFlush = 0;

  List<Map<String, Object?>> get recent => _recent.toList(growable: false);

  void event(String event, Map<String, Object?> data) {
    if (_closed) return;
    // Only fixed event names, measurements and categorical fields. Never
    // persist provider responses, URIs, path names or credential strings.
    final record = <String, Object?>{
      'time': DateTime.now().toUtc().toIso8601String(),
      'event': event,
      for (final entry in data.entries)
        if (entry.value is num ||
            entry.value is bool ||
            const {
              'errorType',
              'platform',
              'phase',
              'reasonCode',
              'operation',
              'stage',
              'transport',
              'access',
            }.contains(entry.key))
          entry.key: entry.value,
      if (data['track'] is String)
        'trackRef': data['track'].hashCode.toRadixString(16),
      if (data['folder'] is String)
        'folderRef': data['folder'].hashCode.toRadixString(16),
    };
    _recent.addLast(record);
    if (_recent.length > 1500) _recent.removeFirst();
    if (!verbose && (event.startsWith('track.') || event.endsWith('.stage')))
      return;
    if (_failed || _queued >= 1500) return;
    final line = '${jsonEncode(record)}\n';
    _queued++;
    _pending = _pending.then((_) async {
      try {
        if (_failed) return;
        if (_output == null) {
          _written = await file.exists() ? await file.length() : 0;
          _open();
        }
        final bytes = utf8.encode(line).length;
        if (_written > 0 && _written + bytes > maxFileBytes) {
          await _output!.close();
          final backup = File('${file.path}.1');
          if (await backup.exists()) await backup.delete();
          await file.rename(backup.path);
          _written = 0;
          _open();
        }
        _output!.write(line);
        _written += bytes;
        _sinceFlush++;
        if (_sinceFlush >= 32 || _queued == 1) {
          await _output!.flush();
          _sinceFlush = 0;
        }
      } catch (_) {
        _failed = true;
      } finally {
        _queued--;
      }
    });
  }

  void _open() {
    _output = file.openWrite(mode: FileMode.append);
    _output!.done.catchError((Object _) {
      _failed = true;
    });
  }

  Future<void> close() async {
    _closed = true;
    await _pending;
    try {
      await _output?.close();
    } catch (_) {
      // Logging is best effort.
    }
  }
}
