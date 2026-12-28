import 'dart:async';
import 'dart:io';

import 'package:desktop_webview_window/desktop_webview_window.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../core/platform/music_platform.dart';
import '../../core/services/soda_verification_bridge.dart';
import 'adaptive_controls.dart';

/// Runs the official Soda/Douyin security component against the active QR
/// session. The page itself is hosted on loopback and only the bridge routes
/// are exposed to the component.
class SodaSecondVerificationPage extends StatefulWidget {
  const SodaSecondVerificationPage({
    super.key,
    required this.platform,
    required this.challenge,
  });

  final BrowserSecondVerificationSource platform;
  final SecondVerificationChallenge challenge;

  @override
  State<SodaSecondVerificationPage> createState() =>
      _SodaSecondVerificationPageState();
}

class _SodaSecondVerificationPageState
    extends State<SodaSecondVerificationPage> {
  SodaVerificationBridge? _bridge;
  WebViewController? _controller;
  Webview? _desktopWindow;
  String? _error;
  bool _opening = true;
  bool _closed = false;

  @override
  void initState() {
    super.initState();
    unawaited(_open());
  }

  Future<void> _open() async {
    try {
      final bridge = await SodaVerificationBridge.start(
        decision: widget.challenge.decision,
        generalParams: widget.challenge.generalParams,
        requestHandler: widget.platform.proxySecondVerificationRequest,
        completeHandler: widget.platform.completeSecondVerification,
      );
      if (_closed || !mounted) {
        await bridge.close();
        return;
      }
      _bridge = bridge;
      unawaited(
        bridge.completion.then((result) {
          if (!mounted || _closed) return;
          Navigator.of(context).pop(result);
        }),
      );

      if (!kIsWeb && Platform.isAndroid) {
        final controller = WebViewController()
          ..setJavaScriptMode(JavaScriptMode.unrestricted)
          ..setBackgroundColor(Colors.white);
        unawaited(
          controller.loadRequest(bridge.pageUri).catchError((Object error) {
            if (mounted) {
              setState(() {
                _opening = false;
                _error = '无法加载汽水安全验证页：$error';
              });
            }
          }),
        );
        if (!mounted) return;
        setState(() {
          _controller = controller;
          _opening = false;
        });
        return;
      }

      if (!kIsWeb &&
          (Platform.isLinux || Platform.isWindows || Platform.isMacOS)) {
        final window = await WebviewWindow.create(
          configuration: const CreateConfiguration(
            windowWidth: 560,
            windowHeight: 760,
            title: '汽水音乐安全验证',
          ),
        );
        _desktopWindow = window;
        await window.launch(bridge.pageUri.toString());
        if (!mounted) return;
        setState(() => _opening = false);
        return;
      }

      throw PlatformException('当前系统不支持汽水官方安全验证窗口');
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _opening = false;
        _error = '无法打开汽水安全验证：$error';
      });
    }
  }

  Future<void> _cancel() async {
    if (_closed) return;
    _closed = true;
    await _bridge?.close();
    await _desktopWindow?.close();
    if (mounted) Navigator.of(context).pop();
  }

  @override
  void dispose() {
    _closed = true;
    final bridge = _bridge;
    if (bridge != null) unawaited(bridge.close());
    final window = _desktopWindow;
    if (window != null) {
      unawaited(window.close().catchError((Object _) {}));
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) unawaited(_cancel());
      },
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(
            tooltip: '取消验证',
            onPressed: _cancel,
            icon: const Icon(Icons.close_rounded),
          ),
          title: const Text('汽水安全验证'),
          actions: [TextButton(onPressed: _cancel, child: const Text('取消'))],
        ).forUi(context),
        body: _buildBody(scheme),
      ),
    );
  }

  Widget _buildBody(ColorScheme scheme) {
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.error_outline_rounded, size: 44, color: scheme.error),
              const SizedBox(height: 12),
              Text(_error!, textAlign: TextAlign.center),
              const SizedBox(height: 16),
              FilledButton.tonal(
                onPressed: _cancel,
                child: const Text('返回登录'),
              ).forUi(context),
            ],
          ),
        ),
      );
    }

    if (!kIsWeb && Platform.isAndroid && _controller != null) {
      return Stack(
        children: [
          WebViewWidget(controller: _controller!),
          if (_opening) const Center(child: UiLoadingIndicator()),
        ],
      );
    }

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_opening)
              const UiLoadingIndicator()
            else
              Icon(
                Icons.verified_user_rounded,
                size: 48,
                color: scheme.primary,
              ),
            const SizedBox(height: 16),
            Text(
              _opening ? '正在打开官方安全验证…' : '请在弹出的安全验证窗口中完成验证',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            Text(
              '验证完成后会自动回到 Music Sync，不需要手动复制 Cookie。',
              textAlign: TextAlign.center,
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}
