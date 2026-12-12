import 'package:flutter/material.dart';

import 'audio_quality.dart';

class AppSettings {
  const AppSettings({
    this.downloadDirectory = '',
    this.repositoryDirectory = '',
    this.preferredQuality = AudioQuality.lossless,
    this.maxConcurrentDownloads = 4,
    this.filenameTemplate = '{artist} - {title} [{id}]',
    this.themeMode = ThemeMode.system,
    this.kugouApiBaseUrl = '',
    this.autoCreatePlaylistSubfolder = true,
  });

  final String downloadDirectory;
  final String repositoryDirectory;
  final AudioQuality preferredQuality;
  final int maxConcurrentDownloads;
  final String filenameTemplate;
  final ThemeMode themeMode;
  final String kugouApiBaseUrl;
  final bool autoCreatePlaylistSubfolder;

  AppSettings copyWith({
    String? downloadDirectory,
    String? repositoryDirectory,
    AudioQuality? preferredQuality,
    int? maxConcurrentDownloads,
    String? filenameTemplate,
    ThemeMode? themeMode,
    String? kugouApiBaseUrl,
    bool? autoCreatePlaylistSubfolder,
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
          ((json['maxConcurrentDownloads'] as num?)?.toInt() ?? 4).clamp(1, 8),
      filenameTemplate:
          json['filenameTemplate'] as String? ?? '{artist} - {title} [{id}]',
      themeMode: theme,
      kugouApiBaseUrl: json['kugouApiBaseUrl'] as String? ?? '',
      autoCreatePlaylistSubfolder:
          json['autoCreatePlaylistSubfolder'] as bool? ?? true,
    );
  }
}
