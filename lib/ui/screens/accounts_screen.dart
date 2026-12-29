import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart' as mx;

import '../../app/app_state.dart';
import '../../app/ui_style.dart';
import '../../core/platform/music_platform.dart';
import '../widgets/adaptive_controls.dart';
import '../widgets/cached_cover_image.dart';
import '../widgets/md3_polygon_refresh.dart';
import '../widgets/qr_login_dialog.dart';
import '../widgets/session_token_dialogs.dart';
import '../widgets/ui_dialog.dart';

class _PlatformProbeResult {
  const _PlatformProbeResult({
    this.playlistCount,
    this.probeError,
    this.checkedAt,
  });

  final int? playlistCount;
  final String? probeError;
  final DateTime? checkedAt;
}

class AccountsScreen extends StatefulWidget {
  const AccountsScreen({super.key, required this.appState});

  final AppState appState;

  @override
  State<AccountsScreen> createState() => _AccountsScreenState();
}

class _AccountsScreenState extends State<AccountsScreen> {
  final Map<String, _PlatformProbeResult> _probes = {};
  bool _probingAll = false;
  bool _pulling = false;
  String? _expandedId;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _refreshAndProbeAll();
    });
  }

  Future<void> _probeOne(MusicPlatformAdapter adapter) async {
    try {
      if (adapter.isLoggedIn) {
        await adapter.refreshAccount();
      }
      int? count;
      if (adapter.isLoggedIn && adapter.capabilities.supportsUserPlaylists) {
        final pls = await adapter.getUserPlaylists();
        count = pls.length;
      }
      if (!mounted) return;
      setState(() {
        _probes[adapter.id] = _PlatformProbeResult(
          playlistCount: count,
          checkedAt: DateTime.now(),
        );
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _probes[adapter.id] = _PlatformProbeResult(
          probeError: e.toString(),
          checkedAt: DateTime.now(),
        );
      });
    }
  }

  Future<void> _refreshAndProbeAll({bool pulling = false}) async {
    if (!mounted || _probingAll) return;
    setState(() {
      _probingAll = true;
      _pulling = pulling;
    });
    try {
      await Future.wait(widget.appState.registry.all.map(_probeOne));
      await widget.appState.persistSessions();
    } finally {
      if (mounted) {
        setState(() => _probingAll = false);
      }
    }
  }

  Future<void> _openLogin(MusicPlatformAdapter adapter) async {
    final ok = await showUiDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) =>
          QrLoginDialog(appState: widget.appState, adapter: adapter),
    );
    if (ok == true && mounted) {
      setState(() => _expandedId = null);
      await _probeOne(adapter);
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('已登录 ${adapter.displayName}')));
    }
  }

  Future<void> _confirmLogout(MusicPlatformAdapter adapter) async {
    final ok = await showUiDialog<bool>(
      context: context,
      builder: (ctx) => UiDialog(
        title: Text('退出 ${adapter.displayName}？'),
        content: const Text('退出后将清除本地登录凭证，需要重新登录才能拉取个人歌单与会员音质。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('确认退出'),
          ).forUi(context, primary: true),
        ],
      ),
    );
    if (ok == true && mounted) {
      await widget.appState.logoutPlatform(adapter);
      if (mounted) {
        setState(() {
          _probes.remove(adapter.id);
          _expandedId = null;
        });
      }
    }
  }

  Future<void> _exportSessionToken(MusicPlatformAdapter adapter) async {
    final token = widget.appState.exportPortableSessionToken(adapter);
    if (token == null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('当前账号没有可导出的登录会话')));
      return;
    }
    await showExportSessionTokenDialog(
      context,
      platformName: adapter.displayName,
      token: token,
    );
  }

  Future<void> _importSessionToken() async {
    final account = await showImportSessionTokenDialog(
      context,
      appState: widget.appState,
    );
    if (account == null || !mounted) return;
    final adapter = widget.appState.registry.byId(account.platformId);
    if (adapter != null) await _probeOne(adapter);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          '已导入并验证 ${adapter?.displayName ?? account.platformId} 完整登录身份',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final miuix = AppUi.isMiuix(context);
    final scheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: widget.appState,
      builder: (context, _) {
        final adapters = widget.appState.registry.all;
        final signedIn = adapters.where((a) => a.isLoggedIn).toList();
        final others = adapters.where((a) => !a.isLoggedIn).toList();
        final vipCount = signedIn
            .where((a) => a.currentAccount?.isVip == true)
            .length;
        return Scaffold(
          appBar: AppBar(
            title: const Text('平台账号'),
            actions: [
              if (_probingAll && !_pulling)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: miuix
                      ? mx.MiuixInfiniteProgressIndicator(size: 20)
                      : const SizedBox.square(
                          dimension: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                )
              else
                IconButton(
                  tooltip: '刷新并检测所有平台',
                  onPressed: _probingAll ? null : _refreshAndProbeAll,
                  icon: const Icon(Icons.refresh_rounded),
                ).forUi(context),
            ],
          ).forUi(context),
          body: SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                child: Md3PolygonRefreshIndicator(
                  onRefresh: () => _refreshAndProbeAll(pulling: true),
                  failed: () => _probes.values.any((p) => p.probeError != null),
                  child: ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
                    children: [
                      if (signedIn.isNotEmpty)
                        _group(
                          context,
                          '已登录 ${signedIn.length} / ${adapters.length}',
                          signedIn,
                          note: vipCount > 0 ? '会员 $vipCount 个' : null,
                        ),
                      if (signedIn.isNotEmpty && others.isNotEmpty)
                        const SizedBox(height: 20),
                      if (others.isNotEmpty)
                        _group(
                          context,
                          signedIn.isEmpty ? '音乐平台' : '其他平台',
                          others,
                        ),
                      const SizedBox(height: 16),
                      Align(
                        child: miuix
                            ? mx.MiuixPressable(
                                onPressed: _importSessionToken,
                                shape: const mx.MiuixSquircleBorder(
                                  cornerRadius: 14,
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 16,
                                    vertical: 12,
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      mx.MiuixIcon(
                                        vector: mx.MiuixIcons.os4.import,
                                        size: 19,
                                        tint: scheme.primary,
                                      ),
                                      const SizedBox(width: 8),
                                      Text(
                                        '导入登录身份',
                                        style: TextStyle(
                                          color: scheme.primary,
                                          fontWeight: FontWeight.w500,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              )
                            : TextButton.icon(
                                onPressed: _importSessionToken,
                                icon: const Icon(Icons.file_download_outlined),
                                label: const Text('导入登录身份'),
                              ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _group(
    BuildContext context,
    String title,
    List<MusicPlatformAdapter> adapters, {
    String? note,
  }) {
    final miuix = AppUi.isMiuix(context);
    final scheme = Theme.of(context).colorScheme;
    final rows = Column(
      children: [for (final adapter in adapters) _platform(context, adapter)],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 14, right: 14, bottom: 8),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: Theme.of(context).textTheme.labelLarge?.copyWith(
                    color: miuix ? scheme.onSurfaceVariant : scheme.primary,
                  ),
                ),
              ),
              if (note != null)
                Text(
                  note,
                  style: Theme.of(context).textTheme.bodySmall
                      ?.copyWith(color: scheme.onSurfaceVariant),
                ),
            ],
          ),
        ),
        if (miuix)
          mx.MiuixCard(child: rows)
        else
          Card.filled(
            margin: EdgeInsets.zero,
            clipBehavior: Clip.antiAlias,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(24),
            ),
            child: rows,
          ),
      ],
    );
  }

  Widget _platform(BuildContext context, MusicPlatformAdapter adapter) {
    final scheme = Theme.of(context).colorScheme;
    final miuix = AppUi.isMiuix(context);
    final account = adapter.currentAccount;
    final probe = _probes[adapter.id];
    final caps = adapter.capabilities;
    final supportsLogin =
        caps.supportsQrLogin ||
        caps.supportsCookieLogin ||
        caps.supportsSmsLogin ||
        caps.supportsPasswordLogin;
    final canLogin = account == null && supportsLogin;
    final expanded = _expandedId == adapter.id;
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 240);
    final avatar = account?.avatarUrl?.isNotEmpty == true
        ? CachedCoverImage(
            url: account!.avatarUrl,
            width: 40,
            height: 40,
            borderRadius: 20,
            fallbackIcon: adapter.icon,
          )
        : CircleAvatar(
            radius: 20,
            backgroundColor: adapter.accentColor.withValues(alpha: .12),
            child: Icon(adapter.icon, color: adapter.accentColor, size: 22),
          );
    final subtitle = probe?.probeError != null
        ? '检测异常，点按查看'
        : account?.nickname ?? (supportsLogin ? null : '免登录');
    final expand = AnimatedRotation(
      duration: duration,
      turns: expanded ? .25 : 0,
      curve: Curves.easeOutCubic,
      child: miuix
          ? mx.MiuixIcon(
              vector: mx.MiuixIcons.os4.chevronForward,
              size: 18,
              tint: scheme.onSurfaceVariant,
            )
          : Icon(Icons.chevron_right_rounded, color: scheme.onSurfaceVariant),
    );
    void toggle() => setState(() => _expandedId = expanded ? null : adapter.id);
    final title = Text(
      adapter.displayName,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: 16,
        fontWeight: FontWeight.w600,
        color: scheme.onSurface,
      ),
    );
    final caption = subtitle == null
        ? null
        : Text(
            subtitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 13,
              color: probe?.probeError == null
                  ? scheme.onSurfaceVariant
                  : scheme.error,
            ),
          );
    final trailing = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (account?.isVip == true)
          Padding(
            padding: const EdgeInsets.only(right: 6),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: MediaQuery.sizeOf(context).width * .22,
              ),
              child: Text(
                account!.vipLabel ?? 'VIP',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: scheme.primary,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        expand,
      ],
    );
    return Column(
      key: ValueKey(adapter.id),
      children: [
        Row(
          children: [
            Expanded(
              child: Semantics(
                expanded: expanded,
                child: miuix
                    ? mx.MiuixBasicComponent(
                        onClick: toggle,
                        insideMargin: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 13,
                        ),
                        startAction: avatar,
                        content: [title, ?caption],
                        endActions: canLogin ? null : [trailing],
                      )
                    : ListTile(
                        onTap: toggle,
                        minTileHeight: 68,
                        leading: avatar,
                        title: title,
                        subtitle: caption,
                        trailing: canLogin ? null : trailing,
                      ),
              ),
            ),
            if (canLogin)
              Padding(
                padding: const EdgeInsets.only(right: 14),
                child: miuix
                    ? mx.MiuixTextButton(
                        '登录',
                        onPressed: () => _openLogin(adapter),
                        minWidth: 68,
                        minHeight: 40,
                        insideMargin: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 6,
                        ),
                        textStyle: TextStyle(
                          color: scheme.primary,
                          fontWeight: FontWeight.w600,
                          fontSize: 15,
                        ),
                      )
                    : FilledButton.tonal(
                        onPressed: () => _openLogin(adapter),
                        child: const Text('登录'),
                      ),
              ),
          ],
        ),
        AnimatedSize(
          duration: duration,
          alignment: Alignment.topCenter,
          curve: Curves.easeOutCubic,
          child: expanded
              ? _details(context, adapter, supportsLogin)
              : const SizedBox(width: double.infinity),
        ),
      ],
    );
  }

  Widget _details(
    BuildContext context,
    MusicPlatformAdapter adapter,
    bool supportsLogin,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final account = adapter.currentAccount;
    final caps = adapter.capabilities;
    final probe = _probes[adapter.id];
    final time = probe?.checkedAt;
    final features = [
      if (caps.supportsSearch) '搜索歌曲',
      if (caps.supportsUserPlaylists && (account != null || !supportsLogin))
        '我的歌单',
      if (caps.supportsPlaylistLink) '链接解析',
    ];
    final unsupported = [
      if (!caps.supportsSearch) '搜索歌曲',
      if (!caps.supportsUserPlaylists) '我的歌单',
      if (!caps.supportsPlaylistLink) '链接解析',
    ];
    final quality = caps.supportedQualities.firstOrNull?.shortLabel ?? '标准';
    Widget field(String name, String value, {bool error = false}) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 82,
            child: Text(name, style: TextStyle(color: scheme.onSurfaceVariant)),
          ),
          Expanded(
            child: Text(
              value,
              style: TextStyle(color: error ? scheme.error : scheme.onSurface),
            ),
          ),
        ],
      ),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 0, 18, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (account != null) field('账号 ID', account.userId),
          if (probe?.playlistCount case final count?) field('个人歌单', '$count 个'),
          if (features.isNotEmpty) field('可用功能', features.join(' · ')),
          if (account == null && supportsLogin && caps.supportsUserPlaylists)
            field('登录后可用', '我的歌单'),
          if (unsupported.isNotEmpty) field('暂不支持', unsupported.join(' · ')),
          field(
            '音质',
            account?.isVip == true
                ? '最高 $quality'
                : account == null && supportsLogin
                ? '登录后查看会员音质'
                : '免费或标准音质',
          ),
          if (probe?.probeError case final message?)
            field('检测异常', message, error: true)
          else if (time != null && account != null)
            field('上次检测', TimeOfDay.fromDateTime(time).format(context)),
          if (account != null) ...[
            const SizedBox(height: 10),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: 10,
              runSpacing: 6,
              children: [
                TextButton(
                  onPressed: () => _exportSessionToken(adapter),
                  child: const Text('导出登录身份'),
                ).forUi(context),
                TextButton(
                  onPressed: () => _confirmLogout(adapter),
                  child: Text('退出登录', style: TextStyle(color: scheme.error)),
                ).forUi(context),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
