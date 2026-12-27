import 'dart:io';

class SodaCookie {
  const SodaCookie({
    required this.name,
    required this.value,
    required this.domain,
    required this.path,
    required this.hostOnly,
    required this.secure,
    required this.httpOnly,
    this.expiresAt,
  });

  final String name;
  final String value;
  final String domain;
  final String path;
  final bool hostOnly;
  final bool secure;
  final bool httpOnly;
  final DateTime? expiresAt;

  bool isExpired(DateTime now) => expiresAt != null && !expiresAt!.isAfter(now);

  bool matches(Uri uri, DateTime now) {
    if (isExpired(now) || uri.host.isEmpty) return false;
    if (secure && uri.scheme != 'https') return false;

    final host = uri.host.toLowerCase();
    final cookieDomain = domain.toLowerCase().replaceFirst(RegExp(r'^\.'), '');
    final domainMatches = hostOnly
        ? host == cookieDomain
        : host == cookieDomain || host.endsWith('.$cookieDomain');
    if (!domainMatches) return false;

    final requestPath = uri.path.isEmpty ? '/' : uri.path;
    if (requestPath == path) return true;
    if (!requestPath.startsWith(path)) return false;
    return path.endsWith('/') ||
        requestPath.substring(path.length).startsWith('/');
  }

  Map<String, dynamic> toJson() => {
    'name': name,
    'value': value,
    'domain': domain,
    'path': path,
    'hostOnly': hostOnly,
    'secure': secure,
    'httpOnly': httpOnly,
    if (expiresAt != null)
      'expiresAt': expiresAt!.toUtc().millisecondsSinceEpoch,
  };

  static SodaCookie? fromJson(Object? value) {
    if (value is! Map) return null;
    final name = value['name']?.toString().trim() ?? '';
    final cookieValue = value['value']?.toString() ?? '';
    final domain = value['domain']?.toString().trim().toLowerCase() ?? '';
    final path = value['path']?.toString().trim() ?? '/';
    if (!SodaCookieJar.isValidName(name) ||
        !SodaCookieJar.isValidValue(cookieValue) ||
        !SodaCookieJar.isApprovedDomain(
          domain,
          hostOnly: value['hostOnly'] == true,
        ) ||
        !path.startsWith('/') ||
        SodaCookieJar.hasControl(cookieValue)) {
      return null;
    }
    final expiresRaw = value['expiresAt'];
    final expiresAt = expiresRaw is num
        ? DateTime.fromMillisecondsSinceEpoch(expiresRaw.toInt(), isUtc: true)
        : null;
    return SodaCookie(
      name: name,
      value: cookieValue,
      domain: domain,
      path: path,
      hostOnly: value['hostOnly'] == true,
      secure: value['secure'] != false,
      httpOnly: value['httpOnly'] == true,
      expiresAt: expiresAt,
    );
  }
}

class SodaCookieJar {
  static const Set<String> _approvedBaseDomains = {
    'qishui.com',
    'douyin.com',
    'zijieapi.com',
    'bytedance.com',
  };

  static const Set<String> _attributeNames = {
    'domain',
    'path',
    'expires',
    'max-age',
    'secure',
    'httponly',
    'samesite',
    'priority',
    'partitioned',
  };

  final List<SodaCookie> _cookies = [];

  List<SodaCookie> get all => List.unmodifiable(_cookies);

  void clear() => _cookies.clear();

  bool get isEmpty => _cookies.isEmpty;

  bool get isNotEmpty => _cookies.isNotEmpty;

  bool hasName(String name) {
    final now = DateTime.now().toUtc();
    return _cookies.any(
      (cookie) => cookie.name == name && !cookie.isExpired(now),
    );
  }

  static bool isApprovedHost(String host) {
    final normalized = host.toLowerCase();
    return _approvedBaseDomains.any(
      (domain) => normalized == domain || normalized.endsWith('.$domain'),
    );
  }

  static bool isApprovedDomain(String domain, {required bool hostOnly}) {
    final normalized = domain.toLowerCase().replaceFirst(RegExp(r'^\.'), '');
    if (normalized.isEmpty) return false;
    return _approvedBaseDomains.any(
      (base) => normalized == base || normalized.endsWith('.$base'),
    );
  }

  static bool isValidName(String name) {
    if (name.isEmpty || name.length > 128) return false;
    return RegExp(r"^[!#$%&'*+\-.^_`|~0-9A-Za-z]+$").hasMatch(name);
  }

  static bool hasControl(String value) {
    for (final code in value.codeUnits) {
      if (code < 0x20 || code == 0x7f) return true;
    }
    return false;
  }

  static bool isValidValue(String value) =>
      value.length <= 4096 && !hasControl(value);

  List<SodaCookie> cookiesFor(Uri uri) {
    if (uri.scheme != 'https' ||
        (uri.hasPort && uri.port != 443) ||
        uri.userInfo.isNotEmpty ||
        !isApprovedHost(uri.host) ||
        uri.hasFragment) {
      return const [];
    }
    final now = DateTime.now().toUtc();
    return _cookies.where((cookie) => cookie.matches(uri, now)).toList();
  }

  /// Returns an empty string when the cookie is absent.
  ///
  /// A null result means multiple matching cookies disagree. Credential lookup
  /// never guesses between conflicting values.
  String? valueFor(String name, Uri uri) {
    final matches = cookiesFor(uri).where((cookie) => cookie.name == name);
    String? found;
    for (final cookie in matches) {
      if (found != null && found != cookie.value) return null;
      found = cookie.value;
    }
    return found ?? '';
  }

  String? headerFor(Uri uri) {
    final matches = cookiesFor(uri);
    final byName = <String, SodaCookie>{};
    final conflicts = <String>{};
    for (final cookie in matches) {
      final existing = byName[cookie.name];
      if (existing != null && existing.value != cookie.value) {
        conflicts.add(cookie.name);
      } else {
        byName[cookie.name] = cookie;
      }
    }
    return byName.entries
        .where((entry) => !conflicts.contains(entry.key))
        .map((entry) => '${entry.key}=${entry.value.value}')
        .join('; ');
  }

  Map<String, String> toValueMap() {
    final selected = <String, SodaCookie>{};
    for (final cookie in _cookies) {
      if (cookie.isExpired(DateTime.now().toUtc())) continue;
      final existing = selected[cookie.name];
      if (existing == null ||
          cookie.path.length > existing.path.length ||
          (cookie.path.length == existing.path.length &&
              (cookie.expiresAt ?? DateTime.fromMillisecondsSinceEpoch(0))
                  .isAfter(
                    existing.expiresAt ??
                        DateTime.fromMillisecondsSinceEpoch(0),
                  ))) {
        selected[cookie.name] = cookie;
      }
    }
    return selected.map((name, cookie) => MapEntry(name, cookie.value));
  }

  List<Map<String, dynamic>> toJson() =>
      _cookies.map((c) => c.toJson()).toList();

  bool restoreJson(Object? raw) {
    if (raw is! List || raw.length > 256) return false;
    final restored = <SodaCookie>[];
    for (final entry in raw) {
      final cookie = SodaCookie.fromJson(entry);
      if (cookie == null) return false;
      restored.add(cookie);
    }
    _cookies
      ..clear()
      ..addAll(restored);
    _removeExpired();
    return true;
  }

  void importLegacy(Map<String, dynamic> raw, {String domain = '.qishui.com'}) {
    final now = DateTime.now().toUtc();
    for (final entry in raw.entries) {
      if (!isValidName(entry.key) || !isValidValue(entry.value.toString())) {
        continue;
      }
      final value = entry.value.toString();
      if (value.isEmpty) continue;
      put(
        SodaCookie(
          name: entry.key,
          value: value,
          domain: domain,
          path: '/',
          hostOnly: false,
          secure: true,
          httpOnly: false,
          expiresAt: now.add(const Duration(days: 365)),
        ),
      );
    }
  }

  void put(SodaCookie cookie) {
    final now = DateTime.now().toUtc();
    if (cookie.isExpired(now)) {
      remove(cookie.name, cookie.domain, cookie.path);
      return;
    }
    _cookies.removeWhere(
      (existing) =>
          existing.name == cookie.name &&
          existing.domain.toLowerCase() == cookie.domain.toLowerCase() &&
          existing.path == cookie.path,
    );
    _cookies.add(cookie);
    if (_cookies.length > 256) _removeExpired();
    while (_cookies.length > 256) {
      _cookies.removeAt(0);
    }
  }

  void remove(String name, String domain, String path) {
    _cookies.removeWhere(
      (cookie) =>
          cookie.name == name &&
          cookie.domain.toLowerCase() == domain.toLowerCase() &&
          cookie.path == path,
    );
  }

  void removeByName(String name) {
    _cookies.removeWhere((cookie) => cookie.name == name);
  }

  /// Imports either a Cookie header or one or more Set-Cookie shaped entries.
  ///
  /// Pasted login cookies without Domain metadata are intentionally scoped to
  /// the official `.qishui.com` domain so the same identity works on the
  /// qishui, API, passport and web hosts.
  int importCookieText(String raw, {Uri? origin}) {
    origin ??= Uri.parse('https://api.qishui.com/');
    final text = raw.trim();
    if (text.isEmpty) return 0;
    if (text.contains('\n')) {
      var count = 0;
      for (final line in text.split(RegExp(r'[\r\n]+'))) {
        if (line.trim().isNotEmpty) {
          count += importCookieText(line, origin: origin);
        }
      }
      return count;
    }

    var count = 0;
    String? currentName;
    var currentValue = '';
    String? domain;
    String? path;
    DateTime? expiresAt;
    var secure = origin.scheme == 'https';
    var httpOnly = false;
    var sawAttribute = false;

    void flush() {
      final name = currentName;
      if (name == null || !isValidName(name) || !isValidValue(currentValue)) {
        currentName = null;
        currentValue = '';
        return;
      }
      final normalizedDomain = domain == null
          ? '.qishui.com'
          : (domain!.startsWith('.') ? domain! : '.$domain');
      final effectivePath = path ?? '/';
      if (!isApprovedDomain(normalizedDomain, hostOnly: false) ||
          !effectivePath.startsWith('/')) {
        currentName = null;
        currentValue = '';
        return;
      }
      put(
        SodaCookie(
          name: name,
          value: currentValue,
          domain: normalizedDomain.toLowerCase(),
          path: effectivePath,
          hostOnly: false,
          secure: secure,
          httpOnly: httpOnly,
          expiresAt: expiresAt,
        ),
      );
      count++;
      currentName = null;
      currentValue = '';
      domain = null;
      path = null;
      expiresAt = null;
      secure = origin?.scheme == 'https';
      httpOnly = false;
    }

    for (final part in text.split(';')) {
      final segment = part.trim();
      if (segment.isEmpty) continue;
      final split = segment.indexOf('=');
      final key = split < 0 ? segment : segment.substring(0, split).trim();
      final value = split < 0 ? '' : segment.substring(split + 1).trim();
      final lower = key.toLowerCase();
      if (_attributeNames.contains(lower) && currentName != null) {
        sawAttribute = true;
        switch (lower) {
          case 'domain':
            domain = value;
          case 'path':
            path = value;
          case 'expires':
            expiresAt = _parseExpiry(value);
          case 'max-age':
            final seconds = int.tryParse(value);
            if (seconds != null) {
              expiresAt = DateTime.now().toUtc().add(
                Duration(seconds: seconds),
              );
            }
          case 'secure':
            secure = true;
          case 'httponly':
            httpOnly = true;
        }
        continue;
      }
      flush();
      if (split > 0) {
        currentName = key;
        currentValue = value;
      }
    }
    flush();
    if (sawAttribute) _removeExpired();
    return count;
  }

  /// Applies one RFC 6265 Set-Cookie line. Invalid cookies are ignored.
  void applySetCookie(String raw, Uri origin) {
    if (origin.scheme != 'https' ||
        (origin.hasPort && origin.port != 443) ||
        origin.userInfo.isNotEmpty ||
        !isApprovedHost(origin.host)) {
      return;
    }
    final firstSemicolon = raw.indexOf(';');
    final first = firstSemicolon < 0
        ? raw.trim()
        : raw.substring(0, firstSemicolon).trim();
    final firstEq = first.indexOf('=');
    if (firstEq <= 0) return;
    final name = first.substring(0, firstEq).trim();
    final value = first.substring(firstEq + 1).trim();
    if (!isValidName(name) || !isValidValue(value)) return;

    String? domain;
    String? path;
    DateTime? expiresAt;
    var secure = false;
    var httpOnly = false;
    if (firstSemicolon >= 0) {
      for (final part in raw.substring(firstSemicolon + 1).split(';')) {
        final segment = part.trim();
        final eq = segment.indexOf('=');
        final key = (eq < 0 ? segment : segment.substring(0, eq))
            .trim()
            .toLowerCase();
        final attrValue = eq < 0 ? '' : segment.substring(eq + 1).trim();
        switch (key) {
          case 'domain':
            domain = attrValue;
          case 'path':
            path = attrValue;
          case 'expires':
            expiresAt = _parseExpiry(attrValue);
          case 'max-age':
            final seconds = int.tryParse(attrValue);
            if (seconds != null) {
              expiresAt = DateTime.now().toUtc().add(
                Duration(seconds: seconds),
              );
            }
          case 'secure':
            secure = true;
          case 'httponly':
            httpOnly = true;
        }
      }
    }

    final host = origin.host.toLowerCase();
    final hostOnlyFromServer = domain == null || domain.isEmpty;
    final cookieDomain = hostOnlyFromServer
        ? host
        : domain.toLowerCase().replaceFirst(RegExp(r'^\.'), '');
    if (!isApprovedDomain(cookieDomain, hostOnly: false)) return;
    if (!hostOnlyFromServer &&
        host != cookieDomain &&
        !host.endsWith('.$cookieDomain')) {
      return;
    }
    final effectivePath = path?.isNotEmpty == true
        ? path!
        : _defaultPath(origin);
    if (!effectivePath.startsWith('/')) return;
    put(
      SodaCookie(
        name: name,
        value: value,
        domain: hostOnlyFromServer ? host : '.$cookieDomain',
        path: effectivePath,
        hostOnly: hostOnlyFromServer,
        secure: secure,
        httpOnly: httpOnly,
        expiresAt: expiresAt,
      ),
    );
  }

  DateTime? _parseExpiry(String raw) {
    if (raw.isEmpty) return null;
    try {
      return HttpDate.parse(raw).toUtc();
    } catch (_) {
      return DateTime.tryParse(raw)?.toUtc();
    }
  }

  String _defaultPath(Uri uri) {
    final path = uri.path;
    if (!path.startsWith('/')) return '/';
    final slash = path.lastIndexOf('/');
    if (slash <= 0) return '/';
    return path.substring(0, slash);
  }

  void _removeExpired() {
    final now = DateTime.now().toUtc();
    _cookies.removeWhere((cookie) => cookie.isExpired(now));
  }
}
