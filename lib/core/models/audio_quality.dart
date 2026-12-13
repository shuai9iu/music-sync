enum AudioQuality {
  master(
    id: 'master',
    label: '超清母带',
    shortLabel: 'Master',
    description: '最高规格母带音质（支持平台自动优先）',
    priority: 70,
  ),
  surround(
    id: 'surround',
    label: '沉浸环绕声',
    shortLabel: 'Surround',
    description: '空间/环绕声母带',
    priority: 60,
  ),
  hires(
    id: 'hires',
    label: 'Hi-Res 高解析',
    shortLabel: 'Hi-Res',
    description: '24bit/96kHz 无损高解析',
    priority: 50,
  ),
  lossless(
    id: 'lossless',
    label: '无损 FLAC',
    shortLabel: 'FLAC',
    description: 'CD 级无损音质',
    priority: 40,
  ),
  high(
    id: 'high',
    label: '极高 320k',
    shortLabel: '320k',
    description: '高码率有损音频（320 kbps）',
    priority: 30,
  ),
  standard(
    id: 'standard',
    label: '标准 128k',
    shortLabel: '128k',
    description: '标准省流音质（128 kbps）',
    priority: 20,
  );

  const AudioQuality({
    required this.id,
    required this.label,
    required this.shortLabel,
    required this.description,
    required this.priority,
  });

  final String id;
  final String label;
  final String shortLabel;
  final String description;
  final int priority;

  static AudioQuality fromId(String? id) {
    return AudioQuality.values.firstWhere(
      (q) => q.id == id,
      orElse: () => AudioQuality.lossless,
    );
  }

  /// Returns an ordered fallback chain starting from [this] down to [standard].
  List<AudioQuality> fallbackChain() {
    final sorted = [...AudioQuality.values]..sort((a, b) => b.priority.compareTo(a.priority));
    return sorted.where((q) => q.priority <= priority).toList();
  }
}

enum DeviceTranscodeFormat {
  original(id: 'original', label: '原始最高音质（不转码）', bitrate: null),
  flac(id: 'flac', label: 'FLAC 无损格式', bitrate: null),
  mp3_320(id: 'mp3_320', label: 'MP3 320 kbps（高音质）', bitrate: 320),
  mp3_192(id: 'mp3_192', label: 'MP3 192 kbps（均衡推荐）', bitrate: 192),
  mp3_128(id: 'mp3_128', label: 'MP3 128 kbps（省空间）', bitrate: 128),
  mp3_96(id: 'mp3_96', label: 'MP3 96 kbps（极省空间）', bitrate: 96);

  const DeviceTranscodeFormat({
    required this.id,
    required this.label,
    required this.bitrate,
  });

  final String id;
  final String label;
  final int? bitrate;

  static DeviceTranscodeFormat fromId(String? id) {
    return DeviceTranscodeFormat.values.firstWhere(
      (f) => f.id == id,
      orElse: () => DeviceTranscodeFormat.mp3_192,
    );
  }
}
