import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/app/app_state.dart';
import 'package:music_sync/core/models/app_settings.dart';
import 'package:music_sync/core/services/config_store.dart';
import 'package:music_sync/core/services/update_service.dart';

class _StubHttpAdapter implements HttpClientAdapter {
  _StubHttpAdapter(this.handler);

  final Future<ResponseBody> Function(RequestOptions options) handler;
  final List<RequestOptions> requests = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    requests.add(options);
    return handler(options);
  }

  @override
  void close({bool force = false}) {}
}

Dio _metadataDio(_StubHttpAdapter adapter) {
  final dio = Dio(
    BaseOptions(validateStatus: (status) => status != null && status < 500),
  );
  dio.httpClientAdapter = adapter;
  return dio;
}

Dio _downloadDio(_StubHttpAdapter adapter) {
  final dio = Dio(
    BaseOptions(
      validateStatus: (status) =>
          status == 200 || status == 206 || status == 416,
    ),
  );
  dio.httpClientAdapter = adapter;
  return dio;
}

ReleaseAsset _assetFromBytes(
  String name,
  Uint8List bytes, {
  String url = 'https://github.com/shuai9iu/music-sync/releases/download/v9.9.9/music_sync-android-arm64-v8a.apk',
}) {
  return ReleaseAsset(
    name: name,
    downloadUrl: url,
    size: bytes.length,
    sha256: sha256.convert(bytes).toString(),
  );
}

void main() {
  test('stable 0.0.6 supersedes beta 13 and selects the signed APK', () {
    final release = UpdateService.latestReleaseFromPayload(
      [
        {
          'tag_name': 'v0.0.6-beta.13',
          'prerelease': true,
          'assets': <Map<String, Object>>[],
        },
        {
          'tag_name': 'v0.0.6',
          'draft': false,
          'prerelease': false,
          'assets': [
            {
              'name': 'music_sync-android-arm64-v8a.apk',
              'browser_download_url': 'https://github.com/shuai9iu/music-sync/releases/download/v0.0.6/music_sync-android-arm64-v8a.apk',
              'size': 100,
              'digest': 'sha256:${List.filled(64, 'a').join()}',
            },
          ],
        },
      ],
      platform: 'android',
      androidAbi: 'arm64-v8a',
    );
    expect(UpdateService.isNewerVersion('0.0.6', '0.0.6-beta.13'), isTrue);
    expect(release?.tagName, 'v0.0.6');
    expect(release?.version, '0.0.6');
    expect(release?.hasUpdate, isFalse);
    expect(release?.preferredAsset?.name, 'music_sync-android-arm64-v8a.apk');
    expect(release?.preferredAsset?.sha256, List.filled(64, 'a').join());
  });

  test('gh-proxy rewrites GitHub URLs and leaves other hosts alone', () {
    expect(
      UpdateService.ghProxyUrl(
        'https://api.github.com/repos/shuai9iu/music-sync/releases',
      ),
      'https://gh-proxy.com/https://api.github.com/repos/shuai9iu/music-sync/releases',
    );
    expect(
      UpdateService.ghProxyUrl(
        'https://github.com/shuai9iu/music-sync/releases/download/v1/a.apk',
      ),
      'https://gh-proxy.com/https://github.com/shuai9iu/music-sync/releases/download/v1/a.apk',
    );
    expect(
      UpdateService.ghProxyUrl('https://example.com/file.apk'),
      'https://example.com/file.apk',
    );
  });

  test('release payload selects the asset for each platform', () {
    final digest = List.filled(64, 'a').join();
    final payload = [
      {
        'tag_name': 'v9.9.9',
        'name': 'Future release',
        'body': 'Notes',
        'html_url':
            'https://github.com/shuai9iu/music-sync/releases/tag/v9.9.9',
        'draft': false,
        'assets': [
          {
            'name': 'music_sync-android-arm64-v8a.apk',
            'browser_download_url': 'https://github.com/shuai9iu/music-sync/releases/download/v9.9.9/music_sync-android-arm64-v8a.apk',
            'size': 100,
            'digest': 'sha256:$digest',
          },
          {
            'name': 'music_sync-android-armeabi-v7a.apk',
            'browser_download_url': 'https://github.com/shuai9iu/music-sync/releases/download/v9.9.9/music_sync-android-armeabi-v7a.apk',
            'size': 90,
          },
          {
            'name': 'music_sync-linux-x64.tar.gz',
            'browser_download_url': 'https://github.com/shuai9iu/music-sync/releases/download/v9.9.9/music_sync-linux-x64.tar.gz',
            'size': 80,
          },
          {
            'name': 'music_sync-windows-x64.zip',
            'browser_download_url': 'https://github.com/shuai9iu/music-sync/releases/download/v9.9.9/music_sync-windows-x64.zip',
            'size': 70,
          },
        ],
      },
    ];

    final androidArm64 = UpdateService.latestReleaseFromPayload(
      payload,
      platform: 'android',
      androidAbi: 'arm64-v8a',
    );
    expect(
      androidArm64?.preferredAsset?.name,
      'music_sync-android-arm64-v8a.apk',
    );
    expect(androidArm64?.preferredAsset?.sha256, digest);

    final android32 = UpdateService.latestReleaseFromPayload(
      payload,
      platform: 'android',
      androidAbi: 'armeabi-v7a',
    );
    expect(
      android32?.preferredAsset?.name,
      'music_sync-android-armeabi-v7a.apk',
    );
    expect(
      UpdateService.latestReleaseFromPayload(
        payload,
        platform: 'linux',
      )?.preferredAsset?.name,
      'music_sync-linux-x64.tar.gz',
    );
    expect(
      UpdateService.latestReleaseFromPayload(
        payload,
        platform: 'windows',
      )?.preferredAsset?.name,
      'music_sync-windows-x64.zip',
    );
  });

  test('metadata switches to gh-proxy when direct GitHub fails', () async {
    final direct = _StubHttpAdapter((_) async {
      return ResponseBody.fromString(
        'rate limited',
        403,
        headers: {
          Headers.contentTypeHeader: ['application/json'],
        },
      );
    });
    final mirror = _StubHttpAdapter((options) async {
      return ResponseBody.fromString(
        jsonEncode([
          {
            'tag_name': 'v9.9.9',
            'name': 'v9.9.9',
            'body': 'Mirror release',
            'html_url':
                'https://github.com/shuai9iu/music-sync/releases/tag/v9.9.9',
            'draft': false,
            'assets': [
              {
                'name': 'music_sync-android-arm64-v8a.apk',
                'browser_download_url': 'https://github.com/shuai9iu/music-sync/releases/download/v9.9.9/music_sync-android-arm64-v8a.apk',
                'size': 20,
              },
            ],
          },
        ]),
        200,
        headers: {
          Headers.contentTypeHeader: ['application/json'],
        },
      );
    });

    final release = await UpdateService.checkLatestRelease(
      platform: 'android',
      androidAbi: 'arm64-v8a',
      directDio: _metadataDio(direct),
      mirrorDio: _metadataDio(mirror),
    );

    expect(release?.tagName, 'v9.9.9');
    expect(release?.mirrorRecommended, isTrue);
    expect(release?.preferredAsset?.name, 'music_sync-android-arm64-v8a.apk');
    expect(mirror.requests, hasLength(2));
    expect(
      mirror.requests.map((request) => request.uri.toString()),
      everyElement(startsWith('https://gh-proxy.com/https://api.github.com/')),
    );
  });

  test('official latest endpoint catches a stale releases list', () async {
    final direct = _StubHttpAdapter((options) async {
      const current = {
        'tag_name': 'v${UpdateService.currentVersion}',
        'draft': false,
      };
      const newer = {'tag_name': 'v9.9.9', 'draft': false};
      return ResponseBody.fromString(
        jsonEncode(options.uri.path.endsWith('/latest') ? newer : [current]),
        200,
      );
    });
    final mirror = _StubHttpAdapter((_) async {
      return ResponseBody.fromString('unavailable', 503);
    });

    final release = await UpdateService.checkLatestRelease(
      platform: 'linux',
      directDio: _metadataDio(direct),
      mirrorDio: _metadataDio(mirror),
    );

    expect(release?.tagName, 'v9.9.9');
    expect(release?.hasUpdate, isTrue);
    expect(mirror.requests, isEmpty);
  });

  test('mirror metadata digest verifies a downloaded update without direct GitHub access', () async {
    final temp = await Directory.systemTemp.createTemp(
      'update_mirror_metadata_',
    );
    addTearDown(() => temp.delete(recursive: true));
    final bytes = Uint8List.fromList([0x1f, 0x8b, ...List.filled(2048, 9)]);
    final asset = _assetFromBytes(
      'music_sync-linux-x64.tar.gz',
      bytes,
      url: 'https://github.com/shuai9iu/music-sync/releases/download/v9.9.9/music_sync-linux-x64.tar.gz',
    );
    final release = ReleaseInfo(
      tagName: 'v9.9.9',
      version: '9.9.9',
      name: 'v9.9.9',
      body: '',
      htmlUrl: 'https://github.com/shuai9iu/music-sync/releases/tag/v9.9.9',
      hasUpdate: true,
      assets: [asset],
      preferredAsset: asset,
      mirrorRecommended: true,
    );
    final direct = _StubHttpAdapter((options) async {
      return ResponseBody.fromString('unavailable', 403);
    });
    final mirror = _StubHttpAdapter((_) async {
      return ResponseBody.fromBytes(
        bytes,
        200,
        headers: {
          Headers.contentLengthHeader: [bytes.length.toString()],
          Headers.contentTypeHeader: ['application/octet-stream'],
        },
      );
    });

    Future<UpdateDownloadResult> download() => UpdateService.downloadUpdate(
      release,
      targetDirectory: temp.path,
      directDio: _downloadDio(direct),
      mirrorDio: _downloadDio(mirror),
    );

    final result = await download();
    expect(result.usedMirror, isTrue);
    expect(await File(result.filePath).readAsBytes(), bytes);
    expect(direct.requests, isEmpty);
    expect(mirror.requests, hasLength(1));
  });

  test('mirror checksum file is used when release metadata has no digest', () async {
    final temp = await Directory.systemTemp.createTemp('update_mirror_sum_');
    addTearDown(() => temp.delete(recursive: true));
    final bytes = Uint8List.fromList([0x50, 0x4b, ...List.filled(2048, 7)]);
    const name = 'music_sync-android-arm64-v8a.apk';
    final url =
        'https://github.com/shuai9iu/music-sync/releases/download/v9.9.7/$name';
    final digest = sha256.convert(bytes).toString();
    final asset = ReleaseAsset(
      name: name,
      downloadUrl: url,
      size: bytes.length,
    );
    final release = ReleaseInfo(
      tagName: 'v9.9.7',
      version: '9.9.7',
      name: 'v9.9.7',
      body: '',
      htmlUrl: 'https://github.com/shuai9iu/music-sync/releases/tag/v9.9.7',
      hasUpdate: true,
      assets: [asset],
      preferredAsset: asset,
      mirrorRecommended: true,
    );
    final direct = _StubHttpAdapter((_) async {
      return ResponseBody.fromString('unavailable', 403);
    });
    final mirror = _StubHttpAdapter((options) async {
      if (options.uri.toString().endsWith('/SHA256SUMS.txt')) {
        return ResponseBody.fromString('$digest  $name\n', 200);
      }
      if (options.uri.toString().contains(name)) {
        return ResponseBody.fromBytes(
          bytes,
          200,
          headers: {
            Headers.contentLengthHeader: [bytes.length.toString()],
          },
        );
      }
      return ResponseBody.fromString('not found', 404);
    });

    final result = await UpdateService.downloadUpdate(
      release,
      targetDirectory: temp.path,
      directDio: _downloadDio(direct),
      mirrorDio: _downloadDio(mirror),
    );
    expect(result.usedMirror, isTrue);
    expect(await File(result.filePath).readAsBytes(), bytes);
    expect(
      mirror.requests.any(
        (request) => request.uri.toString().endsWith('/SHA256SUMS.txt'),
      ),
      isTrue,
    );
    expect(direct.requests, isNotEmpty);
  });

  test(
    'rejects foreign or traversing asset URLs and tampered local updates',
    () async {
      final dir = await Directory.systemTemp.createTemp(
        'ms_update_validation_',
      );
      addTearDown(() => dir.delete(recursive: true));
      final bytes = Uint8List.fromList([0x50, 0x4b, ...List.filled(2048, 1)]);
      const name = 'music_sync-android-arm64-v8a.apk';
      ReleaseInfo release(ReleaseAsset asset) => ReleaseInfo(
        tagName: 'v9.9.9',
        version: '9.9.9',
        name: 'test',
        body: '',
        htmlUrl: '',
        hasUpdate: true,
        assets: [asset],
        preferredAsset: asset,
      );
      final good = _assetFromBytes(name, bytes);
      final file = await File('${dir.path}/$name').writeAsBytes(bytes);
      expect(
        await UpdateService.findDownloadedUpdate(
          release(good),
          targetDirectory: dir.path,
        ),
        file.path,
      );
      for (final bad in [
        _assetFromBytes(name, bytes, url: 'https://example.invalid/$name'),
        _assetFromBytes('../$name', bytes),
      ]) {
        expect(
          await UpdateService.findDownloadedUpdate(
            release(bad),
            targetDirectory: dir.path,
          ),
          isNull,
        );
      }
      bytes.last ^= 1;
      await file.writeAsBytes(bytes);
      expect(
        await UpdateService.findDownloadedUpdate(
          release(good),
          targetDirectory: dir.path,
        ),
        isNull,
      );
    },
  );

  test('download falls back to mirror and verifies SHA-256', () async {
    final temp = Directory.systemTemp.createTempSync('update_download_');
    addTearDown(() {
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    });
    final bytes = Uint8List.fromList([
      0x50,
      0x4b,
      0x03,
      0x04,
      ...List<int>.filled(2048, 7),
    ]);
    final asset = _assetFromBytes('music_sync-android-arm64-v8a.apk', bytes);
    final release = ReleaseInfo(
      tagName: 'v9.9.9',
      version: '9.9.9',
      name: 'v9.9.9',
      body: '',
      htmlUrl: 'https://github.com/shuai9iu/music-sync/releases/tag/v9.9.9',
      hasUpdate: true,
      assets: [asset],
      preferredAsset: asset,
    );
    final direct = _StubHttpAdapter((_) async {
      return ResponseBody.fromString('service unavailable', 503);
    });
    final mirror = _StubHttpAdapter((_) async {
      return ResponseBody.fromBytes(
        bytes,
        200,
        headers: {
          Headers.contentLengthHeader: [bytes.length.toString()],
          Headers.contentTypeHeader: ['application/octet-stream'],
        },
      );
    });
    final progress = <UpdateDownloadProgress>[];

    final result = await UpdateService.downloadUpdate(
      release,
      targetDirectory: temp.path,
      directDio: _downloadDio(direct),
      mirrorDio: _downloadDio(mirror),
      onProgress: progress.add,
    );

    expect(result.usedMirror, isTrue);
    expect(result.size, bytes.length);
    expect(File(result.filePath).readAsBytesSync(), bytes);
    expect(
      mirror.requests.single.uri.toString(),
      startsWith('https://gh-proxy.com/https://github.com/'),
    );
    expect(progress.any((item) => item.usingMirror), isTrue);
    expect(
      await UpdateService.findDownloadedUpdate(
        release,
        targetDirectory: temp.path,
      ),
      result.filePath,
    );
  });

  test(
    'slow direct download switches to mirror and resumes with Range',
    () async {
      final temp = Directory.systemTemp.createTempSync('update_slow_');
      addTearDown(() {
        if (temp.existsSync()) temp.deleteSync(recursive: true);
      });
      const chunkSize = 6 * 1024;
      const chunkCount = 100;
      final bytes = Uint8List(chunkCount * chunkSize);
      bytes[0] = 0x50;
      bytes[1] = 0x4b;
      for (var i = 4; i < bytes.length; i++) {
        bytes[i] = i & 0xff;
      }
      final asset = _assetFromBytes('music_sync-android-arm64-v8a.apk', bytes);
      final release = ReleaseInfo(
        tagName: 'v9.9.9',
        version: '9.9.9',
        name: 'v9.9.9',
        body: '',
        htmlUrl: 'https://github.com/shuai9iu/music-sync/releases/tag/v9.9.9',
        hasUpdate: true,
        assets: [asset],
        preferredAsset: asset,
      );
      var directSent = 0;
      final direct = _StubHttpAdapter((_) async {
        final stream = Stream<Uint8List>.periodic(
          const Duration(milliseconds: 30),
          (index) {
            if (index >= chunkCount) return Uint8List(0);
            directSent++;
            final start = index * chunkSize;
            return Uint8List.sublistView(bytes, start, start + chunkSize);
          },
        );
        return ResponseBody(
          stream,
          200,
          headers: {
            Headers.contentLengthHeader: [bytes.length.toString()],
            Headers.contentTypeHeader: ['application/octet-stream'],
          },
        );
      });
      var mirrorRangeStart = -1;
      final mirror = _StubHttpAdapter((options) async {
        final range = options.headers['Range']?.toString();
        final start = range != null && range.startsWith('bytes=')
            ? int.parse(range.substring(6).split('-').first)
            : 0;
        mirrorRangeStart = start;
        final remaining = Uint8List.sublistView(bytes, start);
        return ResponseBody.fromBytes(
          remaining,
          start > 0 ? 206 : 200,
          headers: {
            Headers.contentLengthHeader: [remaining.length.toString()],
            Headers.contentTypeHeader: ['application/octet-stream'],
          },
        );
      });

      final result = await UpdateService.downloadUpdate(
        release,
        targetDirectory: temp.path,
        directDio: _downloadDio(direct),
        mirrorDio: _downloadDio(mirror),
        slowCheckInterval: const Duration(milliseconds: 20),
        slowSwitchAfter: const Duration(milliseconds: 80),
        minSpeedBytesPerSecond: 1024 * 1024,
      );

      expect(result.usedMirror, isTrue);
      expect(directSent, greaterThan(0));
      expect(mirrorRangeStart, greaterThan(0));
      expect(File(result.filePath).readAsBytesSync(), bytes);
    },
  );

  test('dismissed update version survives settings serialization', () {
    final settings = AppSettings(dismissedUpdateVersion: '1.2.3');
    final restored = AppSettings.fromJson(settings.toJson());
    expect(restored.dismissedUpdateVersion, '1.2.3');
  });

  test('explicit update dismissal is persisted by AppState', () async {
    final temp = Directory.systemTemp.createTempSync('update_dismissal_');
    addTearDown(() {
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    });
    final store = ConfigStore(baseDirectory: temp);
    final state = AppState(configStore: store);
    addTearDown(state.dispose);
    await state.init();
    const release = ReleaseInfo(
      tagName: 'v1.2.3',
      version: '1.2.3',
      name: 'v1.2.3',
      body: '',
      htmlUrl: 'https://github.com/shuai9iu/music-sync/releases/tag/v1.2.3',
      hasUpdate: true,
    );

    await state.dismissUpdate(release);

    expect(state.settings.dismissedUpdateVersion, '1.2.3');
    expect((await store.loadSettings()).dismissedUpdateVersion, '1.2.3');
  });
}
