import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

class CoverCacheService {
  CoverCacheService._();

  static final CoverCacheService instance = CoverCacheService._();

  // The catalogue's original can be several MB. Use the same portable
  // artwork URL for the UI and tag writer so they share cache and requests.
  static String thumbnailUrl(String raw) {
    final uri = Uri.tryParse(raw);
    if (uri == null ||
        !uri.host.endsWith('.music.126.net') ||
        uri.queryParameters.containsKey('param')) {
      return raw;
    }
    return uri
        .replace(
          query: uri.hasQuery && uri.query.isNotEmpty
              ? '${uri.query}&param=300y300'
              : 'param=300y300',
        )
        .toString();
  }

  static const int _maxMemoryEntries = 180;
  final LinkedHashMap<String, Uint8List> _memoryCache = LinkedHashMap();
  final Map<String, Future<Uint8List?>> _inflight = {};
  HttpClient? _httpClient;
  Directory? _cacheDir;

  Future<Directory?> _getCacheDir() async {
    if (_cacheDir != null) return _cacheDir;
    try {
      final support = await getApplicationSupportDirectory();
      final dir = Directory(p.join(support.path, 'cover_cache'));
      await dir.create(recursive: true);
      _cacheDir = dir;
      return dir;
    } catch (_) {
      return null;
    }
  }

  String _keyForUrl(String url) => md5.convert(utf8.encode(url)).toString();

  Uint8List? getFromMemory(String url) {
    final existing = _memoryCache.remove(url);
    if (existing != null) {
      _memoryCache[url] = existing;
    }
    return existing;
  }

  void _putMemory(String url, Uint8List bytes) {
    _memoryCache.remove(url);
    _memoryCache[url] = bytes;
    while (_memoryCache.length > _maxMemoryEntries) {
      _memoryCache.remove(_memoryCache.keys.first);
    }
  }

  Future<Uint8List?> fetchCover(String url) {
    final mem = getFromMemory(url);
    if (mem != null) return Future.value(mem);

    return _inflight.putIfAbsent(url, () async {
      try {
        final key = _keyForUrl(url);
        final dir = await _getCacheDir();
        if (dir != null) {
          final file = File(p.join(dir.path, '$key.img'));
          if (await file.exists()) {
            if (await file.length() > 6 * 1024 * 1024) return null;
            final bytes = await file.readAsBytes();
            if (bytes.isNotEmpty) {
              _putMemory(url, bytes);
              return bytes;
            }
          }
        }

        _httpClient ??= (HttpClient()
          ..connectionTimeout = const Duration(seconds: 8)
          ..findProxy = (_) => 'DIRECT');

        final req = await _httpClient!.getUrl(Uri.parse(url));
        req.headers.set(
          HttpHeaders.userAgentHeader,
          'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36',
        );
        final resp = await req.close().timeout(const Duration(seconds: 12));
        if (resp.statusCode != 200) {
          await resp.drain<void>();
          return null;
        }
        final builder = BytesBuilder(copy: false);
        await for (final chunk in resp.timeout(const Duration(seconds: 12))) {
          if (builder.length + chunk.length > 6 * 1024 * 1024) return null;
          builder.add(chunk);
        }
        final bytes = builder.takeBytes();
        if (bytes.isEmpty) return null;

        _putMemory(url, bytes);
        if (dir != null) {
          final file = File(p.join(dir.path, '$key.img'));
          final tmp = File('${file.path}.tmp');
          try {
            await tmp.writeAsBytes(bytes, flush: false);
            await tmp.rename(file.path);
          } on FileSystemException {
            // A full cache must not prevent using an already downloaded cover.
          }
        }
        return bytes;
      } catch (_) {
        return null;
      } finally {
        _inflight.remove(url);
      }
    });
  }
}
