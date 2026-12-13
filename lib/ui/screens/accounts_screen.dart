import 'package:flutter/material.dart';

import '../../app/app_state.dart';
import '../../core/platform/music_platform.dart';
import '../widgets/md3_polygon_refresh.dart';
import '../widgets/qr_login_dialog.dart';

class AccountsScreen extends StatelessWidget {
  const AccountsScreen({super.key, required this.appState});

  final AppState appState;

  @override
  Widget build(BuildContext context) {
    final adapters = appState.registry.all;
    final scheme = Theme.of(context).colorScheme;

    return Md3PolygonRefreshIndicator(
      onRefresh: () async {
        for (final adapter in adapters) {
          if (adapter.isLoggedIn) {
            await adapter.refreshAccount();
          }
        }
        await appState.persistSessions();
      },
      child: ListView.builder(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        itemCount: adapters.length,
        itemBuilder: (context, index) {
        final adapter = adapters[index];
        final account = adapter.currentAccount;
        final supportsLogin = adapter.capabilities.supportsQrLogin ||
            adapter.capabilities.supportsCookieLogin;
        return Card(
          margin: const EdgeInsets.only(bottom: 12),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    CircleAvatar(
                      backgroundColor: adapter.accentColor.withValues(alpha: 0.15),
                      child: Icon(adapter.icon, color: adapter.accentColor),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            adapter.displayName,
                            style: Theme.of(context).textTheme.titleMedium?.copyWith(
                                  fontWeight: FontWeight.bold,
                                ),
                          ),
                          Text(
                            account != null
                                ? '${account.nickname} · ${account.vipLabel ?? ''}'
                                : (supportsLogin
                                    ? '未登录（点击右侧登录后可下载会员音质与个人歌单）'
                                    : '免登录即可使用（支持搜索、歌单解析与下载）'),
                            style: TextStyle(
                              color: account != null
                                  ? scheme.primary
                                  : scheme.onSurfaceVariant,
                              fontSize: 13,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (account != null)
                      OutlinedButton(
                        onPressed: () => appState.logoutPlatform(adapter),
                        child: const Text('退出'),
                      )
                    else if (supportsLogin)
                      FilledButton.icon(
                        onPressed: () => _openLogin(context, adapter),
                        icon: const Icon(Icons.login_rounded, size: 18),
                        label: const Text('登录'),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    if (adapter.capabilities.supportsQrLogin)
                      const _CapChip('扫码登录'),
                    if (adapter.capabilities.supportsSearch)
                      const _CapChip('关键词搜索'),
                    if (adapter.capabilities.supportsUserPlaylists)
                      const _CapChip('我的歌单'),
                    if (adapter.capabilities.supportsPlaylistLink)
                      const _CapChip('链接解析'),
                    _CapChip(
                      '最高 ${adapter.capabilities.supportedQualities.first.shortLabel}',
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
      ),
    );
  }

  Future<void> _openLogin(BuildContext context, MusicPlatformAdapter adapter) async {
    await showDialog<bool>(
      context: context,
      builder: (_) => QrLoginDialog(appState: appState, adapter: adapter),
    );
  }
}

class _CapChip extends StatelessWidget {
  const _CapChip(this.label);

  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(label, style: const TextStyle(fontSize: 11.5)),
    );
  }
}
