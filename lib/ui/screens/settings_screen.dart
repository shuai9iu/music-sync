import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/app_state.dart';
import '../../core/models/audio_quality.dart';
import '../../core/platform/music_platform.dart';
import '../../core/services/platform_storage_service.dart';
import '../../core/services/update_service.dart';
import '../widgets/md3_pill_switcher.dart';
import '../widgets/qr_login_dialog.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, required this.appState});

  final AppState appState;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  static const List<AudioQuality> _allowedQualities = [
    AudioQuality.hires,
    AudioQuality.lossless,
    AudioQuality.high,
    AudioQuality.standard,
  ];

  static const List<({String template, String label, String preview})>
      _namingPresets = [
    (
      template: '{artist} - {title}',
      label: '歌手 - 歌名（推荐）',
      preview: '周杰伦 - 稻香.flac',
    ),
    (
      template: '{title} - {artist}',
      label: '歌名 - 歌手',
      preview: '稻香 - 周杰伦.flac',
    ),
    (
      template: '{platform} - {artist} - {title}',
      label: '平台 - 歌手 - 歌名',
      preview: 'netease - 周杰伦 - 稻香.flac',
    ),
  ];

  Future<void> _pickDir({required bool isRepo}) async {
    final picked = await FilePicker.getDirectoryPath(
      dialogTitle: isRepo ? '选择本地母版同步仓库目录' : '选择默认音乐下载目录',
    );
    if (picked == null) return;
    final s = widget.appState.settings;
    await widget.appState.updateSettings(
      isRepo
          ? s.copyWith(repositoryDirectory: picked)
          : s.copyWith(downloadDirectory: picked),
    );
  }

  Future<void> _openLogin(MusicPlatformAdapter adapter) async {
    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => QrLoginDialog(appState: widget.appState, adapter: adapter),
    );
    if (ok == true && mounted) {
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
    }
  }

  Future<void> _refreshAllAccounts() async {
    for (final adapter in widget.appState.registry.all) {
      if (adapter.isLoggedIn) {
        await adapter.refreshAccount();
      }
    }
    await widget.appState.persistSessions();
    if (mounted) {
      setState(() {});
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('已刷新平台账号状态')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.appState.settings;
    final scheme = Theme.of(context).colorScheme;

    final currentQuality = _allowedQualities.contains(s.preferredQuality)
        ? s.preferredQuality
        : AudioQuality.hires;
    final currentTemplate = _namingPresets.any((p) => p.template == s.filenameTemplate)
        ? s.filenameTemplate
        : _namingPresets.first.template;
    final currentPreset =
        _namingPresets.firstWhere((p) => p.template == currentTemplate);
    final adapters = widget.appState.registry.all;
    final loggedInCount = adapters.where((a) => a.isLoggedIn).length;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Row(
          children: [
            Text(
              '平台账号 ($loggedInCount/${adapters.length})',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            const Spacer(),
            TextButton.icon(
              onPressed: _refreshAllAccounts,
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: const Text('刷新状态'),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Card(
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              for (var i = 0; i < adapters.length; i++) ...[
                if (i > 0) const Divider(height: 1),
                Builder(
                  builder: (_) {
                    final adapter = adapters[i];
                    final account = adapter.currentAccount;
                    final supportsLogin = adapter.capabilities.supportsQrLogin ||
                        adapter.capabilities.supportsCookieLogin ||
                        adapter.capabilities.supportsSmsLogin ||
                        adapter.capabilities.supportsPasswordLogin;
                    return ListTile(
                      leading: CircleAvatar(
                        backgroundColor:
                            adapter.accentColor.withValues(alpha: 0.14),
                        child: Icon(adapter.icon, color: adapter.accentColor),
                      ),
                      title: Text(adapter.displayName),
                      subtitle: Text(
                        account != null
                            ? '${account.nickname} · ${account.vipLabel ?? '已登录'}'
                            : (supportsLogin ? '未登录（点击右侧登录）' : '免登录即可使用'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: account != null
                          ? OutlinedButton(
                              onPressed: () => _confirmLogout(adapter),
                              style: OutlinedButton.styleFrom(
                                foregroundColor: scheme.error,
                              ),
                              child: const Text('退出'),
                            )
                          : (supportsLogin
                              ? FilledButton.tonal(
                                  onPressed: () => _openLogin(adapter),
                                  child: const Text('登录'),
                                )
                              : null),
                    );
                  },
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 20),
        if (!kIsWeb && Platform.isAndroid) ...[
          Text('Android 存储权限', style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 8),
          Card(
            child: FutureBuilder<bool>(
              future: PlatformStorageService.hasStoragePermission(),
              builder: (context, snap) {
                final granted = snap.data ?? false;
                return ListTile(
                  leading: Icon(
                    granted
                        ? Icons.verified_user_rounded
                        : Icons.folder_off_rounded,
                    color: granted ? scheme.primary : scheme.error,
                  ),
                  title: const Text('所有文件访问权限'),
                  subtitle: Text(
                    granted
                        ? '已授权，可直接读写手机本地目录'
                        : '未授权，下载到公共目录或同步本地文件夹前请先授权',
                  ),
                  trailing: FilledButton.tonal(
                    onPressed: () async {
                      await PlatformStorageService.requestStoragePermission();
                      if (mounted) setState(() {});
                    },
                    child: Text(granted ? '已授权' : '去授权'),
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: 20),
        ],
        Text('目录与存储', style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 8),
        Card(
          child: Column(
            children: [
              ListTile(
                leading: const Icon(Icons.folder_rounded),
                title: const Text('默认下载目录'),
                subtitle: Text(s.downloadDirectory),
                trailing: TextButton(
                  onPressed: () => _pickDir(isRepo: false),
                  child: const Text('更改'),
                ),
              ),
              const Divider(height: 1),
              SwitchListTile(
                secondary: const Icon(Icons.sd_storage_rounded),
                title: const Text('随身听同步时在电脑保留歌曲缓存'),
                subtitle: Text(
                  s.keepSyncLocalCache
                      ? '已开启（本地缓存模式）：原曲会保留在电脑缓存目录，多设备同步免重复下载'
                      : '已关闭（省空间模式 · 推荐）：写入随身听后立即清理临时文件，不占电脑空间',
                ),
                value: s.keepSyncLocalCache,
                onChanged: (v) => widget.appState.updateSettings(
                  s.copyWith(keepSyncLocalCache: v),
                ),
              ),
              if (s.keepSyncLocalCache) ...[
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.inventory_2_rounded),
                  title: const Text('本地歌曲缓存目录'),
                  subtitle: Text(s.repositoryDirectory),
                  trailing: TextButton(
                    onPressed: () => _pickDir(isRepo: true),
                    child: const Text('更改'),
                  ),
                ),
              ],
              const Divider(height: 1),
              SwitchListTile(
                title: const Text('按歌单自动创建子文件夹'),
                subtitle: const Text('下载歌单时自动以歌单名称分类存放'),
                value: s.autoCreatePlaylistSubfolder,
                onChanged: (v) => widget.appState.updateSettings(
                  s.copyWith(autoCreatePlaylistSubfolder: v),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 20),
        Text('音质与多线程下载', style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 8),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Text(
                      '优先下载音质',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                    const Spacer(),
                    Text(
                      '不可用时自动降级',
                      style: TextStyle(
                        fontSize: 12,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final q in _allowedQualities)
                      ChoiceChip(
                        showCheckmark: false,
                        selected: currentQuality == q,
                        label: Text(q.label),
                        onSelected: (_) => widget.appState
                            .updateSettings(s.copyWith(preferredQuality: q)),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 180),
                  child: Align(
                    key: ValueKey(currentQuality.id),
                    alignment: Alignment.centerLeft,
                    child: Text(
                      currentQuality.description,
                      style: TextStyle(
                        fontSize: 12,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    const Text('并发下载线程数'),
                    const Spacer(),
                    Text(
                      '${s.maxConcurrentDownloads} 线程',
                      style: TextStyle(
                        color: scheme.primary,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
                Slider(
                  value: s.maxConcurrentDownloads.toDouble(),
                  min: 1,
                  max: 8,
                  divisions: 7,
                  label: '${s.maxConcurrentDownloads}',
                  onChanged: (v) {
                    widget.appState.updateSettings(
                      s.copyWith(maxConcurrentDownloads: v.round()),
                    );
                  },
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    const Text(
                      '歌曲文件命名',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                    const Spacer(),
                    Text(
                      currentPreset.preview,
                      style: TextStyle(
                        fontSize: 12,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final preset in _namingPresets)
                      ChoiceChip(
                        showCheckmark: false,
                        selected: currentTemplate == preset.template,
                        label: Text(preset.label),
                        onSelected: (_) => widget.appState.updateSettings(
                          s.copyWith(filenameTemplate: preset.template),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 20),
        Text('汽水音乐完整音源', style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 8),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextFormField(
                  initialValue: s.sodaSignerUrl,
                  decoration: const InputDecoration(
                    labelText: '签名服务地址（可选）',
                    hintText: 'https://example.com/sign',
                  ),
                  onChanged: (v) => widget.appState.updateSettings(
                    s.copyWith(sodaSignerUrl: v.trim()),
                  ),
                ),
                const SizedBox(height: 12),
                TextFormField(
                  initialValue: s.sodaSignerToken,
                  obscureText: true,
                  decoration: const InputDecoration(
                    labelText: '访问令牌（可选）',
                    hintText: 'Bearer Token',
                  ),
                  onChanged: (v) => widget.appState.updateSettings(
                    s.copyWith(sodaSignerToken: v.trim()),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  '默认已填入公共签名服务，可获取汽水完整整曲与无损音质；也可替换为自建服务地址。',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 20),
        Text('外观', style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 8),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Md3PillSwitcher<ThemeMode>(
              expanded: true,
              compact: true,
              selected: s.themeMode,
              onChanged: (v) =>
                  widget.appState.updateSettings(s.copyWith(themeMode: v)),
              segments: const [
                Md3PillSegment(
                  value: ThemeMode.system,
                  icon: Icons.brightness_auto_rounded,
                  label: '跟随系统',
                ),
                Md3PillSegment(
                  value: ThemeMode.light,
                  icon: Icons.light_mode_rounded,
                  label: '浅色',
                ),
                Md3PillSegment(
                  value: ThemeMode.dark,
                  icon: Icons.dark_mode_rounded,
                  label: '深色',
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 20),
        Text('关于', style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 8),
        Card(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
                child: Row(
                  children: [
                    ClipOval(
                      child: Image.asset(
                        'assets/images/author_avatar.jpg',
                        width: 48,
                        height: 48,
                        fit: BoxFit.cover,
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Text(
                                UpdateService.authorName,
                                style: Theme.of(context)
                                    .textTheme
                                    .titleMedium
                                    ?.copyWith(fontWeight: FontWeight.bold),
                              ),
                              const SizedBox(width: 8),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: Theme.of(context)
                                      .colorScheme
                                      .secondaryContainer,
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: Text(
                                  'v${UpdateService.currentVersion}',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w600,
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onSecondaryContainer,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Music Sync 作者 · AGPL-3.0 开源协议',
                            style: Theme.of(context)
                                .textTheme
                                .bodySmall
                                ?.copyWith(
                                  color: Theme.of(context)
                                      .colorScheme
                                      .onSurfaceVariant,
                                ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.code_rounded),
                title: const Text('GitHub 开源仓库'),
                subtitle: const Text(UpdateService.repoUrl),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: '复制仓库地址',
                      onPressed: () async {
                        await Clipboard.setData(
                          const ClipboardData(text: UpdateService.repoUrl),
                        );
                        if (!context.mounted) return;
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('已复制仓库地址')),
                        );
                      },
                      icon: const Icon(Icons.copy_rounded, size: 18),
                    ),
                    IconButton(
                      tooltip: '在浏览器中打开',
                      onPressed: () async {
                        final ok = await UpdateService.openExternalUrl(
                          UpdateService.repoUrl,
                        );
                        if (!ok && context.mounted) {
                          await Clipboard.setData(
                            const ClipboardData(text: UpdateService.repoUrl),
                          );
                          if (!context.mounted) return;
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('已复制仓库地址到剪贴板')),
                          );
                        }
                      },
                      icon: const Icon(Icons.open_in_new_rounded, size: 18),
                    ),
                  ],
                ),
                onTap: () =>
                    UpdateService.openExternalUrl(UpdateService.repoUrl),
              ),
              const Divider(height: 1),
              Builder(
                builder: (context) {
                  final release = widget.appState.latestRelease;
                  final checking = widget.appState.checkingUpdate;
                  final hasUpdate = release != null && release.hasUpdate;
                  final subtitleText = checking
                      ? '正在检查 GitHub Releases…'
                      : hasUpdate
                          ? '发现新版本 ${release.tagName}（当前 v${UpdateService.currentVersion}）'
                          : release != null
                              ? '当前已是最新版本（${release.tagName}）'
                              : '当前版本 v${UpdateService.currentVersion}，点击检查 GitHub Releases';

                  return ListTile(
                    leading: Icon(
                      hasUpdate
                          ? Icons.system_update_rounded
                          : Icons.update_rounded,
                      color: hasUpdate
                          ? Theme.of(context).colorScheme.primary
                          : null,
                    ),
                    title: Text(hasUpdate ? '发现新版本可更新' : '检查更新'),
                    subtitle: Text(subtitleText),
                    trailing: checking
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : hasUpdate
                            ? FilledButton.tonalIcon(
                                onPressed: () => UpdateService.openExternalUrl(
                                  release.htmlUrl,
                                ),
                                icon: const Icon(
                                  Icons.open_in_new_rounded,
                                  size: 16,
                                ),
                                label: const Text('前往更新'),
                              )
                            : OutlinedButton(
                                onPressed: () async {
                                  final info =
                                      await widget.appState.checkForUpdates();
                                  if (!context.mounted) return;
                                  if (info == null) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      const SnackBar(
                                        content: Text('暂无已发布的 GitHub Release'),
                                      ),
                                    );
                                  } else if (info.hasUpdate) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                        content:
                                            Text('发现新版本 ${info.tagName}'),
                                        action: SnackBarAction(
                                          label: '去下载',
                                          onPressed: () =>
                                              UpdateService.openExternalUrl(
                                            info.htmlUrl,
                                          ),
                                        ),
                                      ),
                                    );
                                  } else {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                        content: Text(
                                          '当前已是最新版本（${info.tagName}）',
                                        ),
                                      ),
                                    );
                                  }
                                },
                                child: const Text('检查更新'),
                              ),
                  );
                },
              ),
            ],
          ),
        ),
        const SizedBox(height: 24),
      ],
    );
  }
}
