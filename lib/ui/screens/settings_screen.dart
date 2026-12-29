import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_miuix/miuix.dart' as mx;
import 'package:m3e_collection/m3e_collection.dart';

import '../../app/app_state.dart';
import '../../app/ui_style.dart';
import '../../core/models/app_settings.dart';
import '../../core/models/audio_quality.dart';
import '../../core/services/platform_storage_service.dart';
import '../../core/services/update_service.dart';
import '../../core/utils/file_utils.dart';
import '../widgets/adaptive_controls.dart';
import '../widgets/audio_fallback_sources_dialog.dart';
import '../widgets/expressive_shapes.dart';
import '../widgets/miuix_icons.dart';
import '../widgets/ui_dialog.dart';
import '../widgets/update_download_dialog.dart';
import 'accounts_screen.dart';
import 'theme_screen.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, required this.appState});

  final AppState appState;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  Future<void> _showBackStatus() async {
    Map? data;
    try {
      data = await PlatformStorageService.deviceCall<Map>(
        'backGestureStatus',
        {},
      );
    } on PlatformException {
      // The activity might be restarting.
    } on MissingPluginException {
      // An older runner does not expose diagnostics.
    }
    if (!mounted) return;
    final reduced = MediaQuery.disableAnimationsOf(context);
    final updates = data?['updates'] as int? ?? 0;
    final peak = data?['peak'] as int? ?? 0;
    final detail = switch (data?['result']) {
      'none' => '本次启动尚未收到系统返回事件。请进入播放页，从屏幕边缘慢慢滑动返回，再查看这里。',
      'button' => '上次收到的是普通返回，没有滑动进度。若使用了侧滑，请检查系统的手势导航和动画设置。',
      'commit' || 'cancel' || 'started' => [
        if (updates == 0 || peak == 0)
          '系统未提供有效滑动进度，无法跟手预览。'
        else
          '收到 $updates 次系统进度，最大进度 $peak%。${data?['result'] == 'cancel' ? '手势已取消。' : ''}',
        if (data?['delayed'] == true) '首个事件缺少有效起点，已等待后续进度。',
      ].join('\n'),
      _ => '暂时无法读取系统返回事件。',
    };
    await showUiDialog<void>(
      context: context,
      builder: (ctx) => UiDialog(
        title: const Text('返回手势诊断'),
        content: SingleChildScrollView(
          child: Text(
            [
              if (reduced) '系统已要求减少动画，封面过渡已关闭。',
              if ((data?['sdk'] as int? ?? 34) < 34)
                '系统需要 Android 14 或更高版本才能提供应用内返回进度。',
              detail,
            ].join('\n\n'),
          ),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('知道了'),
          ).forUi(ctx, primary: true),
        ],
      ),
    );
  }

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

  Future<void> _editAudioFallbackSources(Map<String, String> platforms) async {
    final selection = await showUiDialog<AudioFallbackSelection>(
      context: context,
      builder: (_) => AudioFallbackSourcesDialog(
        platforms: platforms,
        sourceIds: widget.appState.settings.audioFallbackSourceIds,
      ),
    );
    if (!mounted || selection == null) return;
    await widget.appState.updateSettings(
      widget.appState.settings.copyWith(
        audioFallbackSourceIds: selection.sourceIds,
        resetAudioFallbackSources: selection.sourceIds == null,
      ),
    );
    if (mounted) setState(() {});
  }

  Future<void> _checkUpdates(BuildContext context) async {
    final info = await widget.appState.checkForUpdates();
    if (!context.mounted) return;
    if (info == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('暂时无法检查更新'),
          action: SnackBarAction(
            label: '查看发布页',
            onPressed: () =>
                UpdateService.openExternalUrl(UpdateService.releasesUrl),
          ),
        ),
      );
      return;
    }
    if (!info.hasUpdate) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('当前已是最新版本（${info.tagName}）')));
      return;
    }
    if (info.preferredAsset == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('发现新版本 ${info.tagName}'),
          action: SnackBarAction(
            label: '发布页',
            onPressed: () => UpdateService.openExternalUrl(info.htmlUrl),
          ),
        ),
      );
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('发现新版本 ${info.tagName}'),
        action: SnackBarAction(
          label: '下载',
          onPressed: () => showUpdateDownloadDialog(
            context,
            appState: widget.appState,
            release: info,
          ),
        ),
      ),
    );
  }

  Future<void> _openDownloadedUpdate(BuildContext context) async {
    final ok = await widget.appState.openUpdatePackage();
    if (!context.mounted || ok) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(Platform.isAndroid ? '无法启动系统安装器' : '无法打开更新包所在文件夹'),
      ),
    );
  }

  String _updateSubtitle(ReleaseInfo release, UpdateDownloadState? download) {
    if (download == null) {
      final size = release.preferredAsset?.size;
      final sizeLabel = size != null && size > 0
          ? '${formatBytes(size)} · '
          : '';
      return '当前 v${UpdateService.currentVersion} · $sizeLabel应用内下载，直连慢时自动切换 GitHub 镜像';
    }
    if (download.isActive) {
      final received = formatBytes(download.receivedBytes);
      final total = download.totalBytes > 0
          ? formatBytes(download.totalBytes)
          : '';
      final source = download.usingMirror ? 'GitHub 镜像' : 'GitHub 直连';
      final speed = download.speedBytesPerSecond > 0
          ? ' · ${formatBytes(download.speedBytesPerSecond.round())}/s'
          : '';
      return '${download.stage} · ${total.isEmpty ? received : '$received / $total'}$speed · $source';
    }
    if (download.status == UpdateDownloadStatus.ready) {
      final source = download.usingMirror ? 'GitHub 镜像' : 'GitHub 直连';
      return '${release.tagName} 已下载并校验完成 · $source';
    }
    if (download.status == UpdateDownloadStatus.failed) {
      return '${download.errorMessage ?? '下载失败'} · 已保留断点，可重试';
    }
    if (download.status == UpdateDownloadStatus.cancelled) {
      return '已取消，已下载部分会保留，可继续下载';
    }
    return '发现新版本 ${release.tagName}';
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.appState.settings;
    final scheme = Theme.of(context).colorScheme;

    final currentQuality = _allowedQualities.contains(s.preferredQuality)
        ? s.preferredQuality
        : AudioQuality.hires;
    final currentTemplate =
        _namingPresets.any((p) => p.template == s.filenameTemplate)
        ? s.filenameTemplate
        : _namingPresets.first.template;
    final currentPreset = _namingPresets.firstWhere(
      (p) => p.template == currentTemplate,
    );
    final adapters = widget.appState.registry.all;
    final loggedInCount = adapters.where((a) => a.isLoggedIn).length;
    final fallbackPlatforms = {
      for (final platform
          in widget.appState.downloadManager.supportedAudioFallbackPlatforms)
        platform.id: platform.displayName,
    };
    final fallbackNames = (s.audioFallbackSourceIds ?? fallbackPlatforms.keys)
        .map((id) => fallbackPlatforms[id])
        .nonNulls
        .join(' → ');

    const orderDetails = <ListTile>[
      ListTile(
        title: Text('先检查本地文件和原平台'),
        subtitle: Text('同步优先复用已验证的本地歌曲，下载会先核对已有任务记录，再尝试原平台。'),
      ),
      ListTile(
        title: Text('再查找备用音源'),
        subtitle: Text('已自定义时逐个平台尝试。每个平台内优先匹配歌名和歌手，也可使用同名的其他演唱版本。'),
      ),
      ListTile(
        title: Text('当前可用的备用平台'),
        subtitle: Text('网易云按当前账号权限获取。QQ 音乐需登录并提供免费下载。酷我公开免费歌曲可免登录。'),
      ),
    ];
    final miuix = AppUi.isMiuix(context);
    final themeSummary = [
      if (s.colorSource != ThemeColorSource.miuix) s.uiStyle.label,
      s.colorSource.label,
      if (s.colorSource == ThemeColorSource.custom && s.customMonochrome) '黑白灰',
    ].join(' · ');
    void openTheme() => Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ThemeScreen(appState: widget.appState),
      ),
    );
    void openAccounts() => Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => AccountsScreen(appState: widget.appState),
      ),
    );
    Widget shortcut(
      mx.MiuixVectorIcon icon,
      String title,
      String detail,
      VoidCallback onTap,
    ) {
      return mx.MiuixArrowPreference(
        title: title,
        summary: detail,
        insideMargin: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
        startAction: Container(
          width: 38,
          height: 38,
          decoration: ShapeDecoration(
            color: scheme.primary,
            shape: const mx.MiuixSquircleBorder(cornerRadius: 12),
          ),
          child: Center(
            child: mx.MiuixIcon(vector: icon, size: 23, tint: scheme.onPrimary),
          ),
        ),
        onClick: onTap,
      );
    }

    Widget directory({required bool repo}) {
      final label = repo ? '本地歌曲缓存目录' : '默认下载目录';
      final path = repo ? s.repositoryDirectory : s.downloadDirectory;
      final icon = Icon(
        repo ? Icons.inventory_2_rounded : Icons.folder_rounded,
      );
      if (miuix) {
        return mx.MiuixArrowPreference(
          title: label,
          summary: path.isEmpty ? '未设置' : path,
          insideMargin: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 12,
          ),
          startAction: miuixIcon(icon),
          onClick: () => _pickDir(isRepo: repo),
        );
      }
      return ListTile(
        leading: icon,
        title: Text(label),
        subtitle: Text(path),
        trailing: TextButton(
          onPressed: () => _pickDir(isRepo: repo),
          child: const Text('更改'),
        ),
      );
    }

    return ListView(
      key: ValueKey(s.uiStyle),
      padding: const EdgeInsets.all(16),
      children: [
        if (miuix) ...[
          const MiuixPageTitle('设置'),
          mx.MiuixCard(
            child: Column(
              children: [
                shortcut(
                  mx.MiuixIcons.os4.contacts,
                  '平台账号',
                  '已登录 $loggedInCount / ${adapters.length} 个平台',
                  openAccounts,
                ),
                shortcut(
                  mx.MiuixIcons.os4.theme,
                  '主题',
                  themeSummary,
                  openTheme,
                ),
              ],
            ),
          ),
        ] else
          Card(
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                for (final item in [
                  (
                    title: '平台账号',
                    summary: '已登录 $loggedInCount / ${adapters.length} 个平台',
                    icon: Icons.manage_accounts_rounded,
                    action: openAccounts,
                  ),
                  (
                    title: '主题',
                    summary: themeSummary,
                    icon: Icons.palette_outlined,
                    action: openTheme,
                  ),
                ])
                  ListTile(
                    leading: CircleAvatar(
                      backgroundColor: scheme.primaryContainer,
                      child: Icon(item.icon, color: scheme.onPrimaryContainer),
                    ),
                    title: Text(
                      item.title,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    subtitle: Text(item.summary),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: item.action,
                  ),
              ],
            ),
          ),
        const SizedBox(height: 20),
        if (!kIsWeb && Platform.isAndroid) ...[
          const UiSectionTitle('Android 存储权限'),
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
                    granted ? '已授权，可直接读写手机本地目录' : '未授权，下载到公共目录或同步本地文件夹前请先授权',
                  ),
                  trailing: FilledButton.tonal(
                    onPressed: () async {
                      await PlatformStorageService.requestStoragePermission();
                      if (mounted) setState(() {});
                    },
                    child: Text(granted ? '已授权' : '去授权'),
                  ).forUi(context),
                ).forUi(context);
              },
            ),
          ).forUi(context),
          const SizedBox(height: 20),
        ],
        const UiSectionTitle('目录与存储'),
        const SizedBox(height: 8),
        ExpressiveSegmentedGroup(
          children: [
            directory(repo: false),
            SwitchListTile(
              secondary: const Icon(Icons.translate_rounded),
              title: const Text('合并翻译歌词'),
              subtitle: Text(
                miuix ? '将同一时间的译文写入歌词文件' : '补全歌曲信息和保存 LRC 时，保留同一时间的译文',
              ),
              value: s.includeTranslatedLyrics,
              onChanged: (v) => widget.appState.updateSettings(
                s.copyWith(includeTranslatedLyrics: v),
              ),
            ).forUi(context),
            SwitchListTile(
              secondary: const Icon(Icons.sd_storage_rounded),
              title: const Text('同步后保留本地歌曲缓存'),
              subtitle: Text(
                miuix
                    ? (s.keepSyncLocalCache
                          ? '下次同步时复用已缓存的原曲'
                          : '同步成功后清理本次缓存，保留未完成的文件')
                    : s.keepSyncLocalCache
                    ? '已开启：同步成功的原曲保留在本地缓存目录，后续换设备同步可直接复用'
                    : '已关闭（省空间）：整次同步成功后清理本次缓存，失败或取消会保留已下载部分供重试',
              ),
              value: s.keepSyncLocalCache,
              onChanged: (v) => widget.appState.updateSettings(
                s.copyWith(keepSyncLocalCache: v),
              ),
            ).forUi(context),
            if (s.keepSyncLocalCache) directory(repo: true),
            SwitchListTile(
              secondary: const Icon(Icons.create_new_folder_rounded),
              title: const Text('按歌单自动创建子文件夹'),
              subtitle: const Text('下载歌单时自动以歌单名称分类存放'),
              value: s.autoCreatePlaylistSubfolder,
              onChanged: (v) => widget.appState.updateSettings(
                s.copyWith(autoCreatePlaylistSubfolder: v),
              ),
            ).forUi(context),
          ],
        ),
        const SizedBox(height: 20),
        const UiSectionTitle('音质与多线程下载'),
        const SizedBox(height: 8),
        ExpressiveSegmentedGroup(
          children: [
            SwitchListTile(
              secondary: const Icon(Icons.swap_horiz_rounded),
              title: const Text('自动换音源'),
              subtitle: Text(
                miuix
                    ? '原平台仅提供试听或完整音源不可用时，尝试其他平台'
                    : '下载或同步时优先使用原平台播放流媒体，只有试听、无完整音源或文件无效时，才在其他平台查找同一首歌。',
              ),
              value: s.autoReplaceAudioSource,
              onChanged: (enabled) => widget.appState.updateSettings(
                widget.appState.settings.copyWith(
                  autoReplaceAudioSource: enabled,
                ),
              ),
            ).forUi(context),
            ListTile(
              leading: const Icon(Icons.tune_rounded),
              title: const Text('自定义备用音源'),
              subtitle: Text(
                fallbackNames.isEmpty
                    ? '未选择备用平台'
                    : s.audioFallbackSourceIds == null
                    ? '默认启用 · ${fallbackPlatforms.values.join('、')}'
                    : fallbackNames,
              ),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => _editAudioFallbackSources(fallbackPlatforms),
            ).asPreference(context),
            if (miuix)
              mx.MiuixArrowPreference(
                startAction: mx.MiuixIcon(
                  vector: mx.MiuixIcons.os4.sort,
                  size: 22,
                ),
                title: '查看换源顺序',
                onClick: () => showUiDialog<void>(
                  context: context,
                  builder: (ctx) => UiDialog(
                    title: const Text('换源顺序'),
                    scrollable: true,
                    content: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final row in orderDetails) row.forUi(ctx),
                      ],
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(ctx),
                        child: const Text('知道了'),
                      ),
                    ],
                  ),
                ),
              )
            else
              const ExpansionTile(
                leading: Icon(Icons.low_priority_rounded),
                title: Text('查看换源顺序'),
                shape: Border(),
                collapsedShape: Border(),
                children: orderDetails,
              ),
          ],
        ),
        const SizedBox(height: 8),
        if (miuix)
          mx.MiuixCard(
            child: Column(
              children: [
                mx.MiuixWindowDropdownPreference(
                  title: '优先下载音质',
                  summary: '${currentQuality.description}，不可用时自动降级',
                  items: [for (final q in _allowedQualities) q.label],
                  selectedIndex: _allowedQualities.indexOf(currentQuality),
                  onSelectedIndexChange: (i) => widget.appState.updateSettings(
                    s.copyWith(preferredQuality: _allowedQualities[i]),
                  ),
                ),
                mx.MiuixSliderPreference(
                  title: '并发下载线程数',
                  valueText: '${s.maxConcurrentDownloads} 线程',
                  min: 1,
                  max: 32,
                  steps: 30,
                  sliderHeight: 22,
                  value: s.maxConcurrentDownloads.toDouble(),
                  onValueChange: (v) => widget.appState.updateSettings(
                    s.copyWith(maxConcurrentDownloads: v.round()),
                  ),
                ),
                mx.MiuixWindowDropdownPreference(
                  title: '歌曲文件命名',
                  summary: currentPreset.preview,
                  items: [for (final preset in _namingPresets) preset.label],
                  selectedIndex: _namingPresets.indexOf(currentPreset),
                  onSelectedIndexChange: (i) => widget.appState.updateSettings(
                    s.copyWith(filenameTemplate: _namingPresets[i].template),
                  ),
                ),
              ],
            ),
          )
        else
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
                          onSelected: (_) => widget.appState.updateSettings(
                            s.copyWith(preferredQuality: q),
                          ),
                        ).forUi(context),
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
                  SliderM3E(
                    value: s.maxConcurrentDownloads.toDouble(),
                    min: 1,
                    max: 32,
                    divisions: 31,
                    label: '${s.maxConcurrentDownloads}',
                    size: SliderM3ESize.medium,
                    shapeFamily: SliderM3EShapeFamily.round,
                    onChanged: (v) {
                      widget.appState.updateSettings(
                        s.copyWith(maxConcurrentDownloads: v.round()),
                      );
                    },
                  ).forUi(context),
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
                        ).forUi(context),
                    ],
                  ),
                ],
              ),
            ),
          ).forUi(context),
        const SizedBox(height: 20),
        const UiSectionTitle('汽水音乐完整音源'),
        const SizedBox(height: 8),
        if (miuix) ...[
          MiuixInput(
            label: '签名服务地址（可选）',
            initialValue: s.sodaSignerUrl,
            onChanged: (v) => widget.appState.updateSettings(
              widget.appState.settings.copyWith(sodaSignerUrl: v.trim()),
            ),
          ),
          const SizedBox(height: 10),
          MiuixInput(
            label: '访问令牌（可选）',
            initialValue: s.sodaSignerToken,
            obscureText: true,
            onChanged: (v) => widget.appState.updateSettings(
              widget.appState.settings.copyWith(sodaSignerToken: v.trim()),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: mx.MiuixText(
              '默认使用公共签名服务获取整曲和无损音质，也可以填写自建服务地址。',
              fontSize: 13,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ] else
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
          ).forUi(context),
        const SizedBox(height: 20),
        const UiSectionTitle('关于'),
        const SizedBox(height: 8),
        ExpressiveSegmentedGroup(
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
                      errorBuilder: (context, error, stackTrace) => Container(
                        width: 48,
                        height: 48,
                        color: Theme.of(context).colorScheme.secondaryContainer,
                        alignment: Alignment.center,
                        child: Icon(
                          Icons.person_rounded,
                          color: Theme.of(context)
                              .colorScheme
                              .onSecondaryContainer,
                        ),
                      ),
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
                              style: Theme.of(context).textTheme.titleMedium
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
                          style: Theme.of(context).textTheme.bodySmall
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
            if (!kIsWeb && Platform.isAndroid)
              ListTile(
                leading: miuix
                    ? miuixIcon(const Icon(Icons.swipe_outlined))
                    : const Icon(Icons.swipe_outlined),
                title: const Text('返回手势诊断'),
                subtitle: const Text('查看上次侧滑时系统是否传回进度'),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: _showBackStatus,
              ).forUi(context),
            ListTile(
              leading: miuix
                  ? miuixIcon(const Icon(Icons.bug_report_outlined))
                  : const Icon(Icons.bug_report_outlined),
              title: const Text('导出诊断日志'),
              subtitle: const Text('保存本次运行的播放、账号状态和同步记录，隐藏账号和文件名'),
              onTap: () async {
                try {
                  final data = widget.appState.diagnostics(includeEvents: true);
                  final saved = await FilePicker.saveFile(
                    fileName:
                        'music-sync-${DateTime.now().millisecondsSinceEpoch}.json',
                    bytes: utf8.encode(jsonEncode(data)),
                    mimeType: 'application/json',
                  );
                  if (saved != null && context.mounted) {
                    ScaffoldMessenger.of(context)
                        .showSnackBar(const SnackBar(content: Text('诊断日志已导出')));
                  }
                } catch (_) {
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('无法导出，请检查保存位置和权限')),
                    );
                  }
                }
              },
            ).forUi(context),
            ListTile(
              leading: miuix
                  ? miuixIcon(const Icon(Icons.code_rounded))
                  : const Icon(Icons.code_rounded),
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
                      ScaffoldMessenger.of(
                        context,
                      ).showSnackBar(const SnackBar(content: Text('已复制仓库地址')));
                    },
                    icon: const Icon(Icons.copy_rounded, size: 18),
                  ).forUi(context),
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
                  ).forUi(context),
                ],
              ),
              onTap: () => UpdateService.openExternalUrl(UpdateService.repoUrl),
            ).forUi(context),
            ListenableBuilder(
              listenable: widget.appState,
              builder: (context, _) {
                final release = widget.appState.latestRelease;
                final checking = widget.appState.checkingUpdate;
                final hasUpdate = release != null && release.hasUpdate;
                final downloadRaw = widget.appState.updateDownload;
                final download =
                    release != null &&
                        downloadRaw?.release.version == release.version
                    ? downloadRaw
                    : null;
                final status = download?.status;
                final active =
                    status == UpdateDownloadStatus.downloading ||
                    status == UpdateDownloadStatus.verifying;
                final ready = status == UpdateDownloadStatus.ready;
                final retryable =
                    status == UpdateDownloadStatus.failed ||
                    status == UpdateDownloadStatus.cancelled;
                final reminderDismissed =
                    release != null &&
                    widget.appState.settings.dismissedUpdateVersion ==
                        release.version;

                String title;
                if (checking) {
                  title = '检查更新';
                } else if (active) {
                  title = '正在下载更新';
                } else if (ready) {
                  title = '更新包已就绪';
                } else if (retryable) {
                  title = status == UpdateDownloadStatus.failed
                      ? '更新下载失败'
                      : '更新下载已取消';
                } else if (hasUpdate) {
                  title = '发现新版本可更新';
                } else {
                  title = '检查更新';
                }

                final subtitle = checking
                    ? '正在检查 GitHub Releases，直连慢时自动切换镜像…'
                    : release != null && release.hasUpdate
                    ? _updateSubtitle(release, download)
                    : release != null
                    ? '当前已是最新版本（${release.tagName}）'
                    : '当前版本 v${UpdateService.currentVersion}，点击检查更新';

                IconData leadingIcon;
                if (active) {
                  leadingIcon = Icons.downloading_rounded;
                } else if (ready) {
                  leadingIcon = Icons.verified_rounded;
                } else if (retryable) {
                  leadingIcon = status == UpdateDownloadStatus.failed
                      ? Icons.error_outline_rounded
                      : Icons.pause_circle_outline_rounded;
                } else if (hasUpdate) {
                  leadingIcon = Icons.system_update_rounded;
                } else {
                  leadingIcon = Icons.update_rounded;
                }

                Widget? trailing;
                if (checking) {
                  trailing = const UiLoadingIndicator(
                    size: 24,
                    expressive: true,
                  );
                } else if (active && download != null) {
                  trailing = OutlinedButton.icon(
                    onPressed: widget.appState.cancelUpdateDownload,
                    icon: const Icon(Icons.close_rounded, size: 16),
                    label: const Text('取消'),
                  ).forUi(context);
                } else if (ready) {
                  trailing = FilledButton.tonalIcon(
                    onPressed: () => _openDownloadedUpdate(context),
                    icon: Icon(
                      Platform.isAndroid
                          ? Icons.install_mobile_rounded
                          : Icons.folder_open_rounded,
                      size: 16,
                    ),
                    label: Text(Platform.isAndroid ? '安装更新' : '打开文件夹'),
                  ).forUi(context);
                } else if (retryable && release != null) {
                  trailing = FilledButton.tonalIcon(
                    onPressed: () => showUpdateDownloadDialog(
                      context,
                      appState: widget.appState,
                      release: release,
                    ),
                    icon: const Icon(Icons.refresh_rounded, size: 16),
                    label: const Text('重试'),
                  ).forUi(context);
                } else if (release != null && release.hasUpdate) {
                  trailing = FilledButton.tonalIcon(
                    onPressed: release.preferredAsset == null
                        ? () => UpdateService.openExternalUrl(release.htmlUrl)
                        : () => showUpdateDownloadDialog(
                            context,
                            appState: widget.appState,
                            release: release,
                          ),
                    icon: Icon(
                      release.preferredAsset == null
                          ? Icons.open_in_new_rounded
                          : Icons.download_rounded,
                      size: 16,
                    ),
                    label: Text(
                      release.preferredAsset == null ? '发布页' : '下载更新',
                    ),
                  ).forUi(context);
                } else {
                  trailing = OutlinedButton(
                    onPressed: () => _checkUpdates(context),
                    child: const Text('检查更新'),
                  ).forUi(context);
                }

                return ListTile(
                  leading: Icon(
                    leadingIcon,
                    color: hasUpdate || active || ready
                        ? Theme.of(context).colorScheme.primary
                        : null,
                  ),
                  title: Text(title),
                  subtitle: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(subtitle),
                      if (active) ...[
                        const SizedBox(height: 8),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(999),
                          child: LinearProgressIndicator(
                            value: download?.progress,
                          ).forUi(context),
                        ),
                      ],
                      if (release != null &&
                          release.hasUpdate &&
                          !active &&
                          !ready) ...[
                        const SizedBox(height: 4),
                        if (reminderDismissed)
                          Text(
                            '已停止自动提醒，仍可手动更新',
                            style: TextStyle(
                              fontSize: 12,
                              color: Theme.of(context)
                                  .colorScheme
                                  .onSurfaceVariant,
                            ),
                          )
                        else
                          Align(
                            alignment: Alignment.centerLeft,
                            child: TextButton(
                              style: TextButton.styleFrom(
                                minimumSize: const Size(0, 32),
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 0,
                                  vertical: 4,
                                ),
                                visualDensity: VisualDensity.compact,
                              ),
                              onPressed: () =>
                                  widget.appState.dismissUpdate(release),
                              child: const Text(
                                '此版本不再提醒',
                                style: TextStyle(fontSize: 12),
                              ),
                            ),
                          ),
                      ],
                    ],
                  ),
                  trailing: trailing,
                  onTap: active || ready
                      ? () async {
                          if (ready) {
                            await _openDownloadedUpdate(context);
                          } else if (release != null) {
                            await showUpdateDownloadDialog(
                              context,
                              appState: widget.appState,
                              release: release,
                            );
                          }
                        }
                      : null,
                ).forUi(context);
              },
            ),
          ],
        ),
        const SizedBox(height: 24),
      ],
    );
  }
}
