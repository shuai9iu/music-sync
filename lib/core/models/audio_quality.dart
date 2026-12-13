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
  original(
    id: 'original',
    label: '原始音质（不转码，保留原格式与采样率）',
    description:
        '原样保存平台下发的最高可用音质（如 FLAC / M4A / MP3），完全保留原曲采样率与位深，不经过二次转码。',
    bitrate: null,
  ),
  flac(
    id: 'flac',
    label: 'FLAC 无损（保留原曲采样率，体积较大）',
    description:
        '保留原曲采样率与位深并输出 .flac（原曲已是 FLAC 时直接保留）。若原曲为 M4A/MP3 等有损格式，仅作格式兼容转换，音质不会高于原曲。',
    bitrate: null,
  ),
  mp3_320(
    id: 'mp3_320',
    label: 'MP3 高音质（320 kbps 上限，自适应采样率）',
    description:
        '随原曲采样率自动适配（MP3 最高支持 48 kHz，更高采样率会自动适配以兼容随身听），按 320 kbps 压缩，兼顾高音质与兼容性。',
    bitrate: 320,
  ),
  mp3_192(
    id: 'mp3_192',
    label: 'MP3 均衡推荐（192 kbps，自适应采样率）',
    description:
        '随原曲采样率自动适配（最高 48 kHz），按 192 kbps 压缩，体积约为无损的 1/5，适合大多数随身听与日常听歌。',
    bitrate: 192,
  ),
  mp3_128(
    id: 'mp3_128',
    label: 'MP3 省空间（128 kbps，自适应采样率）',
    description:
        '随原曲采样率自动适配（最高 48 kHz），按 128 kbps 压缩，大幅节省设备存储空间，适合小容量 MP3 设备。',
    bitrate: 128,
  ),
  mp3_96(
    id: 'mp3_96',
    label: 'MP3 极省空间（96 kbps，自适应采样率）',
    description:
        '随原曲采样率自动适配（最高 48 kHz），按 96 kbps 压缩，极限压缩体积以装下更多歌曲，音质会有明显损失。',
    bitrate: 96,
  );

  const DeviceTranscodeFormat({
    required this.id,
    required this.label,
    required this.description,
    required this.bitrate,
  });

  final String id;
  final String label;
  final String description;
  final int? bitrate;

  static DeviceTranscodeFormat fromId(String? id) {
    return DeviceTranscodeFormat.values.firstWhere(
      (f) => f.id == id,
      orElse: () => DeviceTranscodeFormat.mp3_192,
    );
  }
}
