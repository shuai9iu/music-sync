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
    this.filenameTemplate = '{artist} - {title} [{id}]',
    this.status = DownloadStatus.queued,
    this.receivedBytes = 0,
    this.totalBytes = 0,
    this.speedBytesPerSec = 0,
    this.actualQuality,
    this.outputPath,
    this.errorMessage,
    DateTime? createdAt,
  }) : createdAt = createdAt ?? DateTime.now();

  final String id;
  final Track track;
  final String targetDirectory;
  final AudioQuality requestedQuality;
  final String filenameTemplate;

  DownloadStatus status;
  int receivedBytes;
  int totalBytes;
  double speedBytesPerSec;
  AudioQuality? actualQuality;
  String? outputPath;
  String? errorMessage;
  final DateTime createdAt;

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
}
