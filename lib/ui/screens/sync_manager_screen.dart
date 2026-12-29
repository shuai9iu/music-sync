import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart' as mx;
import 'package:m3e_collection/m3e_collection.dart';

import '../../app/app_state.dart';
import '../../app/ui_style.dart';
import '../../core/models/audio_quality.dart';
import '../../core/models/playlist.dart';
import '../../core/models/sync_target.dart';
import '../../core/platform/music_platform.dart';
import '../../core/services/device_manifest.dart';
import '../../core/services/device_storage.dart';
import '../../core/services/platform_storage_service.dart';
import '../widgets/adaptive_controls.dart';
import '../widgets/cached_cover_image.dart';
import '../widgets/device_dialog.dart';
import '../widgets/device_sync_guide.dart';
import '../widgets/ui_dialog.dart';
import 'device_library_page.dart';

class SyncManagerScreen extends StatefulWidget {
  const SyncManagerScreen({
    super.key,
    required this.appState,
    this.pickDevice = DeviceLibraryView.open,
  });

  final AppState appState;
  final Future<({DeviceFolder root, String name})?> Function(BuildContext)
  pickDevice;

  @override
  SyncManagerScreenState createState() => SyncManagerScreenState();
}

class SyncManagerScreenState extends State<SyncManagerScreen> {
  final _playlistCache = <String, List<PlaylistSummary>>{};
  bool _opening = false;
  ({DeviceFolder root, String name})? _selected;
  int _session = 0;

  Future<void> _showGuide() => showDeviceSyncGuide(context);

  Future<List<DeviceFolder>> migrateAutomatically({
    Map<DeviceFolder, DeviceManifest> folders = const {},
    bool waitForDismissal = true,
  }) async {
    final result = await widget.appState.autoMigrateLegacyTargets(
      folders: folders,
    );
    if (!mounted || result.migrated.isEmpty) return [];
    final report = _showAnimatedDialog<void>(
      context: context,
      builder: (dialog) => UiDialog(
        icon: const Icon(Icons.task_alt_rounded),
        title: Text('已自动迁移 ${result.migrated.length} 条规则'),
        scrollable: true,
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final item in result.migrated)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.folder_special_outlined),
                  title: Text(item.name),
                  subtitle: item.folder.relativePath.isEmpty
                      ? null
                      : Text(item.folder.relativePath),
                ).forUi(context),
              if (result.remaining.isNotEmpty)
                Text('待匹配：${result.remaining.join('、')}。打开原设备后会再检查。'),
            ],
          ),
        ),
        actions: [
          ButtonM3E(
            onPressed: () => Navigator.pop(dialog),
            label: const Text('知道了'),
          ).forUi(context),
        ],
      ),
    );
    if (waitForDismissal) {
      await report;
    } else {
      unawaited(report);
    }
    return result.migrated.map((item) => item.folder).toList();
  }

  Future<void> _openDevice() async {
    if (_opening || widget.appState.isSyncing) return;
    setState(() => _opening = true);
    try {
      final selected = await widget.pickDevice(context);
      if (selected == null || !mounted) return;
      final previous = _selected;
      if (previous != null) {
        await widget.appState.playerService.closeDevicePlayback();
        if (previous.root.isUsb) {
          await PlatformStorageService.deviceCall<bool>('closeUsbVolume', {
            'folder': previous.root.location,
            'keep': selected.root.location,
          });
        }
      }
      if (mounted)
        setState(() {
          _selected = selected;
          _session++;
        });
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(userFacingDeviceError(error))));
      }
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  Future<bool> _editConfiguration(
    SyncTarget target,
    DeviceManifest document,
    DeviceFolder folder, {
    required bool addPlaylist,
  }) async {
    if (!mounted || document.readOnly) return false;
    var folderName = target.name;
    var playlists = target.boundPlaylists.toList();
    if (addPlaylist) {
      final picked = await _pickPlaylists(context, playlists);
      if (!mounted || picked == null) return false;
      final currentKeys = playlists
          .map((playlist) => playlist.uniqueKey)
          .toSet();
      playlists = [
        ...playlists,
        ...picked.where(
          (playlist) => !currentKeys.contains(playlist.uniqueKey),
        ),
      ];
    }
    var format = target.format;
    var deleteOrphaned = target.deleteOrphanedOnDevice;
    var downloadLyrics = target.downloadLyrics;
    var lrcEncoding = target.lrcEncoding;
    var saving = false;
    String? error;
    final saved = await _showAnimatedDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) => PopScope(
          canPop: !saving,
          child: UiDialog(
            icon: const Icon(Icons.folder_special_outlined),
            title: const Text('同步文件夹设置'),
            content: SizedBox(
              width: 460,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (AppUi.isMiuix(ctx))
                      MiuixInput(
                        label: '文件夹名称',
                        initialValue: target.name,
                        enabled: !saving,
                        onChanged: (value) => folderName = value,
                      )
                    else
                      TextFormField(
                        initialValue: target.name,
                        onChanged: (value) => folderName = value,
                        enabled: !saving,
                        decoration: const InputDecoration(labelText: '文件夹名称'),
                      ),
                    const SizedBox(height: 14),
                    if (AppUi.isMiuix(ctx))
                      mx.MiuixWindowDropdownPreference(
                        title: '输出格式',
                        enabled: !saving,
                        insideMargin: const EdgeInsets.symmetric(vertical: 12),
                        summary: format.label,
                        showValue: false,
                        items: [
                          for (final item in DeviceTranscodeFormat.values)
                            item.label,
                        ],
                        selectedIndex: DeviceTranscodeFormat.values.indexOf(
                          format,
                        ),
                        onSelectedIndexChange: (i) => update(
                          () => format = DeviceTranscodeFormat.values[i],
                        ),
                      )
                    else
                      DropdownButtonFormField<DeviceTranscodeFormat>(
                        initialValue: format,
                        isExpanded: true,
                        itemHeight: null,
                        decoration: const InputDecoration(
                          labelText: '输出格式',
                          prefixIcon: Icon(Icons.audio_file_outlined),
                        ),
                        selectedItemBuilder: (_) => [
                          for (final item in DeviceTranscodeFormat.values)
                            Align(
                              alignment: AlignmentDirectional.centerStart,
                              child: Text(
                                item.bitrate == null
                                    ? item.label.split('（').first
                                    : 'MP3 · ${item.bitrate} kbps',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                        items: [
                          for (final item in DeviceTranscodeFormat.values)
                            DropdownMenuItem(
                              value: item,
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 12,
                                ),
                                child: Text(item.label),
                              ),
                            ),
                        ],
                        onChanged: saving
                            ? null
                            : (value) {
                                if (value != null) update(() => format = value);
                              },
                      ),
                    const SizedBox(height: 14),
                    if (addPlaylist)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.playlist_add_rounded),
                        title: Text(
                          '新增 ${playlists.length - target.boundPlaylists.length} 个歌单',
                        ),
                      ).forUi(context),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      secondary: const Icon(Icons.lyrics_outlined),
                      value: downloadLyrics,
                      onChanged: saving
                          ? null
                          : (value) => update(() => downloadLyrics = value),
                      title: const Text('下载 LRC 歌词'),
                      subtitle: const Text('保存为同名文件，删除同步歌曲时一起清理'),
                    ).forUi(context),
                    if (downloadLyrics) ...[
                      if (AppUi.isMiuix(ctx))
                        mx.MiuixWindowDropdownPreference(
                          title: 'LRC 歌词编码',
                          enabled: !saving,
                          insideMargin: const EdgeInsets.symmetric(
                            vertical: 12,
                          ),
                          summary: lrcEncoding.label,
                          showValue: false,
                          items: [
                            for (final item in LrcEncoding.values) item.label,
                          ],
                          selectedIndex: lrcEncoding.index,
                          onSelectedIndexChange: (i) =>
                              update(() => lrcEncoding = LrcEncoding.values[i]),
                        )
                      else
                        DropdownButtonFormField<LrcEncoding>(
                          initialValue: lrcEncoding,
                          isExpanded: true,
                          decoration: const InputDecoration(
                            labelText: 'LRC 歌词编码',
                          ),
                          items: [
                            for (final item in LrcEncoding.values)
                              DropdownMenuItem(
                                value: item,
                                child: Text(item.label),
                              ),
                          ],
                          onChanged: saving
                              ? null
                              : (value) {
                                  if (value != null) {
                                    update(() => lrcEncoding = value);
                                  }
                                },
                        ),
                      Text(
                        lrcEncoding == LrcEncoding.gbk
                            ? '适用于部分老式中文播放器。不支持的字符会导致该首歌词跳过。'
                            : '若随身听显示乱码，可更换编码后同步。只转换本应用写入且未经修改的歌词。',
                        style: Theme.of(ctx).textTheme.bodySmall,
                      ),
                    ],
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      secondary: const Icon(Icons.auto_delete_outlined),
                      value: deleteOrphaned,
                      onChanged: saving
                          ? null
                          : (value) => update(() => deleteOrphaned = value),
                      title: const Text('清理已移出歌单的歌曲'),
                      subtitle: const Text('只清理此文件夹同步过的歌曲'),
                    ).forUi(context),
                    if (document.schema < DeviceManifest.version &&
                        document.data.isNotEmpty)
                      const Text('保存将升级设备清单并备份旧文件。旧版应用再次同步可能丢失新版字段。'),
                    if (error != null)
                      Text(
                        error!,
                        style: TextStyle(
                          color: Theme.of(ctx).colorScheme.error,
                        ),
                      ),
                    if (saving) const LinearProgressIndicator().forUi(context),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: saving ? null : () => Navigator.pop(ctx),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: saving
                    ? null
                    : () async {
                        final name = folderName.trim();
                        if (name.isEmpty) {
                          update(() => error = '请输入文件夹名称');
                          return;
                        }
                        update(() {
                          saving = true;
                          error = null;
                        });
                        try {
                          await widget.appState.syncService.saveFolderConfig(
                            target.copyWith(
                              name: name,
                              format: format,
                              boundPlaylists: playlists,
                              deleteOrphanedOnDevice: deleteOrphaned,
                              downloadLyrics: downloadLyrics,
                              lrcEncoding: lrcEncoding,
                            ),
                            document,
                            storage: folder,
                          );
                          if (ctx.mounted) Navigator.pop(ctx, true);
                        } catch (failure) {
                          if (ctx.mounted)
                            update(() {
                              saving = false;
                              error = '$failure';
                            });
                        }
                      },
                child: const Text('保存设置'),
              ).forUi(context, primary: true),
            ],
          ),
        ),
      ),
    );
    return saved == true;
  }

  Future<T?> _showAnimatedDialog<T>({
    required BuildContext context,
    required WidgetBuilder builder,
    bool barrierDismissible = true,
  }) {
    return showDeviceDialog<T>(
      context: context,
      builder: builder,
      barrierDismissible: barrierDismissible,
    );
  }

  Future<List<PlaylistSummary>?> _pickPlaylists(
    BuildContext context,
    List<PlaylistSummary> current,
  ) async {
    final loggedAdapters = widget.appState.registry.all
        .where((a) => a.isLoggedIn && a.capabilities.supportsUserPlaylists)
        .toList();
    final bookmarked = widget.appState.bookmarkedPlaylists;

    final selectedKeys = current.map((e) => e.uniqueKey).toSet();
    final mapByKey = <String, PlaylistSummary>{
      for (final p in current) p.uniqueKey: p,
      for (final p in bookmarked) p.uniqueKey: p,
      for (final list in _playlistCache.values)
        for (final p in list) p.uniqueKey: p,
    };

    final loadingPlatforms = <String>{
      for (final a in loggedAdapters)
        if (!_playlistCache.containsKey(a.id)) a.id,
    };
    final platformErrors = <String, String>{};
    var activeFilter = (loggedAdapters.length == 1 && bookmarked.isEmpty)
        ? loggedAdapters.first.id
        : (loggedAdapters.isEmpty && bookmarked.isNotEmpty
              ? 'bookmarked'
              : 'all');
    var started = false;

    return _showAnimatedDialog<List<PlaylistSummary>>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) {
          void loadPlatform(String pid, {bool force = false}) {
            final adapter = widget.appState.registry.byId(pid);
            if (adapter == null) return;
            if (!force && _playlistCache.containsKey(pid)) return;
            loadingPlatforms.add(pid);
            platformErrors.remove(pid);
            adapter
                .getUserPlaylists()
                .then((list) {
                  _playlistCache[pid] = list;
                  for (final p in list) {
                    mapByKey[p.uniqueKey] = p;
                  }
                  loadingPlatforms.remove(pid);
                  if (ctx.mounted) setModalState(() {});
                })
                .catchError((Object e) {
                  loadingPlatforms.remove(pid);
                  platformErrors[pid] = e.toString();
                  if (ctx.mounted) setModalState(() {});
                });
          }

          if (!started) {
            started = true;
            for (final a in loggedAdapters) {
              loadPlatform(a.id);
            }
          }

          final visibleAdapters = activeFilter == 'all'
              ? loggedAdapters
              : activeFilter == 'bookmarked'
              ? const <MusicPlatformAdapter>[]
              : loggedAdapters.where((a) => a.id == activeFilter).toList();
          final showBookmarked =
              bookmarked.isNotEmpty &&
              (activeFilter == 'all' || activeFilter == 'bookmarked');
          final showFilterBar =
              loggedAdapters.length + (bookmarked.isNotEmpty ? 1 : 0) > 1;

          final size = MediaQuery.sizeOf(ctx);
          final isWide = size.width >= 760;
          final pickerW = isWide
              ? 640.0
              : (size.width * 0.9).clamp(300.0, 480.0);
          final pickerH = isWide
              ? (size.height * 0.68).clamp(440.0, 620.0)
              : (size.height * 0.62).clamp(340.0, 480.0);

          return UiDialog(
            insetPadding: const EdgeInsets.symmetric(
              horizontal: 24,
              vertical: 20,
            ),
            title: Row(
              children: [
                const Expanded(child: Text('选择要同步的歌单')),
                if (loggedAdapters.isNotEmpty)
                  IconButtonM3E(
                    size: IconButtonM3ESize.xs,
                    tooltip: '刷新歌单',
                    onPressed: () {
                      setModalState(() {
                        for (final a in loggedAdapters) {
                          loadPlatform(a.id, force: true);
                        }
                      });
                    },
                    icon: const Icon(Icons.refresh_rounded, size: 20),
                  ).forUi(context),
              ],
            ),
            content: SizedBox(
              width: pickerW,
              height:
                  AppUi.isMiuix(ctx) &&
                      loggedAdapters.isEmpty &&
                      bookmarked.isNotEmpty
                  ? (bookmarked.length * 68.0 + 56).clamp(100.0, pickerH)
                  : pickerH,
              child: loggedAdapters.isEmpty && bookmarked.isEmpty
                  ? const Center(
                      child: Text('请先在“设置 → 平台账号”登录平台，或在“发现下载 → 链接解析”中收藏歌单'),
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (showFilterBar) ...[
                          SizedBox(
                            height: 40,
                            child: ListView(
                              scrollDirection: Axis.horizontal,
                              children: [
                                ChoiceChip(
                                  showCheckmark: false,
                                  label: const Text('全部'),
                                  selected: activeFilter == 'all',
                                  onSelected: (_) =>
                                      setModalState(() => activeFilter = 'all'),
                                ).forUi(context),
                                const SizedBox(width: 8),
                                if (bookmarked.isNotEmpty) ...[
                                  ChoiceChip(
                                    showCheckmark: false,
                                    avatar: Icon(
                                      Icons.bookmark_rounded,
                                      size: 16,
                                      color: Theme.of(ctx).colorScheme.primary,
                                    ),
                                    label: Text('已收藏 (${bookmarked.length})'),
                                    selected: activeFilter == 'bookmarked',
                                    onSelected: (_) => setModalState(
                                      () => activeFilter = 'bookmarked',
                                    ),
                                  ).forUi(context),
                                  const SizedBox(width: 8),
                                ],
                                for (final a in loggedAdapters) ...[
                                  ChoiceChip(
                                    showCheckmark: false,
                                    avatar: loadingPlatforms.contains(a.id)
                                        ? const UiLoadingIndicator(size: 14)
                                        : Icon(
                                            a.icon,
                                            size: 16,
                                            color: a.accentColor,
                                          ),
                                    label: Text(a.shortName),
                                    selected: activeFilter == a.id,
                                    onSelected: (_) => setModalState(
                                      () => activeFilter = a.id,
                                    ),
                                  ).forUi(context),
                                  const SizedBox(width: 8),
                                ],
                              ],
                            ),
                          ),
                          const SizedBox(height: 8),
                        ],
                        Expanded(
                          child: AnimatedSwitcher(
                            duration: const Duration(milliseconds: 200),
                            switchInCurve: Curves.easeOutCubic,
                            child: ListView(
                              key: ValueKey(activeFilter),
                              children: [
                                if (showBookmarked) ...[
                                  Padding(
                                    padding: const EdgeInsets.fromLTRB(
                                      4,
                                      8,
                                      4,
                                      4,
                                    ),
                                    child: Row(
                                      children: [
                                        Icon(
                                          Icons.bookmark_rounded,
                                          size: 18,
                                          color: Theme.of(ctx)
                                              .colorScheme
                                              .primary,
                                        ),
                                        const SizedBox(width: 8),
                                        const Text(
                                          '已收藏的链接歌单',
                                          style: TextStyle(
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                        const SizedBox(width: 8),
                                        Text(
                                          '${bookmarked.length} 个',
                                          style: TextStyle(
                                            fontSize: 12,
                                            color: Theme.of(ctx)
                                                .colorScheme
                                                .onSurfaceVariant,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  for (final pl in bookmarked)
                                    CheckboxListTile(
                                      contentPadding:
                                          const EdgeInsets.symmetric(
                                            horizontal: 4,
                                          ),
                                      secondary: CachedCoverImage(
                                        url: pl.coverUrl,
                                        width: 44,
                                        height: 44,
                                        borderRadius: 8,
                                        fallbackIcon: Icons.queue_music_rounded,
                                      ),
                                      value: selectedKeys.contains(
                                        pl.uniqueKey,
                                      ),
                                      title: Text(
                                        pl.title,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                      subtitle: Text(
                                        '${widget.appState.registry.byId(pl.platformId)?.shortName ?? pl.platformId} · ${pl.trackCount} 首歌曲',
                                      ),
                                      onChanged: (v) {
                                        setModalState(() {
                                          if (v == true) {
                                            selectedKeys.add(pl.uniqueKey);
                                          } else {
                                            selectedKeys.remove(pl.uniqueKey);
                                          }
                                        });
                                      },
                                    ).forUi(context),
                                  if (!AppUi.isMiuix(ctx) ||
                                      visibleAdapters.isNotEmpty)
                                    const Divider(height: 12),
                                ],
                                for (final a in visibleAdapters) ...[
                                  Padding(
                                    padding: const EdgeInsets.fromLTRB(
                                      4,
                                      8,
                                      4,
                                      4,
                                    ),
                                    child: Row(
                                      children: [
                                        Icon(
                                          a.icon,
                                          size: 18,
                                          color: a.accentColor,
                                        ),
                                        const SizedBox(width: 8),
                                        Text(
                                          a.displayName,
                                          style: const TextStyle(
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                        const SizedBox(width: 8),
                                        if (loadingPlatforms.contains(a.id))
                                          const UiLoadingIndicator(size: 14)
                                        else
                                          Text(
                                            '${(_playlistCache[a.id] ?? const []).length} 个',
                                            style: TextStyle(
                                              fontSize: 12,
                                              color: Theme.of(ctx)
                                                  .colorScheme
                                                  .onSurfaceVariant,
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                  AnimatedSize(
                                    duration: const Duration(milliseconds: 280),
                                    curve: Curves.easeOutCubic,
                                    alignment: Alignment.topCenter,
                                    child: AnimatedSwitcher(
                                      duration: const Duration(
                                        milliseconds: 240,
                                      ),
                                      switchInCurve: Curves.easeOutCubic,
                                      switchOutCurve: Curves.easeInCubic,
                                      transitionBuilder: (child, anim) =>
                                          SizeTransition(
                                            sizeFactor: anim,
                                            axisAlignment: -1.0,
                                            child: FadeTransition(
                                              opacity: anim,
                                              child: child,
                                            ),
                                          ),
                                      child: platformErrors[a.id] != null
                                          ? Padding(
                                              key: ValueKey('err_${a.id}'),
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                    horizontal: 8,
                                                    vertical: 4,
                                                  ),
                                              child: Text(
                                                platformErrors[a.id]!,
                                                style: TextStyle(
                                                  fontSize: 12,
                                                  color: Theme.of(ctx)
                                                      .colorScheme
                                                      .error,
                                                ),
                                              ),
                                            )
                                          : loadingPlatforms.contains(a.id) &&
                                                (_playlistCache[a.id] ??
                                                        const [])
                                                    .isEmpty
                                          ? Padding(
                                              key: ValueKey('loading_${a.id}'),
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                    horizontal: 8,
                                                    vertical: 8,
                                                  ),
                                              child: Row(
                                                children: [
                                                  Text(
                                                    '正在加载 ${a.shortName} 歌单…',
                                                    style: TextStyle(
                                                      fontSize: 12.5,
                                                      color: Theme.of(ctx)
                                                          .colorScheme
                                                          .onSurfaceVariant,
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            )
                                          : (_playlistCache[a.id] ?? const [])
                                                .isEmpty
                                          ? Padding(
                                              key: ValueKey('empty_${a.id}'),
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                    horizontal: 8,
                                                    vertical: 6,
                                                  ),
                                              child: Text(
                                                '暂无歌单',
                                                style: TextStyle(
                                                  fontSize: 12.5,
                                                  color: Theme.of(ctx)
                                                      .colorScheme
                                                      .onSurfaceVariant,
                                                ),
                                              ),
                                            )
                                          : Column(
                                              key: ValueKey('list_${a.id}'),
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                for (final pl
                                                    in _playlistCache[a.id] ??
                                                        const <
                                                          PlaylistSummary
                                                        >[])
                                                  CheckboxListTile(
                                                    contentPadding:
                                                        const EdgeInsets.symmetric(
                                                          horizontal: 4,
                                                        ),
                                                    secondary: CachedCoverImage(
                                                      url: pl.coverUrl,
                                                      width: 44,
                                                      height: 44,
                                                      borderRadius: 8,
                                                      fallbackIcon: Icons
                                                          .queue_music_rounded,
                                                    ),
                                                    value: selectedKeys
                                                        .contains(pl.uniqueKey),
                                                    title: Text(
                                                      pl.title,
                                                      maxLines: 1,
                                                      overflow:
                                                          TextOverflow.ellipsis,
                                                    ),
                                                    subtitle: Text(
                                                      '${pl.trackCount} 首歌曲',
                                                    ),
                                                    onChanged: (v) {
                                                      setModalState(() {
                                                        if (v == true) {
                                                          selectedKeys.add(
                                                            pl.uniqueKey,
                                                          );
                                                        } else {
                                                          selectedKeys.remove(
                                                            pl.uniqueKey,
                                                          );
                                                        }
                                                      });
                                                    },
                                                  ).forUi(context),
                                              ],
                                            ),
                                    ),
                                  ),
                                  const Divider(height: 12),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () {
                  Navigator.of(ctx).pop(
                    selectedKeys
                        .map((k) => mapByKey[k])
                        .whereType<PlaylistSummary>()
                        .toList(),
                  );
                },
                child: const Text('确定'),
              ).forUi(context, primary: true),
            ],
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final selected = _selected;
    if (selected != null) {
      final session = _session;
      final library = DeviceLibraryView(
        key: ValueKey(session),
        app: widget.appState,
        root: selected.root,
        name: selected.name,
        editConfig: _editConfiguration,
        onSwitchDevice: _openDevice,
        onHelp: _showGuide,
        onScanComplete: (folders) => session == _session
            ? migrateAutomatically(folders: folders, waitForDismissal: false)
            : Future.value(<DeviceFolder>[]),
      );
      if (MediaQuery.disableAnimationsOf(context)) return library;
      return TweenAnimationBuilder<double>(
        key: ValueKey(session),
        tween: Tween(begin: 0, end: 1),
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
        child: library,
        builder: (context, value, child) => Opacity(
          opacity: value,
          child: Transform.translate(
            offset: Offset(0, 7 * (1 - value)),
            child: child,
          ),
        ),
      );
    }
    if (AppUi.isMiuix(context)) {
      final c = mx.MiuixTheme.of(context).colors;
      return ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const MiuixPageTitle('随身听同步'),
          mx.MiuixCard(
            insideMargin: const EdgeInsets.fromLTRB(24, 32, 24, 24),
            child: Column(
              children: [
                mx.MiuixIcon(
                  vector: mx.MiuixIcons.os4.recordingTape,
                  size: 56,
                  tint: c.primary,
                ),
                const SizedBox(height: 16),
                const mx.MiuixText(
                  '连接随身听或 U 盘',
                  fontSize: 20,
                  fontWeight: FontWeight.w600,
                ),
                const SizedBox(height: 8),
                mx.MiuixText(
                  '选择设备或文件夹，浏览音乐并同步歌单',
                  fontSize: 14,
                  color: c.onSurfaceVariantSummary,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 24),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 260),
                  child: SizedBox(
                    width: double.infinity,
                    child: mx.MiuixTextButton(
                      '打开随身听',
                      minHeight: 46,
                      cornerRadius: 24,
                      colors: mx.MiuixButtonDefaults.buttonColorsPrimary(
                        context,
                      ),
                      onPressed: _opening ? null : _openDevice,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          mx.MiuixCard(
            child: mx.MiuixArrowPreference(
              title: '使用说明',
              startAction: mx.MiuixIcon(
                vector: mx.MiuixIcons.os4.help,
                size: 22,
              ),
              onClick: _showGuide,
            ),
          ),
        ],
      );
    }
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Card.filled(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.sd_storage_outlined,
                    size: 36,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                  const SizedBox(height: 16),
                  Text(
                    '随身听同步',
                    style: Theme.of(context).textTheme.headlineSmall,
                  ),
                  const SizedBox(height: 8),
                  const Text('打开随身听或 U 盘，浏览设备里的歌单和音乐，按文件夹同步新歌。'),
                  const SizedBox(height: 20),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      ButtonM3E(
                        onPressed: _opening ? null : _openDevice,
                        icon: const Icon(Icons.folder_open_rounded),
                        label: const Text('打开随身听'),
                        size: ButtonM3ESize.md,
                      ).forUi(context),
                      ButtonM3E(
                        style: ButtonM3EStyle.tonal,
                        onPressed: _showGuide,
                        icon: const Icon(Icons.help_outline_rounded),
                        label: const Text('使用说明'),
                        size: ButtonM3ESize.md,
                      ).forUi(context),
                    ],
                  ),
                ],
              ),
            ),
          ).forUi(context),
        ),
      ),
    );
  }
}
