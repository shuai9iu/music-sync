import 'audio_quality.dart';
import 'track.dart';

enum DownloadStatus {
  queued,
  resolving,
  downloading,
  processing,
  completed,
  failed,
  paused,
  skipped,
}

class DownloadTask {
  DownloadTask({
    required this.id,
    required this.track,
    required this.targetDirectory,
    required this.requestedQuality,
    this.filenameTemplate = '{artist} - {title}',
    this.allowSourceFallback = true,
    this.status = DownloadStatus.queued,
    this.receivedBytes = 0,
    this.totalBytes = 0,
    this.speedBytesPerSec = 0,
    this.actualQuality,
    this.audioSourcePlatformId,
    this.audioSourceSongId,
    this.audioSourceDurationMs,
    this.audioSourceVersion,
    this.audioSourceTrack,
    this.fallbackNotes = const {},
    this.outputPath,
    this.rejectedSourcePath,
    this.errorMessage,
    this.metadataIssue,
    this.metadataRetryAt,
    DateTime? createdAt,
  }) : createdAt = createdAt ?? DateTime.now();

  final String id;
  final Track track;
  final String targetDirectory;
  final AudioQuality requestedQuality;
  final String filenameTemplate;
  final bool allowSourceFallback;

  DownloadStatus status;
  int receivedBytes;
  int totalBytes;
  double speedBytesPerSec;
  AudioQuality? actualQuality;
  String? audioSourcePlatformId;
  String? audioSourceSongId;
  int? audioSourceDurationMs;
  String? audioSourceVersion;
  Track? audioSourceTrack;
  Map<String, String> fallbackNotes;
  bool searchingOtherSources = false;
  String? outputPath;
  String? rejectedSourcePath;
  String? errorMessage;
  String? metadataIssue;
  DateTime? metadataRetryAt;
  bool repairingMetadata = false;
  final DateTime createdAt;

  Map<String, String>? get audioSource {
    final platform = audioSourcePlatformId;
    final song = audioSourceSongId;
    if (platform == null || song == null) return null;
    return {
      'platformId': platform,
      'songId': song,
      if (audioSourceVersion case final version?) 'version': version,
    };
  }

  double? get progress {
    if (status == DownloadStatus.completed) return 1.0;
    if (totalBytes <= 0) return null;
    return (receivedBytes / totalBytes).clamp(0.0, 1.0);
  }

  bool get isActive =>
      status == DownloadStatus.queued ||
      status == DownloadStatus.resolving ||
      status == DownloadStatus.downloading ||
      status == DownloadStatus.processing;

  Map<String, dynamic> toJson() => {
        'id': id,
        'track': track.toJson(),
        'targetDirectory': targetDirectory,
        'requestedQuality': requestedQuality.id,
        'filenameTemplate': filenameTemplate,
        if (!allowSourceFallback) 'allowSourceFallback': false,
        'status': status.name,
        'receivedBytes': receivedBytes,
        'totalBytes': totalBytes,
        'actualQuality': actualQuality?.id,
        'audioSourcePlatformId': audioSourcePlatformId,
        'audioSourceSongId': audioSourceSongId,
        'audioSourceDurationMs': audioSourceDurationMs,
        'audioSourceVersion': audioSourceVersion,
        if (audioSourceTrack case final source?) 'audioSourceTrack': source.toJson(),
        if (fallbackNotes.isNotEmpty) 'fallbackNotes': fallbackNotes,
        'outputPath': outputPath,
        if (rejectedSourcePath != null) 'rejectedSourcePath': rejectedSourcePath,
        'errorMessage': errorMessage,
        'metadataIssue': metadataIssue,
        'metadataRetryAt': metadataRetryAt?.toIso8601String(),
        'createdAt': createdAt.toIso8601String(),
      };

  factory DownloadTask.fromJson(Map<String, dynamic> json) {
    final statusName = json['status']?.toString();
    var status = DownloadStatus.values.firstWhere(
      (s) => s.name == statusName,
      orElse: () => DownloadStatus.paused,
    );
    // Any in-flight task from a previous run becomes paused on restore.
    if (status == DownloadStatus.queued ||
        status == DownloadStatus.resolving ||
        status == DownloadStatus.downloading ||
        status == DownloadStatus.processing) {
      status = DownloadStatus.paused;
    }
    final actualQ = json['actualQuality']?.toString();
    return DownloadTask(
      id: (json['id'] ?? '').toString(),
      track: Track.fromJson(
        (json['track'] as Map?)?.cast<String, dynamic>() ?? const {},
      ),
      targetDirectory: (json['targetDirectory'] ?? '').toString(),
      requestedQuality: AudioQuality.fromId(json['requestedQuality']?.toString()),
      filenameTemplate:
          (json['filenameTemplate'] ?? '{artist} - {title}').toString(),
      allowSourceFallback: json['allowSourceFallback'] != false,
      status: status,
      receivedBytes: (json['receivedBytes'] as num?)?.toInt() ?? 0,
      totalBytes: (json['totalBytes'] as num?)?.toInt() ?? 0,
      actualQuality:
          actualQ != null && actualQ.isNotEmpty ? AudioQuality.fromId(actualQ) : null,
      audioSourcePlatformId: json['audioSourcePlatformId'] as String?,
      audioSourceSongId: json['audioSourceSongId'] as String?,
      audioSourceDurationMs: (json['audioSourceDurationMs'] as num?)?.toInt(),
      audioSourceVersion: json['audioSourceVersion'] as String?,
      audioSourceTrack: json['audioSourceTrack'] is Map<String, dynamic>
          ? Track.fromJson(json['audioSourceTrack'] as Map<String, dynamic>)
          : null,
      fallbackNotes: switch (json['fallbackNotes']) {
        final Map notes => {
          for (final entry in notes.entries)
            if (entry.key is String && entry.value is String)
              entry.key as String: entry.value as String,
        },
        _ => const {},
      },
      outputPath: json['outputPath']?.toString(),
      rejectedSourcePath: json['rejectedSourcePath'] as String?,
      errorMessage: json['errorMessage']?.toString(),
      metadataIssue: json['metadataIssue']?.toString(),
      metadataRetryAt: DateTime.tryParse(json['metadataRetryAt']?.toString() ?? ''),
      createdAt: DateTime.tryParse(json['createdAt']?.toString() ?? ''),
    );
  }
}
