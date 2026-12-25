import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../models/track.dart';
import '../models/sync_target.dart';
import '../utils/audio_integrity.dart';

class LocalAudioIndex {
  LocalAudioIndex(this._byName, this._byTag);

  final Map<String, List<File>> _byName;
  final Map<String, List<File>> _byTag;

  static Future<LocalAudioIndex?> scan(
    String? rootPath, {
    List<String> excludedRoots = const [],
    SyncCancelToken? cancelToken,
  }) async {
    if (rootPath == null || rootPath.trim().isEmpty) return null;
    final root = Directory(rootPath);
    if (!await root.exists()) return LocalAudioIndex({}, {});
    final normalizedRoot = p.normalize(root.absolute.path);
    final excluded = excludedRoots
        .where((path) => path.trim().isNotEmpty)
        .map((path) => p.normalize(p.absolute(path)))
        .toList();
    final byName = <String, List<File>>{};
    final byTag = <String, List<File>>{};
    final directories = <Directory>[root];
    while (directories.isNotEmpty) {
      cancelToken?.throwIfCancelled();
      final directory = directories.removeLast();
      final iterator = StreamIterator(directory.list(followLinks: false));
      try {
        while (await (cancelToken?.waitFor(iterator.moveNext()) ??
            iterator.moveNext())) {
          cancelToken?.throwIfCancelled();
          final entity = iterator.current;
          final normalizedPath = p.normalize(entity.absolute.path);
          if (!p.isWithin(normalizedRoot, normalizedPath) ||
              excluded.any(
                (path) =>
                    p.equals(path, normalizedPath) ||
                    p.isWithin(path, normalizedPath),
              )) {
            continue;
          }
          if (entity is Directory) {
            directories.add(entity);
            continue;
          }
          if (entity is! File) continue;
          final name = p.basename(entity.path);
          final lower = name.toLowerCase();
          if (!AudioIntegrity.audioExtensions.contains(p.extension(lower))) {
            continue;
          }
          byName.putIfAbsent(lower, () => []).add(entity);
          for (final match in RegExp(r'\[([^\]]+)\]').allMatches(lower)) {
            final tag = match.group(1);
            if (tag != null && tag.isNotEmpty) {
              byTag.putIfAbsent(tag, () => []).add(entity);
            }
          }
        }
      } on SyncCancelledException {
        rethrow;
      } on FileSystemException {
        // Skip inaccessible directories while retaining already indexed music.
      } finally {
        await iterator.cancel();
      }
    }
    return LocalAudioIndex(byName, byTag);
  }

  Future<File?> find(
    Track track,
    String filenameTemplate,
    bool Function(File) compatible,
    Future<bool> Function(File) isFull,
  ) async {
    final templates = <String>{
      filenameTemplate,
      '{artist} - {title}',
      '{title} - {artist}',
      '{platform} - {artist} - {title}',
    };
    final checked = <String>{};
    for (final template in templates) {
      for (final ext in AudioIntegrity.audioExtensions) {
        final expected = track.formatFilename(template, ext).toLowerCase();
        for (final file in _byName[expected] ?? const <File>[]) {
          if (!checked.add(file.path) || !compatible(file)) continue;
          if (await isFull(file)) return file;
        }
      }
    }
    final tagKeys = <String>[
      '${track.platformId}_${track.songId}'.toLowerCase(),
      if (track.platformId == 'netease') track.songId.toLowerCase(),
    ];
    for (final tag in tagKeys) {
      for (final file in _byTag[tag] ?? const <File>[]) {
        if (!checked.add(file.path) || !compatible(file)) continue;
        if (await isFull(file)) return file;
      }
    }
    return null;
  }
}
