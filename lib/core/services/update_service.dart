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
  static const String currentVersion = '0.0.1';
  static const String authorName = '帅丘';
  static const String repoUrl = 'https://github.com/shuai9iu/music-sync';
  static const String releasesUrl =
      'https://github.com/shuai9iu/music-sync/releases';
  static const String _latestReleaseApi =
      'https://api.github.com/repos/shuai9iu/music-sync/releases/latest';

  static Future<ReleaseInfo?> checkLatestRelease() async {
    final dio = Dio(BaseOptions(
      connectTimeout: const Duration(seconds: 8),
      receiveTimeout: const Duration(seconds: 10),
      validateStatus: (s) => s != null && s < 500,
    ));
    try {
      final resp = await dio.get<dynamic>(
        _latestReleaseApi,
        options: Options(headers: {
          'Accept': 'application/vnd.github+json',
          'User-Agent': 'MusicSync/$currentVersion',
        }),
      );
      if (resp.statusCode != 200 || resp.data == null) {
        return null;
      }
      final map = resp.data is String
          ? jsonDecode(resp.data as String) as Map<String, dynamic>
          : resp.data as Map<String, dynamic>;
      final tag = map['tag_name']?.toString().trim() ?? '';
      if (tag.isEmpty) return null;
      final normalized = tag.startsWith('v') || tag.startsWith('V')
          ? tag.substring(1)
          : tag;
      final htmlUrl = map['html_url']?.toString().trim() ?? releasesUrl;
      final name = map['name']?.toString().trim() ?? tag;
      final body = map['body']?.toString().trim() ?? '';
      return ReleaseInfo(
        tagName: tag,
        version: normalized,
        name: name,
        body: body,
        htmlUrl: htmlUrl.isEmpty ? releasesUrl : htmlUrl,
        hasUpdate: isNewerVersion(normalized, currentVersion),
      );
    } catch (_) {
      return null;
    } finally {
      dio.close();
    }
  }

  static bool isNewerVersion(String remote, String local) {
    List<int> parseParts(String v) {
      final clean = v.split('+').first.split('-').first.trim();
      return clean
          .split('.')
          .map((e) => int.tryParse(e.trim()) ?? 0)
          .toList();
    }

    final r = parseParts(remote);
    final l = parseParts(local);
    final len = r.length > l.length ? r.length : l.length;
    for (var i = 0; i < len; i++) {
      final rv = i < r.length ? r[i] : 0;
      final lv = i < l.length ? l[i] : 0;
      if (rv > lv) return true;
      if (rv < lv) return false;
    }
    return false;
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
