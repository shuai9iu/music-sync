import 'package:flutter/material.dart';

import '../../app/app_state.dart';
import '../../core/platform/music_platform.dart';
import '../widgets/cached_cover_image.dart';
import '../widgets/md3_polygon_refresh.dart';
import '../widgets/qr_login_dialog.dart';
import '../widgets/session_token_dialogs.dart';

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

  Future<void> _refreshAndProbeAll() async {
    if (_probingAll) return;
    setState(() => _probingAll = true);
    try {
      await Future.wait(
        widget.appState.registry.all.map(_probeOne),
      );
      await widget.appState.persistSessions();
    } finally {
      if (mounted) {
        setState(() => _probingAll = false);
      }
    }
  }

  Future<void> _openLogin(MusicPlatformAdapter adapter) async {
    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => QrLoginDialog(appState: widget.appState, adapter: adapter),
    );
    if (ok == true && mounted) {
      await _probeOne(adapter);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已登录 ${adapter.displayName}')),
      );
    }
  }

  Future<void> _confirmLogout(MusicPlatformAdapter adapter) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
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
          ),
        ],
      ),
    );
    if (ok == true) {
      await widget.appState.logoutPlatform(adapter);
      if (mounted) {
        setState(() => _probes.remove(adapter.id));
      }
    }
  }

  Future<void> _exportSessionToken(MusicPlatformAdapter adapter) async {
    final token = widget.appState.exportPortableSessionToken(adapter);
    if (token == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('当前账号没有可导出的登录会话')),
      );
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
      SnackBar(content: Text('已导入并验证 ${adapter?.displayName ?? account.platformId} 登录令牌')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: widget.appState,
      builder: (context, _) {
        final adapters = widget.appState.registry.all;
        final loggedInCount = adapters.where((a) => a.isLoggedIn).length;
        final vipCount = adapters
            .where((a) => a.currentAccount?.isVip == true)
            .length;

        return Scaffold(
          appBar: AppBar(
            title: const Text('平台账号与可用性'),
            actions: [
              IconButton(
                tooltip: '导入登录令牌',
                onPressed: _importSessionToken,
                icon: const Icon(Icons.key_rounded),
              ),
              if (_probingAll)
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 16),
                  child: SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                )
              else
                IconButton(
                  tooltip: '刷新并检测所有平台',
                  onPressed: _refreshAndProbeAll,
                  icon: const Icon(Icons.refresh_rounded),
                ),
            ],
          ),
          body: Md3PolygonRefreshIndicator(
            onRefresh: _refreshAndProbeAll,
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.all(16),
              children: [
                Card.filled(
                  color: scheme.primaryContainer.withValues(alpha: 0.45),
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Row(
                      children: [
                        Icon(Icons.verified_user_rounded,
                            color: scheme.primary),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '已登录 $loggedInCount / ${adapters.length} 个平台 · 会员 $vipCount 个',
                                style: const TextStyle(
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                '下拉或点击右上角刷新，可实时检测各平台接口连通性与当前账号可用功能。',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                for (final adapter in adapters)
                  _buildPlatformCard(context, scheme, adapter),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildPlatformCard(
    BuildContext context,
    ColorScheme scheme,
    MusicPlatformAdapter adapter,
  ) {
    final account = adapter.currentAccount;
    final probe = _probes[adapter.id];
    final caps = adapter.capabilities;
    final supportsLogin = caps.supportsQrLogin ||
        caps.supportsCookieLogin ||
        caps.supportsSmsLogin ||
        caps.supportsPasswordLogin;
    final isVip = account?.isVip == true;
    final maxQuality = caps.supportedQualities.isNotEmpty
        ? caps.supportedQualities.first.shortLabel
        : '标准';

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                if (account?.avatarUrl != null &&
                    account!.avatarUrl!.isNotEmpty)
                  CachedCoverImage(
                    url: account.avatarUrl,
                    width: 44,
                    height: 44,
                    borderRadius: 22,
                    fallbackIcon: adapter.icon,
                  )
                else
                  CircleAvatar(
                    radius: 22,
                    backgroundColor:
                        adapter.accentColor.withValues(alpha: 0.14),
                    child: Icon(adapter.icon, color: adapter.accentColor),
                  ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Text(
                            adapter.displayName,
                            style: Theme.of(context)
                                .textTheme
                                .titleMedium
                                ?.copyWith(fontWeight: FontWeight.bold),
                          ),
                          const SizedBox(width: 8),
                          if (account != null)
                            _StatusPill(
                              label: isVip
                                  ? (account.vipLabel ?? 'VIP')
                                  : '已登录',
                              bg: isVip
                                  ? scheme.primaryContainer
                                  : scheme.secondaryContainer,
                              fg: isVip
                                  ? scheme.onPrimaryContainer
                                  : scheme.onSecondaryContainer,
                            )
                          else
                            _StatusPill(
                              label: supportsLogin ? '未登录' : '免登录',
                              bg: scheme.surfaceContainerHighest,
                              fg: scheme.onSurfaceVariant,
                            ),
                        ],
                      ),
                      const SizedBox(height: 3),
                      Text(
                        account != null
                            ? '账号：${account.nickname} (ID: ${account.userId})'
                            : (supportsLogin
                                ? '登录后可拉取个人歌单并解锁账号会员音质'
                                : '免登录即可使用基础搜索、链接解析与下载'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                if (account != null) ...[
                  IconButton(
                    tooltip: '导出登录令牌',
                    onPressed: () => _exportSessionToken(adapter),
                    icon: const Icon(Icons.key_rounded),
                  ),
                  OutlinedButton(
                    onPressed: () => _confirmLogout(adapter),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: scheme.error,
                    ),
                    child: const Text('退出'),
                  ),
                ] else if (supportsLogin)
                  FilledButton.tonalIcon(
                    onPressed: () => _openLogin(adapter),
                    icon: const Icon(Icons.login_rounded, size: 18),
                    label: const Text('登录'),
                  ),
              ],
            ),
            if (account != null || probe != null) ...[
              const SizedBox(height: 10),
              Container(
                width: double.infinity,
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Wrap(
                  spacing: 14,
                  runSpacing: 4,
                  children: [
                    if (probe?.playlistCount != null)
                      _MetaItem(
                        icon: Icons.library_music_rounded,
                        label: '个人歌单 ${probe!.playlistCount} 个',
                      ),
                    _MetaItem(
                      icon: Icons.high_quality_rounded,
                      label: isVip
                          ? '支持最高 $maxQuality'
                          : '非会员仅限免费/标准音质',
                    ),
                    if (probe?.probeError != null)
                      _MetaItem(
                        icon: Icons.warning_amber_rounded,
                        label: '检测异常：${probe!.probeError}',
                        color: scheme.error,
                      ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 10),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                _AvailabilityChip(
                  label: '搜索歌曲',
                  available: caps.supportsSearch,
                ),
                _AvailabilityChip(
                  label: '我的歌单',
                  available: caps.supportsUserPlaylists &&
                      (!supportsLogin || account != null),
                  locked: caps.supportsUserPlaylists &&
                      supportsLogin &&
                      account == null,
                ),
                _AvailabilityChip(
                  label: '链接解析',
                  available: caps.supportsPlaylistLink,
                ),
                _AvailabilityChip(
                  label: 'VIP / 无损',
                  available: isVip,
                  locked: account == null && supportsLogin,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _StatusPill extends StatelessWidget {
  const _StatusPill({
    required this.label,
    required this.bg,
    required this.fg,
  });

  final String label;
  final Color bg;
  final Color fg;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: fg,
        ),
      ),
    );
  }
}

class _MetaItem extends StatelessWidget {
  const _MetaItem({
    required this.icon,
    required this.label,
    this.color,
  });

  final IconData icon;
  final String label;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final c = color ?? Theme.of(context).colorScheme.onSurfaceVariant;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 14, color: c),
        const SizedBox(width: 5),
        Flexible(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12, color: c),
          ),
        ),
      ],
    );
  }
}

class _AvailabilityChip extends StatelessWidget {
  const _AvailabilityChip({
    required this.label,
    required this.available,
    this.locked = false,
  });

  final String label;
  final bool available;
  final bool locked;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final IconData icon;
    final Color fg;
    final Color bg;
    if (available) {
      icon = Icons.check_circle_rounded;
      fg = scheme.primary;
      bg = scheme.primaryContainer.withValues(alpha: 0.45);
    } else if (locked) {
      icon = Icons.lock_outline_rounded;
      fg = scheme.onSurfaceVariant;
      bg = scheme.surfaceContainerHighest.withValues(alpha: 0.7);
    } else {
      icon = Icons.cancel_outlined;
      fg = scheme.error.withValues(alpha: 0.85);
      bg = scheme.errorContainer.withValues(alpha: 0.4);
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13.5, color: fg),
          const SizedBox(width: 5),
          Text(
            locked ? '$label (需登录)' : label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w500,
              color: fg,
            ),
          ),
        ],
      ),
    );
  }
}
