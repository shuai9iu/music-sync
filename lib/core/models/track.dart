import '../utils/file_utils.dart';

class Track {
  const Track({
    required this.platformId,
    required this.songId,
    required this.title,
    required this.artists,
    this.album = '',
    this.coverUrl,
    this.durationMs = 0,
    this.maxQualityHint,
    this.isTrialOnly = false,
    this.isVip = false,
    this.extra = const {},
  });

  final String platformId;
  final String songId;
  final String title;
  final List<String> artists;
  final String album;
  final String? coverUrl;
  final int durationMs;
  final String? maxQualityHint;
  final bool isTrialOnly;
  final bool isVip;
  final Map<String, dynamic> extra;

  String get uniqueKey => '$platformId:$songId';

  String get artistDisplay => artists.isEmpty ? '未知歌手' : artists.join(' / ');

  String formatFilename(String template, String extension) {
    final safeTitle = safeFileName(title, fallback: '未知歌曲');
    final safeArtist = safeFileName(artists.isEmpty ? '未知歌手' : artists.join(', '), fallback: '未知歌手');
    final safeId = safeFileName(songId, fallback: '0');

    var stem = template
        .replaceAll('{artist}', safeArtist)
        .replaceAll('{title}', safeTitle)
        .replaceAll('{id}', safeId)
        .replaceAll('{platform}', platformId);
    stem = safeFileName(stem, maxLength: 180, fallback: '$safeArtist - $safeTitle');
    final ext = extension.startsWith('.') ? extension : '.$extension';
    return '$stem$ext';
  }

  Map<String, dynamic> toJson() => {
        'platformId': platformId,
        'songId': songId,
        'title': title,
        'artists': artists,
        'album': album,
        'coverUrl': coverUrl,
        'durationMs': durationMs,
        'maxQualityHint': maxQualityHint,
        'isTrialOnly': isTrialOnly,
        'isVip': isVip,
        'extra': extra,
      };

  factory Track.fromJson(Map<String, dynamic> json) {
    return Track(
      platformId: json['platformId'] as String? ?? 'unknown',
      songId: json['songId']?.toString() ?? '',
      title: json['title'] as String? ?? '未知歌曲',
      artists: (json['artists'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList(),
      album: json['album'] as String? ?? '',
      coverUrl: json['coverUrl'] as String?,
      durationMs: (json['durationMs'] as num?)?.toInt() ?? 0,
      maxQualityHint: json['maxQualityHint'] as String?,
      isTrialOnly: json['isTrialOnly'] as bool? ?? false,
      isVip: json['isVip'] as bool? ?? false,
      extra: (json['extra'] as Map<String, dynamic>?) ?? const {},
    );
  }
}
