import 'package:path/path.dart' as p;

import '../models/track.dart';
import 'device_storage.dart';

class DeviceAudio {
  const DeviceAudio({
    required this.folder,
    required this.name,
    required this.size,
    this.title,
    this.artist,
    this.album = '',
    this.coverUrl,
    this.durationMs = 0,
    this.sourceTrack,
  });
  final DeviceFolder folder;
  final String name;
  final int size;
  final String? title;
  final String? artist;
  final String album;
  final String? coverUrl;
  final int durationMs;
  final Track? sourceTrack;

  DeviceAudio withRecord(String key, Map record) {
    final parts = key.split(':');
    final songId = record['songId']?.toString() ?? parts.skip(1).join(':');
    final artist = record['artist']?.toString();
    final title = record['title']?.toString() ?? track.title;
    final album = record['album']?.toString() ?? '';
    final coverUrl = record['coverUrl']?.toString();
    final duration = (record['durationMs'] as num?)?.toInt() ?? 0;
    return DeviceAudio(
      folder: folder,
      name: name,
      size: size,
      title: title,
      artist: artist,
      album: album,
      coverUrl: coverUrl,
      durationMs: duration,
      sourceTrack: songId.isEmpty
          ? null
          : Track(
              platformId: record['platformId']?.toString() ?? parts.first,
              songId: songId,
              title: title,
              artists: artist == null || artist.isEmpty ? const [] : [artist],
              album: album,
              coverUrl: coverUrl,
              durationMs: duration,
            ),
    );
  }

  Track get track => Track(
    platformId: 'device',
    songId: '${folder.location}/$name',
    title: title ?? p.basenameWithoutExtension(name),
    artists: artist == null || artist!.isEmpty ? const [] : [artist!],
    album: album,
    coverUrl: coverUrl,
    durationMs: durationMs,
  );
}
