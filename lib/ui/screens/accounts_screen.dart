import 'package:flutter/material.dart';

import '../../app/app_state.dart';
import '../../core/platform/music_platform.dart';
import '../widgets/qr_login_dialog.dart';

class AccountsScreen extends StatelessWidget {
  const AccountsScreen({super.key, required this.appState});

  final AppState appState;

  @override
  Widget build(BuildContext context) {
    final adapters = appState.registry.all;
    final scheme = Theme.of(context).colorScheme;

    return ListView.builder(
      padding: const EdgeInsets.all(16),
      itemCount: adapters.length + 1,
      itemBuilder: (context, index) {
        if (index == adapters.length) {
          return Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  Icon(Icons.extension_rounded, color: scheme.primary),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      '可扩展平台架构：已预留统一 MusicPlatformAdapter 接口，后续可无缝接入 QQ 音乐等更多平台。',
                      style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13),
                    ),
                  ),
                ],
              ),
            ),
          );
        }

        final adapter = adapters[index];
        final account = adapter.currentAccount;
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
                                : '未登录（点击右侧登录后可下载会员音质与个人歌单）',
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
                    else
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
