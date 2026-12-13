import 'dart:async';
import 'dart:io';

import 'package:desktop_webview_window/desktop_webview_window.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../app/app_state.dart';
import '../../core/platform/music_platform.dart';

class WebViewLoginConfig {
  const WebViewLoginConfig({
    required this.loginUrl,
    required this.hasRequiredCookies,
  });

  final String loginUrl;
  final bool Function(Map<String, String> cookies) hasRequiredCookies;
}

class WebViewLoginHelper {
  static WebViewLoginConfig? configFor(String platformId) {
    switch (platformId) {
      case 'netease':
        return WebViewLoginConfig(
          loginUrl: 'https://music.163.com/#/login',
          hasRequiredCookies: (c) => (c['MUSIC_U'] ?? '').isNotEmpty,
        );
      case 'qq':
        return WebViewLoginConfig(
          loginUrl: 'https://y.qq.com/',
          hasRequiredCookies: (c) {
            final hasUin = (c['uin'] ?? c['o_uin'] ?? c['wxuin'] ?? '').isNotEmpty;
            final hasKey =
                (c['qqmusic_key'] ?? c['qm_keyst'] ?? c['musickey'] ?? '')
                    .isNotEmpty;
            return hasUin && hasKey;
          },
        );
      case 'kugou':
        return WebViewLoginConfig(
          loginUrl: 'https://www.kugou.com/',
          hasRequiredCookies: (c) {
            final hasT = (c['t'] ?? c['token'] ?? '').isNotEmpty;
            final hasId =
                (c['KugooID'] ?? c['KugouID'] ?? c['userid'] ?? '').isNotEmpty;
            var kuGoo = c['KuGoo'] ?? '';
            try {
              kuGoo = Uri.decodeFull(kuGoo);
            } catch (_) {}
            final hasCompound =
                (kuGoo.contains('KugooID=') || kuGoo.contains('KugouID=')) &&
                    (kuGoo.contains('t=') || kuGoo.contains('token='));
            return (hasT && hasId) || hasCompound;
          },
        );
      case 'kuwo':
        return WebViewLoginConfig(
          loginUrl: 'https://www.kuwo.cn/',
          hasRequiredCookies: (c) =>
              RegExp(r'^\d+$').hasMatch((c['userid'] ?? c['qlogin_uid'] ?? '').trim()),
        );
      default:
        return null;
    }
  }

  static bool isSupported(String platformId) {
    if (kIsWeb) return false;
    if (configFor(platformId) == null) return false;
    return Platform.isLinux ||
        Platform.isWindows ||
        Platform.isMacOS ||
        Platform.isAndroid;
  }

  static Future<bool> login(
    BuildContext context, {
    required AppState appState,
    required MusicPlatformAdapter adapter,
  }) async {
    final cfg = configFor(adapter.id);
    if (cfg == null) return false;

    if (Platform.isAndroid) {
      final result = await Navigator.of(context).push<bool>(
        MaterialPageRoute(
          builder: (_) => _AndroidWebViewLoginPage(
            appState: appState,
            adapter: adapter,
            config: cfg,
          ),
        ),
      );
      return result == true;
    }

    return _loginDesktop(appState: appState, adapter: adapter, config: cfg);
  }

  static Future<void> openVerificationWindow(
    BuildContext context, {
    required String title,
    required String url,
  }) async {
    if (kIsWeb) return;
    if (Platform.isAndroid) {
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => _AndroidVerificationPage(title: title, url: url),
        ),
      );
      return;
    }
    if (Platform.isLinux || Platform.isWindows || Platform.isMacOS) {
      final webview = await WebviewWindow.create(
        configuration: CreateConfiguration(
          windowWidth: 520,
          windowHeight: 680,
          title: title,
        ),
      );
      webview.launch(url);
      await webview.onClose;
    }
  }

  static Future<bool> _loginDesktop({
    required AppState appState,
    required MusicPlatformAdapter adapter,
    required WebViewLoginConfig config,
  }) async {
    final webview = await WebviewWindow.create(
      configuration: CreateConfiguration(
        windowWidth: 980,
        windowHeight: 740,
        title: '网页登录 ${adapter.displayName}（登录成功后将自动捕获凭证）',
      ),
    );
    webview.launch(config.loginUrl);

    final completer = Completer<bool>();
    var checking = false;
    var lastCookieKeys = '';
    Timer? timer;

    Future<void> finish(bool ok) async {
      timer?.cancel();
      if (!completer.isCompleted) {
        completer.complete(ok);
      }
      try {
        webview.close();
      } catch (_) {}
    }

    webview.onClose.whenComplete(() {
      timer?.cancel();
      if (!completer.isCompleted) {
        completer.complete(false);
      }
    });

    timer = Timer.periodic(const Duration(milliseconds: 1200), (_) async {
      if (checking || completer.isCompleted) return;
      checking = true;
      try {
        final cookies = await webview.getAllCookies();
        final map = <String, String>{};
        for (final c in cookies) {
          if (c.name.isNotEmpty && c.value.isNotEmpty) {
            map[c.name] = c.value;
          }
        }
        try {
          final jsRaw = await webview.evaluateJavaScript('document.cookie');
          if (jsRaw != null) {
            var jsCookie = jsRaw.toString();
            if (jsCookie.startsWith('"') && jsCookie.endsWith('"')) {
              jsCookie = jsCookie.substring(1, jsCookie.length - 1);
            }
            for (final part in jsCookie.split(';')) {
              final idx = part.indexOf('=');
              if (idx > 0) {
                final k = part.substring(0, idx).trim();
                final v = part.substring(idx + 1).trim();
                if (k.isNotEmpty && v.isNotEmpty) {
                  map.putIfAbsent(k, () => v);
                }
              }
            }
          }
        } catch (_) {}
        final keysSig = (map.keys.toList()..sort()).join(',');
        final matched = config.hasRequiredCookies(map);
        if (keysSig != lastCookieKeys) {
          lastCookieKeys = keysSig;
          stderr.writeln(
              '[WebViewLogin] ${adapter.id} cookie keys: $keysSig | matched=$matched t=${(map['t'] ?? '').length} id=${(map['KugooID'] ?? map['KugouID'] ?? '').length}');
        }
        if (matched) {
          stderr.writeln(
              '[WebViewLogin] ${adapter.id} matched required cookies, logging in...');
          final cookieStr =
              map.entries.map((e) => '${e.key}=${e.value}').join('; ');
          try {
            await appState.loginWithCookie(adapter, cookieStr);
            stderr.writeln(
                '[WebViewLogin] ${adapter.id} loginWithCookie succeeded, closing webview');
            await finish(true);
            return;
          } catch (e, st) {
            stderr.writeln(
                '[WebViewLogin] ${adapter.id} loginWithCookie failed: $e\n$st');
          }
        }
      } catch (e, st) {
        stderr.writeln('[WebViewLogin] ${adapter.id} poll error: $e\n$st');
      } finally {
        checking = false;
      }
    });

    return completer.future;
  }
}

class _AndroidWebViewLoginPage extends StatefulWidget {
  const _AndroidWebViewLoginPage({
    required this.appState,
    required this.adapter,
    required this.config,
  });

  final AppState appState;
  final MusicPlatformAdapter adapter;
  final WebViewLoginConfig config;

  @override
  State<_AndroidWebViewLoginPage> createState() =>
      _AndroidWebViewLoginPageState();
}

class _AndroidWebViewLoginPageState extends State<_AndroidWebViewLoginPage> {
  late final WebViewController _controller;
  Timer? _timer;
  bool _checking = false;
  bool _done = false;

  @override
  void initState() {
    super.initState();
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..loadRequest(Uri.parse(widget.config.loginUrl));
    _timer = Timer.periodic(
      const Duration(milliseconds: 1500),
      (_) => _tryCapture(),
    );
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _tryCapture({bool manual = false}) async {
    if (_checking || _done || !mounted) return;
    _checking = true;
    try {
      final raw = await _controller.runJavaScriptReturningResult('document.cookie');
      var cookieStr = raw.toString();
      if (cookieStr.startsWith('"') && cookieStr.endsWith('"')) {
        cookieStr = cookieStr.substring(1, cookieStr.length - 1);
      }
      final map = <String, String>{};
      for (final part in cookieStr.split(';')) {
        final idx = part.indexOf('=');
        if (idx > 0) {
          final k = part.substring(0, idx).trim();
          final v = part.substring(idx + 1).trim();
          if (k.isNotEmpty && v.isNotEmpty) map[k] = v;
        }
      }
      if (manual || widget.config.hasRequiredCookies(map)) {
        await widget.appState.loginWithCookie(widget.adapter, cookieStr);
        _done = true;
        _timer?.cancel();
        if (mounted) Navigator.of(context).pop(true);
      }
    } catch (e) {
      if (manual && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('暂未检测到有效登录态：$e')),
        );
      }
    } finally {
      _checking = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('网页登录 ${widget.adapter.displayName}'),
        actions: [
          TextButton(
            onPressed: () => _tryCapture(manual: true),
            child: const Text('我已登录'),
          ),
        ],
      ),
      body: WebViewWidget(controller: _controller),
    );
  }
}

class _AndroidVerificationPage extends StatefulWidget {
  const _AndroidVerificationPage({required this.title, required this.url});

  final String title;
  final String url;

  @override
  State<_AndroidVerificationPage> createState() =>
      _AndroidVerificationPageState();
}

class _AndroidVerificationPageState extends State<_AndroidVerificationPage> {
  late final WebViewController _controller;

  @override
  void initState() {
    super.initState();
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..loadRequest(Uri.parse(widget.url));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.title),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('完成'),
          ),
        ],
      ),
      body: WebViewWidget(controller: _controller),
    );
  }
}
