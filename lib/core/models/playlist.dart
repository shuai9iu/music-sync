import 'track.dart';

class PlaylistSummary {
  const PlaylistSummary({
    required this.platformId,
    required this.playlistId,
    required this.title,
    this.coverUrl,
    this.trackCount = 0,
    this.creatorName = '',
    this.description = '',
  });

  final String platformId;
  final String playlistId;
  final String title;
  final String? coverUrl;
  final int trackCount;
  final String creatorName;
  final String description;

  String get uniqueKey => '$platformId:$playlistId';

  Map<String, dynamic> toJson() => {
    'platformId': platformId,
    'playlistId': playlistId,
    'title': title,
    'coverUrl': coverUrl,
    'trackCount': trackCount,
    'creatorName': creatorName,
    'description': description,
  };

  factory PlaylistSummary.fromJson(Map<String, dynamic> json) {
    return PlaylistSummary(
      platformId: json['platformId'] as String? ?? '',
      playlistId: json['playlistId']?.toString() ?? '',
      title: json['title'] as String? ?? '未命名歌单',
      coverUrl: json['coverUrl'] as String?,
      trackCount: (json['trackCount'] as num?)?.toInt() ?? 0,
      creatorName: json['creatorName'] as String? ?? '',
      description: json['description'] as String? ?? '',
    );
  }
}

class PlaylistDetail {
  const PlaylistDetail({
    required this.summary,
    required this.tracks,
    this.isComplete = true,
  });

  final PlaylistSummary summary;
  final List<Track> tracks;
  final bool isComplete;
}
