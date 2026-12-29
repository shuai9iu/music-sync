import 'dart:async';

import 'audio_quality.dart';
import 'playlist.dart';
import 'track.dart';

enum LrcEncoding {
  utf8Bom('UTF-8 BOM'),
  utf16le('UTF-16LE'),
  gbk('GBK');

  const LrcEncoding(this.label);
  final String label;

  static LrcEncoding fromId(Object? id) =>
      values.firstWhere((e) => e.name == id, orElse: () => utf8Bom);
}

class SyncTarget {
  const SyncTarget({
    required this.id,
    required this.name,
    required this.targetPath,
    required this.format,
    this.boundPlaylists = const [],
    this.deleteOrphanedOnDevice = false,
    this.downloadLyrics = false,
    this.lrcEncoding = LrcEncoding.utf8Bom,
    this.keepLocalCache = false,
    this.lastSyncedAt,
  });

  final String id;
  final String name;
  final String targetPath;
  final DeviceTranscodeFormat format;
  final List<PlaylistSummary> boundPlaylists;
  final bool deleteOrphanedOnDevice;
  final bool downloadLyrics;
  final LrcEncoding lrcEncoding;
  final bool keepLocalCache;
  final DateTime? lastSyncedAt;

  SyncTarget copyWith({
    String? name,
    String? targetPath,
    DeviceTranscodeFormat? format,
    List<PlaylistSummary>? boundPlaylists,
    bool? deleteOrphanedOnDevice,
    bool? downloadLyrics,
    LrcEncoding? lrcEncoding,
    bool? keepLocalCache,
    DateTime? lastSyncedAt,
  }) {
    return SyncTarget(
      id: id,
      name: name ?? this.name,
      targetPath: targetPath ?? this.targetPath,
      format: format ?? this.format,
      boundPlaylists: boundPlaylists ?? this.boundPlaylists,
      deleteOrphanedOnDevice:
          deleteOrphanedOnDevice ?? this.deleteOrphanedOnDevice,
      downloadLyrics: downloadLyrics ?? this.downloadLyrics,
      lrcEncoding: lrcEncoding ?? this.lrcEncoding,
      keepLocalCache: keepLocalCache ?? this.keepLocalCache,
      lastSyncedAt: lastSyncedAt ?? this.lastSyncedAt,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'targetPath': targetPath,
    'format': format.id,
    'boundPlaylists': boundPlaylists.map((p) => p.toJson()).toList(),
    'deleteOrphanedOnDevice': deleteOrphanedOnDevice,
    'downloadLyrics': downloadLyrics,
    'lrcEncoding': lrcEncoding.name,
    'keepLocalCache': keepLocalCache,
    'lastSyncedAt': lastSyncedAt?.toIso8601String(),
  };

  factory SyncTarget.fromJson(Map<String, dynamic> json) {
    return SyncTarget(
      id: json['id']?.toString() ?? '',
      name: json['name'] as String? ?? '未命名文件夹',
      targetPath: json['targetPath'] as String? ?? '',
      format: DeviceTranscodeFormat.fromId(json['format'] as String?),
      boundPlaylists: (json['boundPlaylists'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(PlaylistSummary.fromJson)
          .toList(),
      deleteOrphanedOnDevice: json['deleteOrphanedOnDevice'] as bool? ?? false,
      downloadLyrics: json['downloadLyrics'] == true,
      lrcEncoding: LrcEncoding.fromId(json['lrcEncoding']),
      keepLocalCache: json['keepLocalCache'] as bool? ?? false,
      lastSyncedAt: json['lastSyncedAt'] != null
          ? DateTime.tryParse(json['lastSyncedAt'].toString())
          : null,
    );
  }
}

class SyncCancelToken {
  bool _cancelled = false;
  final Completer<void> _cancelledSignal = Completer<void>();
  bool get isCancelled => _cancelled;
  Future<void> get whenCancelled => _cancelledSignal.future;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _cancelledSignal.complete();
  }

  Future<T> waitFor<T>(Future<T> operation) => Future.any([
    operation,
    whenCancelled.then<T>((_) => throw const SyncCancelledException()),
  ]);

  void throwIfCancelled() {
    if (_cancelled) throw const SyncCancelledException();
  }
}

class SyncCancelledException implements Exception {
  const SyncCancelledException();

  @override
  String toString() => '同步已停止';
}

enum SyncProgressPhase { checking, transferring }

typedef SyncAudioReplacement = ({
  Track track,
  String platformId,
  String? version,
});

class SyncProgress {
  const SyncProgress({
    required this.stage,
    required this.completed,
    required this.total,
    this.phase = SyncProgressPhase.transferring,
    this.currentItem = '',
    this.copiedCount = 0,
    this.skippedCount = 0,
    this.failedCount = 0,
    this.metadataUpdatedCount = 0,
    this.metadataPendingCount = 0,
    this.availableBytes,
    this.etaSeconds,
    this.lyricsWrittenCount = 0,
    this.bytesPerSecond = 0,
    this.downloadBytesPerSecond = 0,
    this.transferBytesPerSecond = 0,
    this.itemProgress,
    this.cancelled = false,
    this.failedTracks = const [],
    this.incompletePlaylistCount = 0,
    this.audioReplacements = const [],
    this.alreadyUpToDate = false,
  });

  final String stage;
  final int completed;
  final int total;
  final SyncProgressPhase phase;
  final String currentItem;
  final int copiedCount;
  final int skippedCount;
  final int failedCount;
  final int metadataUpdatedCount;
  final int metadataPendingCount;
  final int? availableBytes;
  final int? etaSeconds;
  final int lyricsWrittenCount;
  final double bytesPerSecond;
  final double downloadBytesPerSecond;
  final double transferBytesPerSecond;
  final double? itemProgress;
  final bool cancelled;
  final List<({Track track, String reason})> failedTracks;
  final int incompletePlaylistCount;
  final List<SyncAudioReplacement> audioReplacements;
  final bool alreadyUpToDate;
}
