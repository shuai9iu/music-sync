import 'package:flutter/material.dart';

import 'audio_quality.dart';

class AppSettings {
  static const String defaultSodaSignerUrl = 'https://signer.lingchuanbio.com/sign';
  static const String defaultSodaSignerToken =
      'b356ad402bc31ee9e5a99cfdbf41eaa39961a562251c3359';

  const AppSettings({
    this.downloadDirectory = '',
    this.repositoryDirectory = '',
    this.preferredQuality = AudioQuality.lossless,
    this.maxConcurrentDownloads = 4,
    this.filenameTemplate = '{artist} - {title}',
    this.themeMode = ThemeMode.system,
    this.kugouApiBaseUrl = '',
    this.autoCreatePlaylistSubfolder = true,
    this.includeTranslatedLyrics = true,
    this.autoReplaceAudioSource = false,
    this.audioFallbackSourceIds,
    this.keepSyncLocalCache = false,
    this.dismissedUpdateVersion = '',
    this.sodaSignerUrl = defaultSodaSignerUrl,
    this.sodaSignerToken = defaultSodaSignerToken,
  });

  final String downloadDirectory;
  final String repositoryDirectory;
  final AudioQuality preferredQuality;
  final int maxConcurrentDownloads;
  final String filenameTemplate;
  final ThemeMode themeMode;
  final String kugouApiBaseUrl;
  final bool autoCreatePlaylistSubfolder;
  final bool includeTranslatedLyrics;
  final bool autoReplaceAudioSource;
  final List<String>? audioFallbackSourceIds;
  final bool keepSyncLocalCache;
  final String dismissedUpdateVersion;
  final String sodaSignerUrl;
  final String sodaSignerToken;

  AppSettings copyWith({
    String? downloadDirectory,
    String? repositoryDirectory,
    AudioQuality? preferredQuality,
    int? maxConcurrentDownloads,
    String? filenameTemplate,
    ThemeMode? themeMode,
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
      themeMode: themeMode ?? this.themeMode,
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
    'themeMode': themeMode.name,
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
    final themeName = json['themeMode'] as String? ?? 'system';
    final theme = ThemeMode.values.firstWhere(
      (m) => m.name == themeName,
      orElse: () => ThemeMode.system,
    );
    return AppSettings(
      downloadDirectory: json['downloadDirectory'] as String? ?? '',
      repositoryDirectory: json['repositoryDirectory'] as String? ?? '',
      preferredQuality:
          AudioQuality.fromId(json['preferredQuality'] as String?),
      maxConcurrentDownloads:
          ((json['maxConcurrentDownloads'] as num?)?.toInt() ?? 4).clamp(1, 32),
      filenameTemplate:
          json['filenameTemplate'] as String? ?? '{artist} - {title}',
      themeMode: theme,
      kugouApiBaseUrl: json['kugouApiBaseUrl'] as String? ?? '',
      autoCreatePlaylistSubfolder:
          json['autoCreatePlaylistSubfolder'] as bool? ?? true,
      includeTranslatedLyrics: json['includeTranslatedLyrics'] as bool? ?? true,
      autoReplaceAudioSource: json['autoReplaceAudioSource'] == true,
      audioFallbackSourceIds: switch (json['audioFallbackSourceIds']) {
        final List ids => List.unmodifiable(
          ids.whereType<String>().map((id) => id.trim()).where((id) => id.isNotEmpty).toSet(),
        ),
        _ => null,
      },
      keepSyncLocalCache: json['keepSyncLocalCache'] as bool? ?? false,
      dismissedUpdateVersion:
          json['dismissedUpdateVersion'] as String? ?? '',
      sodaSignerUrl:
          (json['sodaSignerUrl'] as String?)?.isNotEmpty == true
              ? json['sodaSignerUrl'] as String
              : defaultSodaSignerUrl,
      sodaSignerToken:
          (json['sodaSignerToken'] as String?)?.isNotEmpty == true
              ? json['sodaSignerToken'] as String
              : defaultSodaSignerToken,
    );
  }
}
