import 'package:flutter/material.dart';

import 'audio_quality.dart';

enum UiStyle {
  md3('Material Design 3'),
  miuix('Miuix');

  const UiStyle(this.label);
  final String label;
}

enum ThemeColorSource {
  miuix('Miuix 默认'),
  platform('跟随音乐平台'),
  wallpaper('壁纸莫奈取色'),
  custom('自定义颜色');

  const ThemeColorSource(this.label);
  final String label;
}

class AppSettings {
  static const defaultCustomColor = Color(0xFF3F51B5);
  static const String defaultSodaSignerUrl =
      'https://signer.lingchuanbio.com/sign';
  static const String defaultSodaSignerToken =
      'b356ad402bc31ee9e5a99cfdbf41eaa39961a562251c3359';

  const AppSettings({
    this.downloadDirectory = '',
    this.repositoryDirectory = '',
    this.preferredQuality = AudioQuality.lossless,
    this.maxConcurrentDownloads = 4,
    this.filenameTemplate = '{artist} - {title}',
    ThemeMode? themeMode,
    this.uiStyle = UiStyle.md3,
    this.amoledDark = false,
    ThemeColorSource? colorSource,
    this.customColor = defaultCustomColor,
    this.customMonochrome = false,
    this.kugouApiBaseUrl = '',
    this.autoCreatePlaylistSubfolder = true,
    this.includeTranslatedLyrics = true,
    this.autoReplaceAudioSource = false,
    this.audioFallbackSourceIds,
    this.keepSyncLocalCache = false,
    this.dismissedUpdateVersion = '',
    this.sodaSignerUrl = defaultSodaSignerUrl,
    this.sodaSignerToken = defaultSodaSignerToken,
  }) : _defaultMode = themeMode == null,
       _defaultAccent =
           colorSource == null || colorSource == ThemeColorSource.miuix,
       themeMode =
           themeMode ??
           (uiStyle == UiStyle.miuix ? ThemeMode.light : ThemeMode.system),
       colorSource =
           colorSource == null || colorSource == ThemeColorSource.miuix
           ? (uiStyle == UiStyle.miuix
                 ? ThemeColorSource.miuix
                 : ThemeColorSource.platform)
           : colorSource;

  final String downloadDirectory;
  final String repositoryDirectory;
  final AudioQuality preferredQuality;
  final int maxConcurrentDownloads;
  final String filenameTemplate;
  final ThemeMode themeMode;
  final UiStyle uiStyle;
  final bool amoledDark;
  final ThemeColorSource colorSource;

  final Color customColor;
  final bool customMonochrome;
  final String kugouApiBaseUrl;
  final bool autoCreatePlaylistSubfolder;
  final bool includeTranslatedLyrics;
  final bool autoReplaceAudioSource;
  final List<String>? audioFallbackSourceIds;
  final bool keepSyncLocalCache;
  final String dismissedUpdateVersion;
  final String sodaSignerUrl;
  final String sodaSignerToken;

  // Only implicit values should change when switching between MD3 and Miuix.
  // A mode or accent chosen explicitly should survive both switching and saving.
  // Existing settings held across hot reload have no markers. Preserve their
  // values just as we do when loading previously saved preferences.
  final bool? _defaultMode;
  final bool? _defaultAccent;

  AppSettings copyWith({
    String? downloadDirectory,
    String? repositoryDirectory,
    AudioQuality? preferredQuality,
    int? maxConcurrentDownloads,
    String? filenameTemplate,
    ThemeMode? themeMode,
    UiStyle? uiStyle,
    bool? amoledDark,
    ThemeColorSource? colorSource,
    Color? customColor,
    bool? customMonochrome,
    String? kugouApiBaseUrl,
    bool? autoCreatePlaylistSubfolder,
    bool? includeTranslatedLyrics,
    bool? autoReplaceAudioSource,
    List<String>? audioFallbackSourceIds,
    bool resetAudioFallbackSources = false,
    bool? keepSyncLocalCache,
    String? dismissedUpdateVersion,
    String? sodaSignerUrl,
    String? sodaSignerToken,
  }) {
    return AppSettings(
      downloadDirectory: downloadDirectory ?? this.downloadDirectory,
      repositoryDirectory: repositoryDirectory ?? this.repositoryDirectory,
      preferredQuality: preferredQuality ?? this.preferredQuality,
      maxConcurrentDownloads:
          maxConcurrentDownloads ?? this.maxConcurrentDownloads,
      filenameTemplate: filenameTemplate ?? this.filenameTemplate,
      themeMode: themeMode ?? (_defaultMode == true ? null : this.themeMode),
      uiStyle: uiStyle ?? this.uiStyle,
      amoledDark: amoledDark ?? this.amoledDark,
      colorSource:
          colorSource ?? (_defaultAccent == true ? null : this.colorSource),
      customColor: customColor ?? this.customColor,
      customMonochrome: customMonochrome ?? this.customMonochrome,
      kugouApiBaseUrl: kugouApiBaseUrl ?? this.kugouApiBaseUrl,
      autoCreatePlaylistSubfolder:
          autoCreatePlaylistSubfolder ?? this.autoCreatePlaylistSubfolder,
      includeTranslatedLyrics:
          includeTranslatedLyrics ?? this.includeTranslatedLyrics,
      autoReplaceAudioSource:
          autoReplaceAudioSource ?? this.autoReplaceAudioSource,
      audioFallbackSourceIds: resetAudioFallbackSources
          ? null
          : audioFallbackSourceIds == null
          ? this.audioFallbackSourceIds
          : List.unmodifiable(audioFallbackSourceIds),
      keepSyncLocalCache: keepSyncLocalCache ?? this.keepSyncLocalCache,
      dismissedUpdateVersion:
          dismissedUpdateVersion ?? this.dismissedUpdateVersion,
      sodaSignerUrl: sodaSignerUrl ?? this.sodaSignerUrl,
      sodaSignerToken: sodaSignerToken ?? this.sodaSignerToken,
    );
  }

  Map<String, dynamic> toJson() => {
    'downloadDirectory': downloadDirectory,
    'repositoryDirectory': repositoryDirectory,
    'preferredQuality': preferredQuality.id,
    'maxConcurrentDownloads': maxConcurrentDownloads,
    'filenameTemplate': filenameTemplate,
    if (_defaultMode != true) 'themeMode': themeMode.name,
    'uiStyle': uiStyle.name,
    'amoledDark': amoledDark,
    if (_defaultAccent != true) 'colorSource': colorSource.name,
    'customColor': customColor.toARGB32(),
    'customMonochrome': customMonochrome,
    'kugouApiBaseUrl': kugouApiBaseUrl,
    'autoCreatePlaylistSubfolder': autoCreatePlaylistSubfolder,
    'includeTranslatedLyrics': includeTranslatedLyrics,
    'autoReplaceAudioSource': autoReplaceAudioSource,
    if (audioFallbackSourceIds != null)
      'audioFallbackSourceIds': audioFallbackSourceIds,
    'keepSyncLocalCache': keepSyncLocalCache,
    'dismissedUpdateVersion': dismissedUpdateVersion,
    'sodaSignerUrl': sodaSignerUrl,
    'sodaSignerToken': sodaSignerToken,
  };

  factory AppSettings.fromJson(Map<String, dynamic> json) {
    final legacyMonochrome = json['colorSource'] == 'monochrome';
    return AppSettings(
      downloadDirectory: json['downloadDirectory'] as String? ?? '',
      repositoryDirectory: json['repositoryDirectory'] as String? ?? '',
      preferredQuality: AudioQuality.fromId(
        json['preferredQuality'] as String?,
      ),
      maxConcurrentDownloads:
          ((json['maxConcurrentDownloads'] as num?)?.toInt() ?? 4).clamp(1, 32),
      filenameTemplate:
          json['filenameTemplate'] as String? ?? '{artist} - {title}',
      themeMode: ThemeMode.values.asNameMap()[json['themeMode']],
      uiStyle: json['uiStyle'] == UiStyle.miuix.name
          ? UiStyle.miuix
          : UiStyle.md3,
      amoledDark: json['amoledDark'] == true,
      customMonochrome: legacyMonochrome || json['customMonochrome'] == true,
      colorSource: legacyMonochrome
          ? ThemeColorSource.custom
          : ThemeColorSource.values.asNameMap()[json['colorSource']],
      customColor: switch (json['customColor']) {
        int value when value >= 0xff000000 && value <= 0xffffffff => Color(
          value,
        ),
        _ => defaultCustomColor,
      },
      kugouApiBaseUrl: json['kugouApiBaseUrl'] as String? ?? '',
      autoCreatePlaylistSubfolder:
          json['autoCreatePlaylistSubfolder'] as bool? ?? true,
      includeTranslatedLyrics: json['includeTranslatedLyrics'] as bool? ?? true,
      autoReplaceAudioSource: json['autoReplaceAudioSource'] == true,
      audioFallbackSourceIds: switch (json['audioFallbackSourceIds']) {
        final List ids => List.unmodifiable(
          ids
              .whereType<String>()
              .map((id) => id.trim())
              .where((id) => id.isNotEmpty)
              .toSet(),
        ),
        _ => null,
      },
      keepSyncLocalCache: json['keepSyncLocalCache'] as bool? ?? false,
      dismissedUpdateVersion: json['dismissedUpdateVersion'] as String? ?? '',
      sodaSignerUrl: (json['sodaSignerUrl'] as String?)?.isNotEmpty == true
          ? json['sodaSignerUrl'] as String
          : defaultSodaSignerUrl,
      sodaSignerToken: (json['sodaSignerToken'] as String?)?.isNotEmpty == true
          ? json['sodaSignerToken'] as String
          : defaultSodaSignerToken,
    );
  }
}
