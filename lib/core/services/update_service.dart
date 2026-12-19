import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import 'platform_storage_service.dart';

class ReleaseInfo {
  const ReleaseInfo({
    required this.tagName,
    required this.version,
    required this.name,
    required this.body,
    required this.htmlUrl,
    required this.hasUpdate,
  });

  final String tagName;
  final String version;
  final String name;
  final String body;
  final String htmlUrl;
  final bool hasUpdate;
}

class UpdateService {
  static const String currentVersion = String.fromEnvironment(
    'FLUTTER_BUILD_NAME',
    defaultValue: '0.0.0',
  );
  static const String authorName = '帅丘';
  static const String repoUrl = 'https://github.com/shuai9iu/music-sync';
  static const String releasesUrl =
      'https://github.com/shuai9iu/music-sync/releases';
  static const String _releasesApi =
      'https://api.github.com/repos/shuai9iu/music-sync/releases?per_page=100';

  static Future<ReleaseInfo?> checkLatestRelease() async {
    final dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 8),
        receiveTimeout: const Duration(seconds: 10),
        validateStatus: (s) => s != null && s < 500,
      ),
    );
    try {
      final resp = await dio.get<dynamic>(
        _releasesApi,
        options: Options(
          headers: {
            'Accept': 'application/vnd.github+json',
            'User-Agent': 'MusicSync/$currentVersion',
          },
        ),
      );
      if (resp.statusCode != 200 || resp.data == null) return null;
      return latestReleaseFromPayload(resp.data);
    } catch (_) {
      return null;
    } finally {
      dio.close();
    }
  }

  static ReleaseInfo? latestReleaseFromPayload(dynamic payload) {
    try {
      final decoded = payload is String ? jsonDecode(payload) : payload;
      if (decoded is! List) return null;

      Map<String, dynamic>? latest;
      String? latestVersion;
      for (final candidate in decoded) {
        if (candidate is! Map || candidate['draft'] == true) continue;
        final tag = candidate['tag_name']?.toString().trim() ?? '';
        final version = _normalizedVersion(tag);
        if (version == null) continue;
        if (latestVersion == null || isNewerVersion(version, latestVersion)) {
          latest = Map<String, dynamic>.from(candidate);
          latestVersion = version;
        }
      }
      if (latest == null || latestVersion == null) return null;

      final tag = latest['tag_name']?.toString().trim() ?? '';
      final htmlUrl = latest['html_url']?.toString().trim() ?? releasesUrl;
      final name = latest['name']?.toString().trim() ?? tag;
      final body = latest['body']?.toString().trim() ?? '';
      return ReleaseInfo(
        tagName: tag,
        version: latestVersion,
        name: name,
        body: body,
        htmlUrl: htmlUrl.isEmpty ? releasesUrl : htmlUrl,
        hasUpdate: isNewerVersion(latestVersion, currentVersion),
      );
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }

  static String? _normalizedVersion(String version) {
    final normalized = version.replaceFirst(RegExp(r'^[vV]'), '');
    return _parseVersion(normalized) == null ? null : normalized;
  }

  static ({List<int> core, List<String> prerelease})? _parseVersion(
    String version,
  ) {
    final clean = version.trim().split('+').first;
    final separator = clean.indexOf('-');
    final core = separator == -1 ? clean : clean.substring(0, separator);
    final prerelease = separator == -1
        ? const <String>[]
        : clean.substring(separator + 1).split('.');
    if (core.isEmpty || prerelease.any((part) => part.isEmpty)) return null;
    final coreParts = core.split('.');
    if (coreParts.any((part) => int.tryParse(part) == null)) return null;
    if (prerelease.any((part) => !RegExp(r'^[0-9A-Za-z-]+$').hasMatch(part))) {
      return null;
    }
    return (core: coreParts.map(int.parse).toList(), prerelease: prerelease);
  }

  static bool isNewerVersion(String remote, String local) {
    final remoteVersion = _parseVersion(remote);
    final localVersion = _parseVersion(local);
    if (remoteVersion == null || localVersion == null) return false;

    final coreLength = remoteVersion.core.length > localVersion.core.length
        ? remoteVersion.core.length
        : localVersion.core.length;
    for (var index = 0; index < coreLength; index++) {
      final remotePart = index < remoteVersion.core.length
          ? remoteVersion.core[index]
          : 0;
      final localPart = index < localVersion.core.length
          ? localVersion.core[index]
          : 0;
      if (remotePart != localPart) return remotePart > localPart;
    }

    final remotePrerelease = remoteVersion.prerelease;
    final localPrerelease = localVersion.prerelease;
    if (remotePrerelease.isEmpty || localPrerelease.isEmpty) {
      return remotePrerelease.isEmpty && localPrerelease.isNotEmpty;
    }
    final prereleaseLength = remotePrerelease.length > localPrerelease.length
        ? remotePrerelease.length
        : localPrerelease.length;
    for (var index = 0; index < prereleaseLength; index++) {
      if (index >= remotePrerelease.length) return false;
      if (index >= localPrerelease.length) return true;
      final comparison = _comparePrereleaseIdentifiers(
        remotePrerelease[index],
        localPrerelease[index],
      );
      if (comparison != 0) return comparison > 0;
    }
    return false;
  }

  static int _comparePrereleaseIdentifiers(String remote, String local) {
    final remoteNumber = int.tryParse(remote);
    final localNumber = int.tryParse(local);
    if (remoteNumber != null && localNumber != null) {
      return remoteNumber.compareTo(localNumber);
    }
    if (remoteNumber != null) return -1;
    if (localNumber != null) return 1;
    return remote.compareTo(local);
  }

  static Future<bool> openExternalUrl(String url) async {
    if (kIsWeb) return false;
    try {
      if (Platform.isAndroid) {
        return await PlatformStorageService.openUrl(url);
      }
      if (Platform.isLinux) {
        await Process.start('xdg-open', [url]);
        return true;
      }
      if (Platform.isWindows) {
        await Process.start('cmd', ['/c', 'start', '', url]);
        return true;
      }
      if (Platform.isMacOS) {
        await Process.start('open', [url]);
        return true;
      }
    } catch (_) {}
    return false;
  }
}
