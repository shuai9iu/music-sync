import 'dart:async';

import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../app/app_state.dart';
import '../../core/platform/music_platform.dart';
import 'webview_login_helper.dart';

class QrLoginDialog extends StatefulWidget {
  const QrLoginDialog({
    super.key,
    required this.appState,
    required this.adapter,
  });

  final AppState appState;
  final MusicPlatformAdapter adapter;

  @override
  State<QrLoginDialog> createState() => _QrLoginDialogState();
}

class _QrLoginDialogState extends State<QrLoginDialog> {
  QrLoginSession? _session;
  String _statusText = '正在生成二维码…';
  bool _loadingQr = true;
  bool _submittingCookie = false;
  String? _error;
  Timer? _pollTimer;
  final TextEditingController _cookieCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    if (widget.adapter.capabilities.supportsQrLogin) {
      _initQr();
    } else {
      _loadingQr = false;
    }
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _cookieCtrl.dispose();
    super.dispose();
  }

  Future<void> _initQr() async {
    _pollTimer?.cancel();
    setState(() {
      _loadingQr = true;
      _error = null;
      _statusText = '正在生成二维码…';
    });
    try {
      final session = await widget.adapter.startQrLogin();
      if (!mounted) return;
      setState(() {
        _session = session;
        _loadingQr = false;
        _statusText = widget.adapter.id == 'soda'
            ? '请使用「汽水音乐」或「抖音」App 扫码登录'
            : (widget.adapter.id == 'bodian'
                ? '请使用「波点音乐」App 扫码登录'
                : (widget.adapter.id == 'qq'
                    ? '请使用手机 QQ 扫码登录'
                    : '请使用 ${widget.adapter.displayName} 客户端扫码登录'));
      });
      _pollTimer =
          Timer.periodic(const Duration(milliseconds: 2600), (_) => _poll());
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingQr = false;
        _error = '获取二维码失败，请检查网络后重试';
      });
    }
  }

  Future<void> _poll() async {
    final s = _session;
    if (s == null || !mounted) return;
    try {
      final result = await widget.adapter.pollQrLogin(s);
      if (!mounted) return;
      switch (result.status) {
        case QrLoginStatus.waiting:
          setState(() {
            _statusText = result.message ?? '等待扫码…';
            _error = null;
          });
          break;
        case QrLoginStatus.scanned:
          setState(() {
            _statusText = result.scannedNickname != null
                ? '已扫码 (${result.scannedNickname})，请在手机上确认'
                : (result.message ?? '已扫码，请在手机上确认');
            _error = null;
          });
          break;
        case QrLoginStatus.confirmed:
          _pollTimer?.cancel();
          await widget.appState.completeQrLogin();
          if (mounted) {
            Navigator.of(context).pop(true);
          }
          break;
        case QrLoginStatus.expired:
          _pollTimer?.cancel();
          setState(() {
            _statusText = '二维码已过期，请点击刷新';
            _error = result.message ?? '二维码已过期';
          });
          break;
        case QrLoginStatus.failed:
          _pollTimer?.cancel();
          setState(() {
            _statusText = '登录失败';
            _error = result.message ?? '登录失败，请刷新重试或改用 Cookie 登录';
          });
          break;
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _statusText = '状态检测异常';
        _error = '状态查询失败：${e.toString()}';
      });
    }
  }

  Future<void> _loginWithWebView() async {
    _pollTimer?.cancel();
    setState(() => _error = null);
    try {
      final ok = await WebViewLoginHelper.login(
        context,
        appState: widget.appState,
        adapter: widget.adapter,
      );
      if (ok && mounted) {
        Navigator.of(context).pop(true);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '网页登录失败：$e';
      });
    }
  }

  Future<void> _loginWithCookie() async {
    final raw = _cookieCtrl.text.trim();
    if (raw.isEmpty) return;
    setState(() {
      _submittingCookie = true;
      _error = null;
    });
    try {
      await widget.appState.loginWithCookie(widget.adapter, raw);
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _submittingCookie = false;
        _error = e.toString();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final supportsQr = widget.adapter.capabilities.supportsQrLogin;
    final supportsCookie = widget.adapter.capabilities.supportsCookieLogin;

    return DefaultTabController(
      length: (supportsQr && supportsCookie) ? 2 : 1,
      child: AlertDialog(
        title: Row(
          children: [
            Icon(widget.adapter.icon, color: widget.adapter.accentColor),
            const SizedBox(width: 10),
            Text('登录 ${widget.adapter.displayName}'),
          ],
        ),
        content: SizedBox(
          width: 380,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (supportsQr && supportsCookie)
                const TabBar(
                  tabs: [
                    Tab(text: '扫码登录'),
                    Tab(text: 'Cookie / Token'),
                  ],
                ),
              const SizedBox(height: 16),
              SizedBox(
                height: 280,
                child: TabBarView(
                  children: [
                    if (supportsQr) _buildQrTab(scheme),
                    if (supportsCookie) _buildCookieTab(scheme),
                  ],
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 8),
                Text(
                  _error!,
                  style: TextStyle(color: scheme.error, fontSize: 12.5),
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ],
          ),
        ),
        actions: [
          if (WebViewLoginHelper.isSupported(widget.adapter.id))
            FilledButton.tonalIcon(
              onPressed: _loginWithWebView,
              icon: const Icon(Icons.public_rounded, size: 18),
              label: const Text('网页自动登录'),
            ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
        ],
      ),
    );
  }

  Widget _buildQrTab(ColorScheme scheme) {
    if (_loadingQr) {
      return const Center(child: CircularProgressIndicator());
    }
    final session = _session;
    if (session == null) {
      return Center(
        child: FilledButton.icon(
          onPressed: _initQr,
          icon: const Icon(Icons.refresh_rounded),
          label: const Text('重新获取二维码'),
        ),
      );
    }
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(16),
          ),
          child: session.qrImageBytes != null
              ? Image.memory(session.qrImageBytes!, width: 170, height: 170)
              : QrImageView(
                  data: session.qrContent,
                  size: 170,
                  backgroundColor: Colors.white,
                ),
        ),
        const SizedBox(height: 14),
        Text(
          _statusText,
          textAlign: TextAlign.center,
          style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13),
        ),
        const SizedBox(height: 6),
        TextButton.icon(
          onPressed: _initQr,
          icon: const Icon(Icons.refresh_rounded, size: 18),
          label: const Text('刷新二维码'),
        ),
      ],
    );
  }

  Widget _buildCookieTab(ColorScheme scheme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          widget.adapter.loginHint,
          style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12.5),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _cookieCtrl,
          maxLines: 4,
          decoration: const InputDecoration(
            hintText: '粘贴 Cookie 或 sessionid / MUSIC_U…',
          ),
        ),
        const Spacer(),
        FilledButton(
          onPressed: _submittingCookie ? null : _loginWithCookie,
          child: _submittingCookie
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('验证并登录'),
        ),
      ],
    );
  }
}
