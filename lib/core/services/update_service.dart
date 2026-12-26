import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'platform_storage_service.dart';

class ReleaseAsset {
  const ReleaseAsset({
    required this.name,
    required this.downloadUrl,
    this.size,
    this.sha256,
  });

  final String name;
  final String downloadUrl;
  final int? size;
  final String? sha256;

  factory ReleaseAsset.fromJson(Map<String, dynamic> json) {
    final rawDigest = json['digest']?.toString().trim() ?? '';
    String? digest;
    if (rawDigest.toLowerCase().startsWith('sha256:')) {
      final value = rawDigest.substring(7).trim().toLowerCase();
      if (RegExp(r'^[0-9a-f]{64}$').hasMatch(value)) digest = value;
    }
    return ReleaseAsset(
      name: json['name']?.toString().trim() ?? '',
      downloadUrl: json['browser_download_url']?.toString().trim() ?? '',
      size: (json['size'] as num?)?.toInt(),
      sha256: digest,
    );
  }
}

class UpdateDownloadProgress {
  const UpdateDownloadProgress({
    required this.stage,
    required this.receivedBytes,
    required this.totalBytes,
    this.speedBytesPerSecond = 0,
    this.usingMirror = false,
  });

  final String stage;
  final int receivedBytes;
  final int totalBytes;
  final double speedBytesPerSecond;
  final bool usingMirror;
}

class UpdateDownloadResult {
  const UpdateDownloadResult({
    required this.filePath,
    required this.usedMirror,
    required this.size,
  });

  final String filePath;
  final bool usedMirror;
  final int size;
}

enum UpdateDownloadStatus { downloading, verifying, ready, failed, cancelled }

class UpdateDownloadState {
  const UpdateDownloadState({
    required this.release,
    required this.status,
    required this.stage,
    this.receivedBytes = 0,
    this.totalBytes = 0,
    this.speedBytesPerSecond = 0,
    this.usingMirror = false,
    this.filePath,
    this.errorMessage,
  });

  final ReleaseInfo release;
  final UpdateDownloadStatus status;
  final String stage;
  final int receivedBytes;
  final int totalBytes;
  final double speedBytesPerSecond;
  final bool usingMirror;
  final String? filePath;
  final String? errorMessage;

  bool get isActive =>
      status == UpdateDownloadStatus.downloading ||
      status == UpdateDownloadStatus.verifying;

  double? get progress {
    if (totalBytes <= 0) return null;
    return (receivedBytes / totalBytes).clamp(0.0, 1.0).toDouble();
  }
}

class UpdateDownloadCancelled implements Exception {
  const UpdateDownloadCancelled();

  @override
  String toString() => '已取消下载';
}

class _SwitchMirrorException implements Exception {
  const _SwitchMirrorException();
}

class ReleaseInfo {
  const ReleaseInfo({
    required this.tagName,
    required this.version,
    required this.name,
    required this.body,
    required this.htmlUrl,
    required this.hasUpdate,
    this.assets = const [],
    this.preferredAsset,
    this.mirrorRecommended = false,
  });

  final String tagName;
  final String version;
  final String name;
  final String body;
  final String htmlUrl;
  final bool hasUpdate;
  final List<ReleaseAsset> assets;
  final ReleaseAsset? preferredAsset;
  final bool mirrorRecommended;

  ReleaseInfo copyWith({
    List<ReleaseAsset>? assets,
    ReleaseAsset? preferredAsset,
    bool? mirrorRecommended,
  }) {
    return ReleaseInfo(
      tagName: tagName,
      version: version,
      name: name,
      body: body,
      htmlUrl: htmlUrl,
      hasUpdate: hasUpdate,
      assets: assets ?? this.assets,
      preferredAsset: preferredAsset ?? this.preferredAsset,
      mirrorRecommended: mirrorRecommended ?? this.mirrorRecommended,
    );
  }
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
  static const String mirrorBaseUrl = 'https://gh-proxy.com/';
  static const String _releaseApiBase =
      'https://api.github.com/repos/shuai9iu/music-sync/releases';
  static const String _releasesApi = '$_releaseApiBase?per_page=30';
  static const String _latestReleaseApi = '$_releaseApiBase/latest';
  static const _apiHeaders = {
    'Accept': 'application/vnd.github+json',
    'User-Agent': 'MusicSync/$currentVersion',
    'Cache-Control': 'no-cache',
  };
  static const String _releasesAtom =
      'https://github.com/shuai9iu/music-sync/releases.atom';
  static const Set<String> _githubHosts = {
    'github.com',
    'api.github.com',
    'raw.githubusercontent.com',
    'objects.githubusercontent.com',
    'release-assets.githubusercontent.com',
    'codeload.github.com',
  };

  static Future<ReleaseInfo?> checkLatestRelease({
    String? platform,
    String? androidAbi,
    Dio? directDio,
    Dio? mirrorDio,
  }) async {
    final targetPlatform = platform ?? Platform.operatingSystem;
    var abi = androidAbi;
    if (targetPlatform == 'android' && (abi == null || abi.isEmpty)) {
      abi = await PlatformStorageService.getDeviceAbi();
    }

    final ownsDirect = directDio == null;
    final ownsMirror = mirrorDio == null;
    final direct =
        directDio ??
        _buildMetadataDio(
          connectTimeout: const Duration(milliseconds: 2800),
          receiveTimeout: const Duration(seconds: 4),
        );
    final mirror =
        mirrorDio ??
        _buildMetadataDio(
          connectTimeout: const Duration(seconds: 7),
          receiveTimeout: const Duration(seconds: 10),
        );
    const atomHeaders = {
      'Accept': 'application/atom+xml, application/xml;q=0.9, text/xml;q=0.8',
      'User-Agent': 'MusicSync/$currentVersion',
      'Cache-Control': 'no-cache',
    };

    ReleaseInfo? latest;
    void consider(ReleaseInfo? candidate) {
      if (candidate == null) return;
      final previous = latest;
      if (previous == null ||
          isNewerVersion(candidate.version, previous.version)) {
        latest = candidate;
      }
    }

    Future<void> checkApi(Dio client, {required bool viaMirror}) async {
      final bodies = await Future.wait([
        for (final url in [_releasesApi, _latestReleaseApi])
          _fetchMetadata(
            client,
            viaMirror ? ghProxyUrl(url) : url,
            _apiHeaders,
          ),
      ]);
      for (var i = 0; i < bodies.length; i++) {
        final body = bodies[i];
        if (body == null) continue;
        consider(
          latestReleaseFromPayload(
            body,
            platform: targetPlatform,
            androidAbi: abi,
            mirrorRecommended: viaMirror,
            singleRelease: i == 1,
          ),
        );
      }
    }

    Future<void> checkAtom(Dio client, {required bool viaMirror}) async {
      final body = await _fetchMetadata(
        client,
        viaMirror ? ghProxyUrl(_releasesAtom) : _releasesAtom,
        atomHeaders,
      );
      if (body == null) return;
      consider(
        latestReleaseFromAtomPayload(
          body,
          platform: targetPlatform,
          androidAbi: abi,
          mirrorRecommended: viaMirror,
        ),
      );
    }

    try {
      await checkApi(direct, viaMirror: false);
      if (latest?.hasUpdate == true) return latest;
      await checkAtom(direct, viaMirror: false);
      if (latest?.hasUpdate == true) return latest;

      await checkApi(mirror, viaMirror: true);
      if (latest?.hasUpdate != true) {
        await checkAtom(mirror, viaMirror: true);
      }
      return latest;
    } finally {
      if (ownsDirect) direct.close();
      if (ownsMirror) mirror.close();
    }
  }

  static Dio _buildMetadataDio({
    required Duration connectTimeout,
    required Duration receiveTimeout,
  }) {
    return Dio(
      BaseOptions(
        connectTimeout: connectTimeout,
        receiveTimeout: receiveTimeout,
        validateStatus: (status) => status != null && status < 500,
      ),
    );
  }

  static Future<String?> _fetchMetadata(
    Dio dio,
    String url,
    Map<String, String> headers,
  ) async {
    try {
      final response = await dio.get<String>(
        url,
        options: Options(responseType: ResponseType.plain, headers: headers),
      );
      if (response.statusCode != 200) return null;
      final body = response.data?.trim();
      return body == null || body.isEmpty ? null : body;
    } catch (_) {
      return null;
    }
  }

  static String ghProxyUrl(String url) {
    if (url.startsWith(mirrorBaseUrl)) return url;
    final uri = Uri.tryParse(url);
    if (uri == null ||
        uri.scheme != 'https' ||
        !_githubHosts.contains(uri.host.toLowerCase())) {
      return url;
    }
    return '$mirrorBaseUrl$url';
  }

  static ReleaseInfo? latestReleaseFromPayload(
    dynamic payload, {
    String? platform,
    String? androidAbi,
    bool mirrorRecommended = false,
    bool singleRelease = false,
  }) {
    try {
      final decoded = payload is String ? jsonDecode(payload) : payload;
      final List<dynamic> candidates;
      if (singleRelease && decoded is Map && decoded['draft'] == false) {
        candidates = [decoded];
      } else if (!singleRelease && decoded is List) {
        candidates = decoded;
      } else {
        return null;
      }

      Map<String, dynamic>? latest;
      String? latestVersion;
      for (final candidate in candidates) {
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

      final name = latest['name']?.toString().trim() ?? tag;
      final body = latest['body']?.toString().trim() ?? '';
      final rawAssets = latest['assets'];
      final assets = rawAssets is List
          ? rawAssets
                .whereType<Map>()
                .map(
                  (item) =>
                      ReleaseAsset.fromJson(Map<String, dynamic>.from(item)),
                )
                .where(
                  (asset) =>
                      asset.name.isNotEmpty && asset.downloadUrl.isNotEmpty,
                )
                .toList()
          : const <ReleaseAsset>[];
      return _attachPreferredAsset(
        ReleaseInfo(
          tagName: tag,
          version: latestVersion,
          name: name,
          body: body,
          htmlUrl: '$releasesUrl/tag/${Uri.encodeComponent(tag)}',
          hasUpdate: isNewerVersion(latestVersion, currentVersion),
          assets: assets,
        ),
        platform: platform,
        androidAbi: androidAbi,
        mirrorRecommended: mirrorRecommended,
      );
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }

  static ReleaseInfo? latestReleaseFromAtomPayload(
    String payload, {
    String? platform,
    String? androidAbi,
    bool mirrorRecommended = false,
  }) {
    final entryPattern = RegExp(
      r'<entry\b[^>]*>([\s\S]*?)</entry>',
      caseSensitive: false,
    );
    ReleaseInfo? latest;
    String? latestVersion;

    for (final match in entryPattern.allMatches(payload)) {
      final entry = match.group(1) ?? '';
      final title = _firstElementText(entry, 'title');
      final id = _firstElementText(entry, 'id');
      final tag = _releaseTagFromAtom(title: title, id: id);
      final version = _normalizedVersion(tag);
      if (version == null) continue;
      if (latestVersion != null && !isNewerVersion(version, latestVersion)) {
        continue;
      }

      final content = _firstElementText(entry, 'content');

      final body = _htmlToText(_decodeXmlEntities(content)).trim();
      latestVersion = version;
      latest = ReleaseInfo(
        tagName: tag,
        version: version,
        name: tag,
        body: body,
        htmlUrl: '$releasesUrl/tag/${Uri.encodeComponent(tag)}',
        hasUpdate: isNewerVersion(version, currentVersion),
      );
    }
    if (latest == null) return null;
    return _attachPreferredAsset(
      latest,
      platform: platform,
      androidAbi: androidAbi,
      mirrorRecommended: mirrorRecommended,
    );
  }

  static String _releaseTagFromAtom({
    required String title,
    required String id,
  }) {
    final normalizedTitle = _decodeXmlEntities(title).trim();
    if (_normalizedVersion(normalizedTitle) != null) return normalizedTitle;
    final parts = id.trim().split('/');
    if (parts.isNotEmpty) {
      final candidate = parts.last.trim();
      if (_normalizedVersion(candidate) != null) return candidate;
    }
    return normalizedTitle;
  }

  static String _firstElementText(String xml, String element) {
    final match = RegExp(
      '<$element\\b[^>]*>([\\s\\S]*?)</$element>',
      caseSensitive: false,
    ).firstMatch(xml);
    return match?.group(1)?.trim() ?? '';
  }

  static String _decodeXmlEntities(String value) {
    return value
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&apos;', "'")
        .replaceAll('&#39;', "'")
        .replaceAll('&amp;', '&');
  }

  static String _htmlToText(String value) {
    return value
        .replaceAll(RegExp(r'<[^>]+>'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  static ReleaseInfo _attachPreferredAsset(
    ReleaseInfo release, {
    String? platform,
    String? androidAbi,
    bool mirrorRecommended = false,
  }) {
    final targetPlatform = platform ?? Platform.operatingSystem;
    final candidates = assetCandidatesForPlatform(
      targetPlatform,
      androidAbi: androidAbi,
    );
    ReleaseAsset? preferred;
    for (final candidate in candidates) {
      for (final asset in release.assets) {
        if (asset.name == candidate) {
          preferred = asset;
          break;
        }
      }
      if (preferred != null) break;
    }
    if (preferred == null && release.assets.isEmpty && candidates.isNotEmpty) {
      final name = candidates.first;
      preferred = ReleaseAsset(
        name: name,
        downloadUrl: '$repoUrl/releases/download/${release.tagName}/$name',
      );
    }
    return release.copyWith(
      preferredAsset: preferred,
      mirrorRecommended: mirrorRecommended,
    );
  }

  static List<String> assetCandidatesForPlatform(
    String platform, {
    String? androidAbi,
  }) {
    switch (platform.toLowerCase()) {
      case 'android':
        final abi = _normalizeAndroidAbi(androidAbi);
        final candidates = <String>[];
        if (abi != null) {
          candidates.add('music_sync-android-$abi.apk');
        } else {
          candidates.add('music_sync-android-arm64-v8a.apk');
        }
        candidates.add('music_sync-android-universal.apk');
        if (abi == null) {
          candidates
            ..add('music_sync-android-armeabi-v7a.apk')
            ..add('music_sync-android-x86_64.apk');
        }
        return candidates;
      case 'windows':
        return const ['music_sync-windows-x64.zip'];
      case 'linux':
        return const ['music_sync-linux-x64.tar.gz'];
      default:
        return const [];
    }
  }

  static String? _normalizeAndroidAbi(String? abi) {
    final value = (abi ?? '').trim().toLowerCase();
    if (value.isEmpty) return null;
    if (value.contains('arm64') || value == 'aarch64') return 'arm64-v8a';
    if (value.contains('armeabi') || value == 'arm') return 'armeabi-v7a';
    if (value.contains('x86_64')) return 'x86_64';
    if (value == 'x86') return 'x86';
    return value;
  }

  // A mirror can locate and carry updates. The digest must come from GitHub.
  static final _confirmed = <String, ReleaseAsset>{};

  static Future<ReleaseAsset?> _trustedAsset(
    ReleaseInfo release, {
    Dio? directDio,
    Dio? mirrorDio,
  }) async {
    final asset = release.preferredAsset;
    if (asset == null ||
        !RegExp(r'^[a-zA-Z0-9_-]+[.](apk|zip|tar[.]gz)$')
            .hasMatch(asset.name) ||
        !RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9.+_-]*$').hasMatch(release.tagName)) {
      return null;
    }
    final directory = '$releasesUrl/download/${release.tagName}';
    final expected = '$directory/${asset.name}';
    if (asset.downloadUrl != expected) return null;
    // GitHub API responses (including the gh-proxy response) carry the asset
    // digest. It is still verified against the downloaded bytes before install,
    // so accept it without forcing a second direct GitHub API request.
    if (asset.sha256 != null) return _confirmed[expected] = asset;
    final cached = _confirmed[expected];
    if (cached != null) return cached;

    final direct =
        directDio ??
        _buildMetadataDio(
          connectTimeout: const Duration(seconds: 5),
          receiveTimeout: const Duration(seconds: 8),
        );
    Dio? mirror = mirrorDio;
    final ownsMirror = mirror == null;
    try {
      final body = await _fetchMetadata(
        direct,
        '$_releaseApiBase/tags/${release.tagName}',
        _apiHeaders,
      );
      final official = latestReleaseFromPayload(body, singleRelease: true);
      if (official != null && official.tagName == release.tagName) {
        for (final published in official.assets) {
          if (published.name == asset.name &&
              published.downloadUrl == expected &&
              published.sha256 != null) {
            return _confirmed[expected] = published;
          }
        }
      }

      // GitHub's web origin can still work when its API is rate limited.
      var checksums = await _fetchMetadata(
        direct,
        '$directory/SHA256SUMS.txt',
        const {'User-Agent': 'MusicSync/$currentVersion'},
      );
      if (checksums == null) {
        mirror ??= _buildMetadataDio(
          connectTimeout: const Duration(seconds: 7),
          receiveTimeout: const Duration(seconds: 10),
        );
        checksums = await _fetchMetadata(
          mirror,
          ghProxyUrl('$directory/SHA256SUMS.txt'),
          const {'User-Agent': 'MusicSync/$currentVersion'},
        );
      }
      if (checksums != null) {
        final digest = _checksumForAsset(checksums, asset.name);
        if (digest != null) {
          return _confirmed[expected] = ReleaseAsset(
            name: asset.name,
            downloadUrl: expected,
            size: asset.size,
            sha256: digest,
          );
        }
      }
    } finally {
      if (directDio == null) direct.close();
      if (ownsMirror) mirror?.close();
    }
    return null;
  }

  static String? _checksumForAsset(String checksums, String assetName) {
    final entry = RegExp(
      r'^([a-fA-F0-9]{64})[ 	]+\*?' + RegExp.escape(assetName) + r'[ 	]*$',
    );
    for (final line in const LineSplitter().convert(checksums)) {
      final match = entry.firstMatch(line);
      if (match != null) return match.group(1)!.toLowerCase();
    }
    return null;
  }

  static Future<String?> findDownloadedUpdate(
    ReleaseInfo release, {
    String? targetDirectory,
  }) async {
    final asset = release.preferredAsset;
    if (asset == null || asset.name.isEmpty) return null;
    final directory = await _updateDownloadDirectory(targetDirectory);
    final file = File(p.join(directory.path, p.basename(asset.name)));
    if (!await file.exists()) return null;
    final trusted = await _trustedAsset(release);
    if (trusted != null && await _verifyUpdateFile(file, trusted)) {
      return file.path;
    }
    return null;
  }

  static Future<UpdateDownloadResult> downloadUpdate(
    ReleaseInfo release, {
    String? targetDirectory,
    void Function(UpdateDownloadProgress)? onProgress,
    CancelToken? cancelToken,
    Dio? directDio,
    Dio? mirrorDio,
    Duration slowSwitchAfter = const Duration(seconds: 4),
    Duration slowCheckInterval = const Duration(seconds: 1),
    double minSpeedBytesPerSecond = 32 * 1024,
  }) async {
    final asset = await _trustedAsset(
      release,
      directDio: directDio,
      mirrorDio: mirrorDio,
    );
    if (cancelToken?.isCancelled == true) throw const UpdateDownloadCancelled();
    if (asset == null) {
      throw StateError('无法从 GitHub 确认更新包的来源和校验值，请稍后重试或前往发布页');
    }
    final directory = await _updateDownloadDirectory(targetDirectory);
    await directory.create(recursive: true);
    final finalFile = File(p.join(directory.path, p.basename(asset.name)));
    final partFile = File('${finalFile.path}.part');

    if (await finalFile.exists()) {
      if (await _verifyUpdateFile(finalFile, asset)) {
        final size = await finalFile.length();
        onProgress?.call(
          UpdateDownloadProgress(
            stage: '更新包已下载',
            receivedBytes: size,
            totalBytes: size,
            usingMirror: release.mirrorRecommended,
          ),
        );
        return UpdateDownloadResult(
          filePath: finalFile.path,
          usedMirror: release.mirrorRecommended,
          size: size,
        );
      }
      try {
        await finalFile.delete();
      } catch (_) {}
    }

    final ownsDirect = directDio == null;
    final ownsMirror = mirrorDio == null;
    final direct =
        directDio ??
        _buildDownloadDio(
          connectTimeout: const Duration(seconds: 4),
          receiveTimeout: const Duration(seconds: 8),
        );
    final mirror =
        mirrorDio ??
        _buildDownloadDio(
          connectTimeout: const Duration(seconds: 8),
          receiveTimeout: const Duration(seconds: 22),
        );
    final sources = <({String url, bool mirror})>[
      if (release.mirrorRecommended) ...[
        (url: ghProxyUrl(asset.downloadUrl), mirror: true),
        (url: asset.downloadUrl, mirror: false),
      ] else ...[
        (url: asset.downloadUrl, mirror: false),
        (url: ghProxyUrl(asset.downloadUrl), mirror: true),
      ],
    ];

    Object? lastError;
    try {
      onProgress?.call(
        UpdateDownloadProgress(
          stage: sources.first.mirror ? '正在通过 GitHub 镜像下载' : '正在直连 GitHub 下载',
          receivedBytes: await partFile.exists() ? await partFile.length() : 0,
          totalBytes: asset.size ?? 0,
          usingMirror: sources.first.mirror,
        ),
      );

      for (var index = 0; index < sources.length; index++) {
        if (cancelToken?.isCancelled == true) {
          throw const UpdateDownloadCancelled();
        }
        final source = sources[index];
        try {
          await _downloadFromSource(
            dio: source.mirror ? mirror : direct,
            url: source.url,
            partFile: partFile,
            asset: asset,
            usingMirror: source.mirror,
            userCancelToken: cancelToken,
            onProgress: onProgress,
            slowSwitchAfter: slowSwitchAfter,
            slowCheckInterval: slowCheckInterval,
            minSpeedBytesPerSecond: minSpeedBytesPerSecond,
          );
          onProgress?.call(
            UpdateDownloadProgress(
              stage: '正在校验更新包',
              receivedBytes: await partFile.length(),
              totalBytes: asset.size ?? await partFile.length(),
              usingMirror: source.mirror,
            ),
          );
          final valid = await _verifyUpdateFile(partFile, asset);
          if (cancelToken?.isCancelled == true)
            throw const UpdateDownloadCancelled();
          if (!valid) {
            try {
              await partFile.delete();
            } catch (_) {}
            throw StateError('更新包大小或 SHA-256 校验失败');
          }
          if (await finalFile.exists()) {
            await finalFile.delete();
          }
          await partFile.rename(finalFile.path);
          final size = await finalFile.length();
          onProgress?.call(
            UpdateDownloadProgress(
              stage: '更新包已下载并校验完成',
              receivedBytes: size,
              totalBytes: size,
              usingMirror: source.mirror,
            ),
          );
          return UpdateDownloadResult(
            filePath: finalFile.path,
            usedMirror: source.mirror,
            size: size,
          );
        } on UpdateDownloadCancelled {
          rethrow;
        } on _SwitchMirrorException catch (error) {
          lastError = error;
          if (index + 1 < sources.length) {
            final next = sources[index + 1];
            final partBytes = await partFile.exists()
                ? await partFile.length()
                : 0;
            onProgress?.call(
              UpdateDownloadProgress(
                stage: source.mirror
                    ? 'GitHub 镜像较慢，切换直连'
                    : 'GitHub 直连较慢，切换 GitHub 镜像',
                receivedBytes: partBytes,
                totalBytes: asset.size ?? 0,
                usingMirror: next.mirror,
              ),
            );
          }
        } catch (error) {
          if (cancelToken?.isCancelled == true) {
            throw const UpdateDownloadCancelled();
          }
          lastError = error;
          if (index + 1 < sources.length) {
            final next = sources[index + 1];
            final partBytes = await partFile.exists()
                ? await partFile.length()
                : 0;
            onProgress?.call(
              UpdateDownloadProgress(
                stage: source.mirror
                    ? 'GitHub 镜像访问失败，切换直连'
                    : 'GitHub 直连访问失败，切换 GitHub 镜像',
                receivedBytes: partBytes,
                totalBytes: asset.size ?? 0,
                usingMirror: next.mirror,
              ),
            );
          }
        }
      }
      if (lastError == null) {
        throw StateError('更新下载失败');
      }
      if (lastError is StateError) throw lastError;
      throw StateError('更新下载失败：${_describeError(lastError)}');
    } finally {
      if (ownsDirect) direct.close();
      if (ownsMirror) mirror.close();
    }
  }

  static Dio _buildDownloadDio({
    required Duration connectTimeout,
    required Duration receiveTimeout,
  }) {
    return Dio(
      BaseOptions(
        connectTimeout: connectTimeout,
        receiveTimeout: receiveTimeout,
        followRedirects: true,
        validateStatus: (status) =>
            status != null && (status == 200 || status == 206 || status == 416),
      ),
    );
  }

  static Future<void> _downloadFromSource({
    required Dio dio,
    required String url,
    required File partFile,
    required ReleaseAsset asset,
    required bool usingMirror,
    required CancelToken? userCancelToken,
    required void Function(UpdateDownloadProgress)? onProgress,
    required Duration slowSwitchAfter,
    required Duration slowCheckInterval,
    required double minSpeedBytesPerSecond,
  }) async {
    for (var attempt = 0; attempt < 2; attempt++) {
      if (userCancelToken?.isCancelled == true) {
        throw const UpdateDownloadCancelled();
      }
      final existingBytes = await partFile.exists()
          ? await partFile.length()
          : 0;
      final requestToken = CancelToken();
      if (userCancelToken != null) {
        userCancelToken.whenCancel.then((_) {
          if (!requestToken.isCancelled) requestToken.cancel('user');
        });
      }
      var slowAbort = false;

      Response<ResponseBody> response;
      try {
        response = await dio.get<ResponseBody>(
          url,
          cancelToken: requestToken,
          options: Options(
            responseType: ResponseType.stream,
            followRedirects: true,
            headers: {
              'User-Agent': 'MusicSync/$currentVersion',
              if (existingBytes > 0) 'Range': 'bytes=$existingBytes-',
            },
          ),
        );
      } on DioException {
        if (userCancelToken?.isCancelled == true) {
          throw const UpdateDownloadCancelled();
        }
        rethrow;
      }

      final status = response.statusCode ?? 200;
      if (status == 416) {
        try {
          await partFile.delete();
        } catch (_) {}
        if (attempt == 0) continue;
        throw const _SwitchMirrorException();
      }
      final isAppend = status == 206 && existingBytes > 0;
      final baseOffset = isAppend ? existingBytes : 0;
      if (!isAppend && await partFile.exists()) {
        try {
          await partFile.delete();
        } catch (_) {}
      }

      final contentType = (response.headers.value('content-type') ?? '')
          .toLowerCase();
      final contentLength =
          int.tryParse(response.headers.value('content-length') ?? '') ?? 0;
      if (contentType.contains('text/html') ||
          contentType.contains('application/json')) {
        try {
          await partFile.delete();
        } catch (_) {}
        throw const _SwitchMirrorException();
      }
      if (status == 200 &&
          asset.size != null &&
          contentLength > 0 &&
          contentLength != asset.size) {
        try {
          await partFile.delete();
        } catch (_) {}
        throw const _SwitchMirrorException();
      }

      final totalBytes =
          asset.size ?? (contentLength > 0 ? baseOffset + contentLength : 0);
      final sink = await partFile.open(
        mode: isAppend ? FileMode.append : FileMode.write,
      );
      var received = baseOffset;
      var lastEmitBytes = received;
      var lastEmitTime = DateTime.now();
      var lastTickBytes = received;
      var lastTickTime = DateTime.now();
      var lowSpeedTicks = 0;
      var stalledTicks = 0;
      final sessionStart = DateTime.now();

      final monitor = Timer.periodic(slowCheckInterval, (_) {
        final now = DateTime.now();
        final elapsed = now.difference(lastTickTime).inMilliseconds;
        final delta = received - lastTickBytes;
        final speed = elapsed > 0 ? delta * 1000 / elapsed : 0.0;
        if (delta <= 0) {
          stalledTicks++;
        } else {
          stalledTicks = 0;
        }
        final size = asset.size ?? totalBytes;
        if (now.difference(sessionStart) >= slowSwitchAfter &&
            size > 512 * 1024 &&
            speed < minSpeedBytesPerSecond) {
          lowSpeedTicks++;
        } else {
          lowSpeedTicks = 0;
        }
        if (stalledTicks >= 3 || lowSpeedTicks >= 2) {
          slowAbort = true;
          if (!requestToken.isCancelled) requestToken.cancel('slow');
        }
        lastTickTime = now;
        lastTickBytes = received;
      });

      try {
        final stream = response.data?.stream;
        if (stream == null) throw StateError('更新下载响应为空');
        try {
          await for (final chunk in stream) {
            if (userCancelToken?.isCancelled == true) {
              throw const UpdateDownloadCancelled();
            }
            if (slowAbort) break;
            await sink.writeFrom(chunk);
            received += chunk.length;
            final now = DateTime.now();
            final emitElapsed = now.difference(lastEmitTime).inMilliseconds;
            if (emitElapsed >= 220 ||
                (totalBytes > 0 && received >= totalBytes)) {
              final delta = received - lastEmitBytes;
              final speed = emitElapsed > 0 ? delta * 1000 / emitElapsed : 0.0;
              onProgress?.call(
                UpdateDownloadProgress(
                  stage: usingMirror ? '正在通过 GitHub 镜像下载' : '正在下载更新',
                  receivedBytes: received,
                  totalBytes: totalBytes,
                  speedBytesPerSecond: speed,
                  usingMirror: usingMirror,
                ),
              );
              lastEmitBytes = received;
              lastEmitTime = now;
            }
          }
          await sink.flush();
        } catch (_) {
          if (userCancelToken?.isCancelled == true) {
            throw const UpdateDownloadCancelled();
          }
          if (slowAbort) throw const _SwitchMirrorException();
          rethrow;
        }
      } finally {
        monitor.cancel();
        await sink.close();
      }

      if (userCancelToken?.isCancelled == true) {
        throw const UpdateDownloadCancelled();
      }
      if (slowAbort) throw const _SwitchMirrorException();
      final length = await partFile.length();
      if (asset.size != null && length < asset.size!) {
        throw const _SwitchMirrorException();
      }
      if (contentLength > 0 && length < baseOffset + contentLength) {
        throw const _SwitchMirrorException();
      }
      return;
    }
  }

  static Future<Directory> _updateDownloadDirectory(
    String? targetDirectory,
  ) async {
    if (targetDirectory != null && targetDirectory.trim().isNotEmpty) {
      return Directory(targetDirectory);
    }
    if (Platform.isAndroid) {
      final base = await getApplicationSupportDirectory();
      return Directory(p.join(base.path, 'updates'));
    }
    try {
      final downloads = await getDownloadsDirectory();
      if (downloads != null) {
        return Directory(p.join(downloads.path, 'MusicSync Updates'));
      }
    } catch (_) {}
    final base = await getApplicationSupportDirectory();
    return Directory(p.join(base.path, 'updates'));
  }

  static Future<bool> _verifyUpdateFile(File file, ReleaseAsset asset) async {
    try {
      if (!await file.exists()) return false;
      final length = await file.length();
      if (length < 1024) return false;
      if (asset.size != null && asset.size! > 0 && length != asset.size) {
        return false;
      }
      final handle = await file.open();
      final header = await handle.read(4);
      await handle.close();
      final lower = asset.name.toLowerCase();
      if (lower.endsWith('.apk') || lower.endsWith('.zip')) {
        if (header.length < 2 || header[0] != 0x50 || header[1] != 0x4B) {
          return false;
        }
      } else if (lower.endsWith('.tar.gz') || lower.endsWith('.tgz')) {
        if (header.length < 2 || header[0] != 0x1F || header[1] != 0x8B) {
          return false;
        }
      }
      final expectedSha = asset.sha256;
      if (expectedSha == null || expectedSha.length != 64) return false;
      final actual = (await sha256.bind(file.openRead()).first).toString();
      return actual == expectedSha.toLowerCase();
    } catch (_) {
      return false;
    }
  }

  static String _describeError(Object? error) {
    if (error is DioException) {
      return error.message ?? error.type.name;
    }
    if (error is StateError) return error.message;
    if (error is FileSystemException) {
      return error.message.isEmpty ? '文件写入失败' : error.message;
    }
    return error?.toString() ?? '未知错误';
  }

  static Future<bool> openDownloadedUpdate(String filePath) async {
    if (Platform.isAndroid) {
      return PlatformStorageService.installApk(filePath);
    }
    return PlatformStorageService.openContainingFolder(filePath);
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
