import 'dart:async';

import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../app/app_state.dart';
import '../../core/platform/music_platform.dart';
import '../../core/services/portable_session_token.dart';
import 'adaptive_controls.dart';
import 'soda_second_verification_page.dart';
import 'ui_dialog.dart';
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
  bool _sendingSms = false;
  bool _submittingSms = false;
  bool _submittingPwd = false;
  bool _obscurePwd = true;
  int _smsCooldown = 0;
  String? _error;
  String? _pendingVerifyUrl;
  Timer? _pollTimer;
  Timer? _smsTimer;
  bool _pollInFlight = false;
  final TextEditingController _cookieCtrl = TextEditingController();
  final TextEditingController _phoneCtrl = TextEditingController();
  final TextEditingController _codeCtrl = TextEditingController();
  final TextEditingController _accountCtrl = TextEditingController();
  final TextEditingController _passwordCtrl = TextEditingController();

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
    _smsTimer?.cancel();
    _cookieCtrl.dispose();
    _phoneCtrl.dispose();
    _codeCtrl.dispose();
    _accountCtrl.dispose();
    _passwordCtrl.dispose();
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
      unawaited(widget.appState.persistSessions());
      if (!mounted) return;
      setState(() {
        _session = session;
        _loadingQr = false;
        _statusText = widget.adapter.id == 'soda'
            ? '请使用「汽水音乐」App 内的扫一扫登录'
            : (widget.adapter.id == 'bodian'
                  ? '请使用「波点音乐」App 扫码登录'
                  : (widget.adapter.id == 'qq'
                        ? '请使用手机 QQ 扫码登录'
                        : '请使用 ${widget.adapter.displayName} 客户端扫码登录'));
        _error = session.warning;
      });
      _schedulePoll();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingQr = false;
        _error = e.toString();
        _statusText = '获取二维码失败';
      });
    }
  }

  void _schedulePoll({Duration delay = const Duration(seconds: 3)}) {
    _pollTimer?.cancel();
    if (!mounted) return;
    _pollTimer = Timer(delay, _poll);
  }

  Future<void> _poll() async {
    final s = _session;
    if (s == null || !mounted || _pollInFlight) return;
    _pollTimer?.cancel();
    _pollInFlight = true;
    try {
      final result = await widget.adapter.pollQrLogin(s);
      if (!mounted) return;
      switch (result.status) {
        case QrLoginStatus.waiting:
          setState(() {
            _statusText = result.message ?? '等待扫码…';
            _error = null;
          });
          _schedulePoll();
          break;
        case QrLoginStatus.scanned:
          setState(() {
            _statusText = result.scannedNickname != null
                ? '已扫码 (${result.scannedNickname})，请在手机上确认'
                : (result.message ?? '已扫码，请在手机上确认');
            _error = null;
          });
          _schedulePoll();
          break;
        case QrLoginStatus.verificationRequired:
          _pollTimer?.cancel();
          if (result.verificationUrl != null) {
            await _openQrVerification(result);
          } else {
            await _completeSecondVerification(result);
          }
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
      _pollTimer?.cancel();
      if (!mounted) return;
      setState(() {
        _statusText = '状态检测异常';
        _error = '状态查询失败：${e.toString()}';
      });
    } finally {
      _pollInFlight = false;
    }
  }

  Map<String, String> _verificationCookies() {
    final adapter = widget.adapter;
    return adapter is BrowserVerificationCookieSource
        ? (adapter as BrowserVerificationCookieSource)
              .browserVerificationCookies()
        : const {};
  }

  Future<void> _openQrVerification(QrPollResult result) async {
    if (!mounted) return;
    setState(() {
      _statusText = '需要在网页中完成安全验证';
      _error = result.message ?? '网易云要求完成安全验证';
    });
    final cookieText = await WebViewLoginHelper.openVerificationWindow(
      context,
      title: '${widget.adapter.displayName} 安全验证',
      url: result.verificationUrl!,
      cookies: _verificationCookies(),
    );
    if (!mounted) return;
    if (cookieText != null && cookieText.isNotEmpty) {
      try {
        await widget.appState.loginWithCookie(widget.adapter, cookieText);
        if (mounted) Navigator.of(context).pop(true);
        return;
      } catch (_) {
        // The verification page may only have completed an environment check.
        // Poll the original QR key once more when no account cookie was issued.
      }
    }
    await widget.appState.persistSessions();
    if (!mounted) return;
    setState(() {
      _statusText = '正在确认验证结果…';
      _error = null;
    });
    _schedulePoll(delay: const Duration(milliseconds: 300));
  }

  Future<void> _completeSecondVerification(QrPollResult initial) async {
    var current = initial;
    while (mounted && current.status == QrLoginStatus.verificationRequired) {
      final platform = widget.adapter;
      final challenge = current.verification;
      if (platform is! BrowserSecondVerificationSource || challenge == null) {
        setState(() {
          _statusText = '登录失败';
          _error = '当前平台没有可用的二次验证实现';
        });
        return;
      }
      final verificationPlatform = platform as BrowserSecondVerificationSource;
      final next = await Navigator.of(context).push<QrPollResult>(
        MaterialPageRoute(
          fullscreenDialog: true,
          builder: (_) => SodaSecondVerificationPage(
            platform: verificationPlatform,
            challenge: challenge,
          ),
        ),
      );
      if (!mounted) return;
      if (next == null) {
        setState(() {
          _statusText = '已取消安全验证';
          _error = '请重新扫码或刷新二维码';
        });
        return;
      }
      current = next;
    }
    if (!mounted) return;
    switch (current.status) {
      case QrLoginStatus.confirmed:
        await widget.appState.completeQrLogin();
        if (mounted) Navigator.of(context).pop(true);
        break;
      case QrLoginStatus.waiting:
      case QrLoginStatus.scanned:
        setState(() {
          _statusText = current.message ?? '正在确认登录…';
          _error = null;
        });
        _schedulePoll();
        break;
      case QrLoginStatus.expired:
        setState(() {
          _statusText = '二维码已过期，请点击刷新';
          _error = current.message ?? '二维码已过期';
        });
        break;
      case QrLoginStatus.failed:
        setState(() {
          _statusText = '登录失败';
          _error = current.message ?? '二次验证未完成';
        });
        break;
      case QrLoginStatus.verificationRequired:
        break;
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
      if (raw.startsWith('MS-SESSION-1.') || raw.startsWith('MS-SESSION-2.')) {
        final payload = PortableSessionToken.decode(raw);
        if (payload.platformId != widget.adapter.id) {
          throw const FormatException('该登录令牌属于其他平台，请从账号页顶部导入');
        }
        await widget.appState.importPortableSessionToken(raw);
      } else {
        await widget.appState.loginWithCookie(widget.adapter, raw);
      }
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _submittingCookie = false;
        _error = e.toString();
      });
    }
  }

  Future<void> _handleAuthError(Object e) async {
    if (!mounted) return;
    if (e is VerificationRequiredException) {
      final useOfficialWebLogin =
          widget.adapter.id == 'netease' &&
          e.verifyUrl == null &&
          WebViewLoginHelper.isSupported(widget.adapter.id);
      setState(() {
        _pendingVerifyUrl = e.verifyUrl;
        _error = useOfficialWebLogin
            ? '${e.message}（正在切换到网易云官方网页登录）'
            : (e.verifyUrl != null
                  ? '${e.message}（请在弹出窗口中完成验证后重试）'
                  : '${e.message}（请使用「网页自动登录」或「扫码登录」）');
      });
      if (useOfficialWebLogin) {
        await _loginWithWebView();
        return;
      }
      if (e.verifyUrl != null) {
        final cookieText = await WebViewLoginHelper.openVerificationWindow(
          context,
          title: '${widget.adapter.displayName} 人机验证',
          url: e.verifyUrl!,
          cookies: _verificationCookies(),
        );
        if (cookieText != null && cookieText.isNotEmpty) {
          try {
            await widget.appState.loginWithCookie(widget.adapter, cookieText);
            if (mounted) Navigator.of(context).pop(true);
            return;
          } catch (_) {
            // Keep the original verification error visible when the page did
            // not issue a usable account session yet.
          }
        }
      }
      return;
    }
    setState(() {
      _pendingVerifyUrl = null;
      _error = e.toString();
    });
  }

  Future<void> _sendSmsCode() async {
    final phone = _phoneCtrl.text.trim();
    if (phone.isEmpty) {
      setState(() => _error = '请输入手机号');
      return;
    }
    setState(() {
      _sendingSms = true;
      _error = null;
      _pendingVerifyUrl = null;
    });
    try {
      await widget.adapter.sendSmsCode(phone);
      await widget.appState.persistSessions();
      if (!mounted) return;
      _smsTimer?.cancel();
      setState(() {
        _sendingSms = false;
        _smsCooldown = 60;
      });
      _smsTimer = Timer.periodic(const Duration(seconds: 1), (t) {
        if (!mounted || _smsCooldown <= 1) {
          t.cancel();
          if (mounted) setState(() => _smsCooldown = 0);
        } else {
          setState(() => _smsCooldown--);
        }
      });
    } catch (e) {
      await widget.appState.persistSessions();
      if (!mounted) return;
      setState(() => _sendingSms = false);
      await _handleAuthError(e);
    }
  }

  Future<void> _loginWithSmsCode() async {
    final phone = _phoneCtrl.text.trim();
    final code = _codeCtrl.text.trim();
    if (phone.isEmpty || code.isEmpty) {
      setState(() => _error = '请输入手机号和验证码');
      return;
    }
    setState(() {
      _submittingSms = true;
      _error = null;
      _pendingVerifyUrl = null;
    });
    try {
      await widget.appState.loginWithSmsCode(widget.adapter, phone, code);
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _submittingSms = false);
      await _handleAuthError(e);
    }
  }

  Future<void> _loginWithPassword() async {
    final account = _accountCtrl.text.trim();
    final password = _passwordCtrl.text;
    if (account.isEmpty || password.isEmpty) {
      setState(() => _error = '请输入账号和密码');
      return;
    }
    setState(() {
      _submittingPwd = true;
      _error = null;
      _pendingVerifyUrl = null;
    });
    try {
      await widget.appState.loginWithPassword(
        widget.adapter,
        account,
        password,
      );
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _submittingPwd = false);
      await _handleAuthError(e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final supportsQr = widget.adapter.capabilities.supportsQrLogin;
    final supportsPassword = widget.adapter.capabilities.supportsPasswordLogin;
    final supportsSms = widget.adapter.capabilities.supportsSmsLogin;
    final supportsCookie = widget.adapter.capabilities.supportsCookieLogin;
    final tabs = <Tab>[
      if (supportsQr) const Tab(text: '扫码登录'),
      if (supportsPassword) const Tab(text: '密码登录'),
      if (supportsSms) const Tab(text: '验证码登录'),
      if (supportsCookie) const Tab(text: 'Cookie / Token'),
    ];
    final views = <Widget>[
      if (supportsQr) _buildQrTab(scheme),
      if (supportsPassword) _buildPasswordTab(scheme),
      if (supportsSms) _buildSmsTab(scheme),
      if (supportsCookie) _buildCookieTab(scheme),
    ];

    return DefaultTabController(
      length: tabs.length,
      child: UiDialog(
        scrollable: true,
        title: Row(
          children: [
            Icon(widget.adapter.icon, color: widget.adapter.accentColor),
            const SizedBox(width: 10),
            Text('登录 ${widget.adapter.displayName}'),
          ],
        ),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (tabs.length > 1)
                TabBar(
                  isScrollable: tabs.length > 2,
                  tabAlignment: tabs.length > 2
                      ? TabAlignment.start
                      : TabAlignment.fill,
                  tabs: tabs,
                ),
              const SizedBox(height: 16),
              SizedBox(height: 280, child: TabBarView(children: views)),
              if (_error != null) ...[
                const SizedBox(height: 8),
                Text(
                  _error!,
                  style: TextStyle(color: scheme.error, fontSize: 12.5),
                  maxLines: 5,
                  overflow: TextOverflow.ellipsis,
                ),
                if (_pendingVerifyUrl != null) ...[
                  const SizedBox(height: 4),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: () =>
                          WebViewLoginHelper.openVerificationWindow(
                            context,
                            title: '${widget.adapter.displayName} 人机验证',
                            url: _pendingVerifyUrl!,
                            cookies: _verificationCookies(),
                          ),
                      icon: const Icon(Icons.verified_user_outlined, size: 16),
                      label: const Text('打开人机验证窗口'),
                    ),
                  ),
                ],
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
            ).forUi(context),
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
        ).forUi(context, primary: true),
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
            hintText: '粘贴完整 Cookie，或导入 MS-SESSION 登录身份令牌',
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
        ).forUi(context, primary: true),
      ],
    );
  }

  Widget _buildPasswordTab(ColorScheme scheme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          widget.adapter.id == 'netease'
              ? '支持手机号或邮箱 + 密码登录网易云音乐。'
              : '支持手机号或用户名 + 密码登录 ${widget.adapter.displayName}。',
          style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12.5),
        ),
        const SizedBox(height: 14),
        TextField(
          controller: _accountCtrl,
          decoration: InputDecoration(
            labelText: widget.adapter.id == 'netease'
                ? '手机号 / 邮箱'
                : '手机号 / 用户名',
            prefixIcon: const Icon(Icons.person_outline_rounded),
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _passwordCtrl,
          obscureText: _obscurePwd,
          decoration: InputDecoration(
            labelText: '密码',
            prefixIcon: const Icon(Icons.lock_outline_rounded),
            suffixIcon: IconButton(
              onPressed: () => setState(() => _obscurePwd = !_obscurePwd),
              icon: Icon(
                _obscurePwd
                    ? Icons.visibility_outlined
                    : Icons.visibility_off_outlined,
              ),
            ),
          ),
        ),
        const Spacer(),
        FilledButton(
          onPressed: _submittingPwd ? null : _loginWithPassword,
          child: _submittingPwd
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('登录'),
        ).forUi(context, primary: true),
      ],
    );
  }

  Widget _buildSmsTab(ColorScheme scheme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          '使用手机号接收 ${widget.adapter.displayName} 短信验证码，可直接获取完整客户端权限。',
          style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12.5),
        ),
        const SizedBox(height: 14),
        TextField(
          controller: _phoneCtrl,
          keyboardType: TextInputType.phone,
          decoration: const InputDecoration(
            labelText: '手机号码',
            hintText: '请输入 11 位手机号',
            prefixIcon: Icon(Icons.phone_android_rounded),
          ),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _codeCtrl,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: '短信验证码',
                  hintText: '输入验证码',
                  prefixIcon: Icon(Icons.sms_outlined),
                ),
              ),
            ),
            const SizedBox(width: 10),
            FilledButton.tonal(
              onPressed: (_sendingSms || _smsCooldown > 0)
                  ? null
                  : _sendSmsCode,
              child: _sendingSms
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Text(_smsCooldown > 0 ? '${_smsCooldown}s' : '获取验证码'),
            ).forUi(context),
          ],
        ),
        const Spacer(),
        FilledButton(
          onPressed: _submittingSms ? null : _loginWithSmsCode,
          child: _submittingSms
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('验证并登录'),
        ).forUi(context, primary: true),
      ],
    );
  }
}
