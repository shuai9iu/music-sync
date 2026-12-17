import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../../app/app_state.dart';
import '../../core/models/audio_quality.dart';
import '../../core/models/playlist.dart';
import '../../core/models/sync_target.dart';
import '../../core/models/track.dart';
import '../../core/platform/music_platform.dart';
import '../../core/services/device_sync_service.dart';
import '../../core/services/platform_storage_service.dart';
import '../widgets/android_directory_browser.dart';
import '../widgets/cached_cover_image.dart';

enum _FolderConflictChoice {
  none,
  cancel,
  useFolder,
  useLocal,
}

class SyncManagerScreen extends StatefulWidget {
  const SyncManagerScreen({super.key, required this.appState});

  final AppState appState;

  @override
  State<SyncManagerScreen> createState() => _SyncManagerScreenState();
}

class _SyncManagerScreenState extends State<SyncManagerScreen> {
  final Map<String, List<PlaylistSummary>> _playlistCache = {};

  String _formatLastSynced(DateTime? dt) {
    if (dt == null) return '尚未同步';
    final diff = DateTime.now().difference(dt);
    if (diff.inMinutes < 1) return '刚刚';
    if (diff.inHours < 1) return '${diff.inMinutes} 分钟前';
    if (diff.inDays < 1) return '${diff.inHours} 小时前';
    final y = dt.year.toString().padLeft(4, '0');
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    final hh = dt.hour.toString().padLeft(2, '0');
    final mm = dt.minute.toString().padLeft(2, '0');
    return '$y-$m-$d $hh:$mm';
  }

  String _formatSpeed(double bytesPerSec) {
    if (bytesPerSec <= 0) return '';
    if (bytesPerSec >= 1024 * 1024) {
      return '${(bytesPerSec / (1024 * 1024)).toStringAsFixed(1)} MB/s';
    }
    return '${(bytesPerSec / 1024).toStringAsFixed(0)} KB/s';
  }

  Future<void> _showFailedTracksDialog(
    List<({Track track, String reason})> failed,
  ) async {
    if (failed.isEmpty || !mounted) return;
    await _showAnimatedDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Row(
          children: [
            Icon(Icons.error_outline_rounded,
                color: Theme.of(ctx).colorScheme.error),
            const SizedBox(width: 10),
            Expanded(child: Text('同步失败明细 (${failed.length} 首)')),
          ],
        ),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480, maxHeight: 360),
          child: SizedBox(
            width: 440,
            child: ListView.separated(
              shrinkWrap: true,
              itemCount: failed.length,
              separatorBuilder: (_, __) => const Divider(height: 1),
              itemBuilder: (_, i) {
                final item = failed[i];
                return ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    '${item.track.title} - ${item.track.artistDisplay}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: Text(
                    item.reason,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: Theme.of(ctx).colorScheme.error,
                    ),
                  ),
                );
              },
            ),
          ),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  Future<T?> _showAnimatedDialog<T>({
    required BuildContext context,
    required WidgetBuilder builder,
    bool barrierDismissible = true,
  }) {
    return showGeneralDialog<T>(
      context: context,
      barrierDismissible: barrierDismissible,
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      barrierColor: Colors.black54,
      transitionDuration: const Duration(milliseconds: 240),
      pageBuilder: (ctx, _, __) => builder(ctx),
      transitionBuilder: (ctx, anim, secondaryAnim, child) {
        final curved = CurvedAnimation(
          parent: anim,
          curve: Curves.easeOutCubic,
          reverseCurve: Curves.easeInCubic,
        );
        return FadeTransition(
          opacity: curved,
          child: ScaleTransition(
            scale: Tween<double>(begin: 0.94, end: 1.0).animate(curved),
            child: child,
          ),
        );
      },
    );
  }

  Future<void> _showSyncFileNoticeDialog(BuildContext ctx) async {
    await _showAnimatedDialog<void>(
      context: ctx,
      builder: (dCtx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.help_outline_rounded),
            SizedBox(width: 10),
            Expanded(child: Text('关于同步文件与配置')),
          ],
        ),
        content: const SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '1. 请勿删除 .music-sync.json',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              SizedBox(height: 4),
              Text(
                '软件会在同步文件夹里自动生成隐藏文件 .music-sync.json，用来记录歌单和已写入的歌曲。如果手动删掉它，软件会失去增量记录，下次同步可能重新下载。',
              ),
              SizedBox(height: 12),
              Text(
                '2. 导入与覆盖的区别',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              SizedBox(height: 4),
              Text(
                '• 导入配置 / 用目录配置覆盖本地：以文件夹里的 .music-sync.json 为准，把里面的歌单和格式读进本软件。\n'
                '• 用本地规则覆盖那里：保留本软件里当前的歌单与格式，下次同步时会按本地规则更新目录文件。',
              ),
            ],
          ),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(dCtx).pop(),
            child: const Text('明白了'),
          ),
        ],
      ),
    );
  }

  Future<({String? path, String? displayName})> _pickAndroidDirectory() async {
    final volumes = await PlatformStorageService.listExternalVolumes();
    if (!mounted) return (path: null, displayName: null);

    final choice = await _showAnimatedDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('选择目标文件夹位置'),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'ColorOS 等系统会屏蔽自带文件选择器里的外接盘，推荐优先使用「内置目录浏览器」（支持直接浏览手机存储与外接 U 盘 / 内存卡）。',
                style: TextStyle(fontSize: 12.5, height: 1.4),
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: () => Navigator.of(ctx).pop('builtin'),
                icon: const Icon(Icons.folder_copy_rounded, size: 18),
                label: const Text('内置目录浏览器（推荐）'),
              ),
              const SizedBox(height: 8),
              for (final vol in volumes) ...[
                FilledButton.tonalIcon(
                  onPressed: () => Navigator.of(ctx).pop('vol:${vol.uuid}'),
                  icon: const Icon(Icons.usb_rounded, size: 18),
                  label: Text('系统 SAF 直达：${vol.description}'),
                ),
                const SizedBox(height: 8),
              ],
              OutlinedButton.icon(
                onPressed: () => Navigator.of(ctx).pop('saf'),
                icon: const Icon(Icons.sd_card_rounded, size: 18),
                label: const Text('系统 SAF 选择器'),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: () => Navigator.of(ctx).pop('local'),
                icon: const Icon(Icons.folder_open_rounded, size: 18),
                label: const Text('系统文件选择器'),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
        ],
      ),
    );
    if (choice == null || !mounted) return (path: null, displayName: null);

    if (choice == 'builtin') {
      final path = await _showAnimatedDialog<String>(
        context: context,
        builder: (_) => const AndroidDirectoryBrowserDialog(),
      );
      return (path: path, displayName: null);
    }

    if (choice.startsWith('vol:')) {
      final uuid = choice.substring(4);
      final uri = await PlatformStorageService.pickSafDirectory(
        volumeUuid: uuid,
        preferDocumentsUi: true,
      );
      if (uri != null && uri.isNotEmpty) {
        final display = await PlatformStorageService.safDisplayName(uri);
        return (path: uri, displayName: display);
      }
      return (path: null, displayName: null);
    }
    if (choice == 'saf') {
      final uri = await PlatformStorageService.pickSafDirectory(
        preferDocumentsUi: true,
      );
      if (uri != null && uri.isNotEmpty) {
        final display = await PlatformStorageService.safDisplayName(uri);
        return (path: uri, displayName: display);
      }
      return (path: null, displayName: null);
    }
    final picked =
        await FilePicker.getDirectoryPath(dialogTitle: '选择目标音乐文件夹');
    return (path: picked, displayName: null);
  }

  Future<void> _startAddTargetFlow() async {
    String? picked;
    String? fallbackName;

    if (!kIsWeb && Platform.isAndroid) {
      final res = await _pickAndroidDirectory();
      picked = res.path;
      fallbackName = res.displayName;
    } else {
      picked = await FilePicker.getDirectoryPath(dialogTitle: '选择随身听 / 目标文件夹');
    }

    if (picked == null || picked.trim().isEmpty || !mounted) return;
    picked = picked.trim();
    if (fallbackName == null || fallbackName.isEmpty) {
      final parts = picked
          .split(RegExp(r'[/\\]'))
          .where((e) => e.isNotEmpty)
          .toList();
      if (parts.isNotEmpty) fallbackName = parts.last;
    }

    final norm = (PlatformStorageService.isSafUri(picked) ||
            PlatformStorageService.isUsbUri(picked))
        ? picked
        : p.normalize(picked);
    final existingLocal = widget.appState.targets.cast<SyncTarget?>().firstWhere(
      (t) {
        if (t == null) return false;
        final otherNorm = (PlatformStorageService.isSafUri(t.targetPath) ||
                PlatformStorageService.isUsbUri(t.targetPath))
            ? t.targetPath.trim()
            : p.normalize(t.targetPath.trim());
        return otherNorm == norm;
      },
      orElse: () => null,
    );

    final preview =
        await widget.appState.syncService.inspectFolderManifest(picked);
    if (!mounted) return;

    // Case 1: Path already belongs to a local rule
    if (existingLocal != null) {
      final hasFolderCfg = preview != null && preview.playlists.isNotEmpty;
      final choice = await _showAnimatedDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Row(
            children: [
              const Icon(Icons.folder_special_rounded),
              const SizedBox(width: 10),
              const Expanded(child: Text('该目录已有本机规则')),
              IconButton(
                tooltip: '查看说明',
                onPressed: () => _showSyncFileNoticeDialog(ctx),
                icon: const Icon(Icons.help_outline_rounded, size: 20),
              ),
            ],
          ),
          content: Text(
            '• 本机规则「${existingLocal.name}」：${existingLocal.format.label}，'
            '歌单 ${existingLocal.boundPlaylists.isEmpty ? '未绑定' : existingLocal.boundPlaylists.map((e) => e.title).join('、')}'
            '${hasFolderCfg ? '\n• 目录内 .music-sync.json：${preview.format.label}，歌单 ${preview.playlistTitles.join('、')}（${preview.trackCount} 首）' : ''}'
            '\n\n请选择要进行的操作：',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('取消'),
            ),
            if (hasFolderCfg)
              FilledButton.tonal(
                onPressed: () => Navigator.of(ctx).pop('use_folder'),
                child: const Text('用目录配置覆盖本地'),
              ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop('edit_local'),
              child: const Text('编辑本地规则'),
            ),
          ],
        ),
      );
      if (!mounted || choice == null) return;
      if (choice == 'use_folder' && preview != null) {
        final updated = existingLocal.copyWith(
          name: preview.name ?? existingLocal.name,
          format: preview.format,
          boundPlaylists: preview.playlists,
        );
        await widget.appState.addOrUpdateTarget(updated);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('已用目录配置更新「${updated.name}」')),
          );
        }
      } else if (choice == 'edit_local') {
        await _openTargetEditor(existingLocal);
      }
      return;
    }

    // Case 2: Different path/URI on this machine, but already contains .music-sync.json
    if (preview != null && preview.playlists.isNotEmpty) {
      // Check if this folder actually belongs to an existing local SyncTarget
      // (e.g. same target_id or identical bound playlists from another mount/URI)
      final previewPlKeys = preview.playlists.map((e) => e.uniqueKey).toSet();
      final matchedExisting = widget.appState.targets.cast<SyncTarget?>().firstWhere(
        (t) {
          if (t == null) return false;
          if (preview.targetId != null && preview.targetId == t.id) {
            return true;
          }
          if (t.boundPlaylists.isNotEmpty) {
            final localPlKeys =
                t.boundPlaylists.map((e) => e.uniqueKey).toSet();
            if (localPlKeys.length == previewPlKeys.length &&
                localPlKeys.containsAll(previewPlKeys)) {
              return true;
            }
          }
          return false;
        },
        orElse: () => null,
      );

      if (matchedExisting != null) {
        final action = await _showAnimatedDialog<String>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Row(
              children: [
                Icon(Icons.devices_other_rounded,
                    color: Theme.of(ctx).colorScheme.primary),
                const SizedBox(width: 10),
                const Expanded(child: Text('识别到相同歌单 / 同一台设备')),
              ],
            ),
            content: Text(
              '本机已存在相同配置「${matchedExisting.name}」：\n'
              '• 原路径：${matchedExisting.targetPath}\n'
              '• 新路径：$picked\n'
              '• 歌单：${preview.playlistTitles.join('、')}（${preview.trackCount} 首）\n\n'
              '• 「更新原配置目录」：直接把「${matchedExisting.name}」更新为新路径（推荐，避免出现两条重复配置）。\n'
              '• 「仍新建一条」：保留原配置，额外再创建一条独立规则。',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text('取消'),
              ),
              OutlinedButton(
                onPressed: () => Navigator.of(ctx).pop('create_new'),
                child: const Text('仍新建一条'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(ctx).pop('update_existing'),
                child: const Text('更新原配置目录'),
              ),
            ],
          ),
        );
        if (!mounted || action == null) return;
        if (action == 'update_existing') {
          final updated = matchedExisting.copyWith(
            targetPath: picked,
            name: preview.name ?? matchedExisting.name,
            format: preview.format,
            boundPlaylists: preview.playlists,
          );
          await widget.appState.addOrUpdateTarget(updated);
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('已更新「${updated.name}」的设备目录，未重复创建')),
            );
          }
          return;
        }
        // If 'create_new', fall through to normal import/reset editor
      }

      final choice = await _showAnimatedDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Row(
            children: [
              Icon(Icons.auto_awesome_rounded,
                  color: Theme.of(ctx).colorScheme.primary),
              const SizedBox(width: 10),
              const Expanded(child: Text('发现已有同步配置')),
              IconButton(
                tooltip: '查看说明',
                onPressed: () => _showSyncFileNoticeDialog(ctx),
                icon: const Icon(Icons.help_outline_rounded, size: 20),
              ),
            ],
          ),
          content: Text(
            '该文件夹内已存在 .music-sync.json：\n'
            '• 名称：${preview.name ?? fallbackName ?? '未命名'}\n'
            '• 格式：${preview.format.label}\n'
            '• 歌单：${preview.playlistTitles.join('、')}\n'
            '• 已记录曲目：${preview.trackCount} 首\n\n'
            '• 「导入该配置」：直接沿用文件夹里现有的歌单与格式设置。\n'
            '• 「重新设置」：不导入旧歌单，由你重新选择歌单与格式（下次同步时会覆盖原配置）。\n\n'
            '提示：请勿删除文件夹内的 .music-sync.json，否则会丢失已同步记录。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('取消'),
            ),
            OutlinedButton(
              onPressed: () => Navigator.of(ctx).pop('new_blank'),
              child: const Text('重新设置'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop('import'),
              child: const Text('导入该配置'),
            ),
          ],
        ),
      );
      if (!mounted || choice == null) return;
      if (choice == 'import') {
        await _openTargetEditor(
          null,
          initialPath: picked,
          initialName: preview.name ?? fallbackName,
          initialFormat: preview.format,
          initialPlaylists: preview.playlists,
          initialHint:
              '已从目录内 .music-sync.json 导入 ${preview.playlists.length} 个歌单（${preview.trackCount} 首已记录）',
        );
      } else if (choice == 'new_blank') {
        await _openTargetEditor(
          null,
          initialPath: picked,
          initialName: fallbackName,
        );
      }
      return;
    }

    // Case 3: Empty / brand-new folder
    await _openTargetEditor(
      null,
      initialPath: picked,
      initialName: fallbackName,
    );
  }

  Future<void> _openTargetEditor(
    SyncTarget? existing, {
    String? initialPath,
    String? initialName,
    DeviceTranscodeFormat? initialFormat,
    List<PlaylistSummary>? initialPlaylists,
    String? initialHint,
  }) async {
    final nameCtrl =
        TextEditingController(text: existing?.name ?? initialName ?? '');
    final pathCtrl =
        TextEditingController(text: existing?.targetPath ?? initialPath ?? '');
    var format =
        existing?.format ?? initialFormat ?? DeviceTranscodeFormat.mp3_192;
    var deleteOrphaned = existing?.deleteOrphanedOnDevice ?? false;
    final bound = List<PlaylistSummary>.from(
      existing?.boundPlaylists ?? initialPlaylists ?? const [],
    );
    String? importedHint = initialHint;

    final saved = await _showAnimatedDialog<SyncTarget>(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setModalState) {
            Future<void> tryAutoImportFromFolder(
              String folderPath, {
              String? fallbackDisplayName,
            }) async {
              final preview = await widget.appState.syncService
                  .inspectFolderManifest(folderPath);
              if (!ctx.mounted) return;
              if (preview != null && preview.playlists.isNotEmpty) {
                if (existing == null || bound.isEmpty) {
                  setModalState(() {
                    format = preview.format;
                    bound
                      ..clear()
                      ..addAll(preview.playlists);
                    if (preview.name != null &&
                        (nameCtrl.text.trim().isEmpty ||
                            nameCtrl.text.trim() == fallbackDisplayName)) {
                      nameCtrl.text = preview.name!;
                    }
                    importedHint =
                        '已自动导入目录内的 .music-sync.json（${preview.playlists.length} 个歌单，${preview.trackCount} 首已记录）';
                  });
                }
              } else {
                setModalState(() => importedHint = null);
              }
            }

            final size = MediaQuery.sizeOf(ctx);
            final isWide = size.width >= 760;
            final dialogW =
                isWide ? 600.0 : (size.width * 0.92).clamp(300.0, 480.0);
            return AlertDialog(
              insetPadding:
                  const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
              title: Row(
                children: [
                  Expanded(
                    child: Text(
                      existing == null
                          ? (initialHint != null ? '导入已有同步配置' : '新建同步配置')
                          : '编辑同步文件夹',
                    ),
                  ),
                  IconButton(
                    tooltip: '关于同步文件与配置',
                    onPressed: () => _showSyncFileNoticeDialog(ctx),
                    icon: const Icon(Icons.help_outline_rounded, size: 20),
                  ),
                ],
              ),
              content: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: dialogW,
                  maxHeight: size.height * 0.82,
                ),
                child: SizedBox(
                  width: dialogW,
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                      TextField(
                        controller: nameCtrl,
                        decoration: const InputDecoration(
                          labelText: '文件夹 / 规则名称',
                          hintText: '例如：华语精选 / 运动歌单（留空则自动命名）',
                        ),
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: pathCtrl,
                              decoration: const InputDecoration(
                                labelText: '目标文件夹路径',
                                hintText: '/run/media/mp3/华语精选',
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          IconButton.filledTonal(
                            onPressed: () async {
                              final picked = await FilePicker.getDirectoryPath(
                                dialogTitle: '选择目标音乐文件夹',
                              );
                              if (picked != null) {
                                final parts = picked
                                    .split(RegExp(r'[/\\]'))
                                    .where((e) => e.isNotEmpty)
                                    .toList();
                                final folderName =
                                    parts.isNotEmpty ? parts.last : null;
                                setModalState(() {
                                  pathCtrl.text = picked;
                                  if (nameCtrl.text.trim().isEmpty &&
                                      folderName != null) {
                                    nameCtrl.text = folderName;
                                  }
                                });
                                await tryAutoImportFromFolder(
                                  picked,
                                  fallbackDisplayName: folderName,
                                );
                              }
                            },
                            icon: const Icon(Icons.folder_open_rounded),
                            tooltip: '浏览文件夹',
                          ),
                          if (!kIsWeb && Platform.isAndroid) ...[
                            const SizedBox(width: 6),
                            IconButton.filledTonal(
                              onPressed: () async {
                                final res = await _pickAndroidDirectory();
                                final uri = res.path;
                                if (uri != null && uri.isNotEmpty) {
                                  final display = res.displayName;
                                  setModalState(() {
                                    pathCtrl.text = uri;
                                    if (nameCtrl.text.trim().isEmpty &&
                                        display != null &&
                                        display.isNotEmpty) {
                                      nameCtrl.text = display;
                                    }
                                  });
                                  await tryAutoImportFromFolder(
                                    uri,
                                    fallbackDisplayName: display,
                                  );
                                }
                              },
                              icon: const Icon(Icons.sd_card_rounded),
                              tooltip: 'SAF 授权外接存储 / 内存卡 / MP3',
                            ),
                          ],
                        ],
                      ),
                      if (importedHint != null) ...[
                        const SizedBox(height: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: Theme.of(ctx)
                                .colorScheme
                                .primaryContainer
                                .withValues(alpha: 0.55),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Row(
                            children: [
                              Icon(
                                Icons.download_done_rounded,
                                size: 16,
                                color: Theme.of(ctx).colorScheme.primary,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  importedHint!,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: Theme.of(ctx)
                                        .colorScheme
                                        .onPrimaryContainer,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      const SizedBox(height: 12),
                      const SizedBox(height: 4),
                      Text(
                        '输出格式 / 音质',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final f in DeviceTranscodeFormat.values)
                            ChoiceChip(
                              showCheckmark: false,
                              selected: format == f,
                              label: Text(switch (f) {
                                DeviceTranscodeFormat.original => '原始音质',
                                DeviceTranscodeFormat.flac => 'FLAC 无损',
                                DeviceTranscodeFormat.mp3_320 => 'MP3 320k',
                                DeviceTranscodeFormat.mp3_192 => 'MP3 192k',
                                DeviceTranscodeFormat.mp3_128 => 'MP3 128k',
                                DeviceTranscodeFormat.mp3_96 => 'MP3 96k',
                              }),
                              onSelected: (_) =>
                                  setModalState(() => format = f),
                            ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      AnimatedSwitcher(
                        duration: const Duration(milliseconds: 200),
                        switchInCurve: Curves.easeOutCubic,
                        child: Container(
                          key: ValueKey(format.id),
                          width: double.infinity,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: Theme.of(ctx).colorScheme.surfaceContainerLow,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            format.description,
                            style: TextStyle(
                              fontSize: 12,
                              height: 1.4,
                              color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('自动删除歌单里已移除的歌'),
                        subtitle: const Text(
                          '从云端歌单删掉的歌，同步时也会从这个文件夹里删掉（不会动你手动放进去的歌）',
                        ),
                        value: deleteOrphaned,
                        onChanged: (v) => setModalState(() => deleteOrphaned = v),
                      ),
                      const Divider(),
                      Row(
                        children: [
                          Text(
                            '已绑定歌单 (${bound.length})',
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                          const Spacer(),
                          TextButton.icon(
                            onPressed: () async {
                              final picked = await _pickPlaylists(ctx, bound);
                              if (picked != null) {
                                setModalState(() {
                                  bound
                                    ..clear()
                                    ..addAll(picked);
                                });
                              }
                            },
                            icon: const Icon(Icons.playlist_add_rounded, size: 18),
                            label: const Text('选择歌单'),
                          ),
                        ],
                      ),
                      if (bound.isEmpty)
                        Text(
                          '尚未绑定歌单（可跨平台绑定网易云、酷狗、汽水歌单）',
                          style: TextStyle(
                            color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                            fontSize: 12.5,
                          ),
                        )
                      else
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: bound
                              .map((p) => Chip(
                                    label: Text(p.title),
                                    onDeleted: () {
                                      setModalState(() => bound.remove(p));
                                    },
                                  ))
                              .toList(),
                        ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Icon(
                            Icons.info_outline_rounded,
                            size: 14,
                            color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              '请勿删除文件夹内的 .music-sync.json，它是增量同步与防重下的凭证',
                              style: TextStyle(
                                fontSize: 11.5,
                                color:
                                    Theme.of(ctx).colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(ctx).pop(),
                  child: const Text('取消'),
                ),
                FilledButton(
                  onPressed: () async {
                    final path = pathCtrl.text.trim();
                    if (path.isEmpty) return;
                    final res = await _resolveFolderConflict(
                      dialogContext: ctx,
                      path: path,
                      excludeTargetId: existing?.id,
                      currentFormat: format,
                      currentPlaylists: bound,
                    );
                    if (!ctx.mounted) return;
                    if (res.choice == _FolderConflictChoice.cancel) return;
                    if (res.choice == _FolderConflictChoice.useFolder &&
                        res.folderPreview != null) {
                      final pInfo = res.folderPreview!;
                      format = pInfo.format;
                      bound
                        ..clear()
                        ..addAll(pInfo.playlists);
                      if (pInfo.name != null && nameCtrl.text.trim().isEmpty) {
                        nameCtrl.text = pInfo.name!;
                      }
                    }
                    var name = nameCtrl.text.trim();
                    if (name.isEmpty) {
                      if (bound.isNotEmpty) {
                        name = bound.first.title;
                      } else {
                        final parts = path.split(RegExp(r'[/\\]')).where((e) => e.isNotEmpty).toList();
                        name = parts.isNotEmpty ? parts.last : '同步文件夹';
                      }
                    }
                    final targetId = res.conflictTarget?.id ??
                        existing?.id ??
                        DateTime.now().microsecondsSinceEpoch.toString();
                    Navigator.of(ctx).pop(SyncTarget(
                      id: targetId,
                      name: name,
                      targetPath: path,
                      format: format,
                      boundPlaylists: bound,
                      deleteOrphanedOnDevice: deleteOrphaned,
                      lastSyncedAt: existing?.lastSyncedAt,
                    ));
                  },
                  child: const Text('保存'),
                ),
              ],
            );
          },
        );
      },
    );

    if (saved != null) {
      await widget.appState.addOrUpdateTarget(saved);
    }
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
            adapter.getUserPlaylists().then((list) {
              _playlistCache[pid] = list;
              for (final p in list) {
                mapByKey[p.uniqueKey] = p;
              }
              loadingPlatforms.remove(pid);
              if (ctx.mounted) setModalState(() {});
            }).catchError((Object e) {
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
          final showBookmarked = bookmarked.isNotEmpty &&
              (activeFilter == 'all' || activeFilter == 'bookmarked');
          final showFilterBar =
              loggedAdapters.length + (bookmarked.isNotEmpty ? 1 : 0) > 1;

          final size = MediaQuery.sizeOf(ctx);
          final isWide = size.width >= 760;
          final pickerW =
              isWide ? 640.0 : (size.width * 0.9).clamp(300.0, 480.0);
          final pickerH = isWide
              ? (size.height * 0.68).clamp(440.0, 620.0)
              : (size.height * 0.62).clamp(340.0, 480.0);

          return AlertDialog(
            insetPadding:
                const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
            title: Row(
              children: [
                const Expanded(child: Text('选择要同步的歌单')),
                if (loggedAdapters.isNotEmpty)
                  IconButton(
                    tooltip: '刷新歌单',
                    onPressed: () {
                      setModalState(() {
                        for (final a in loggedAdapters) {
                          loadPlatform(a.id, force: true);
                        }
                      });
                    },
                    icon: const Icon(Icons.refresh_rounded, size: 20),
                  ),
              ],
            ),
            content: SizedBox(
              width: pickerW,
              height: pickerH,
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
                                ),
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
                                        () => activeFilter = 'bookmarked'),
                                  ),
                                  const SizedBox(width: 8),
                                ],
                                for (final a in loggedAdapters) ...[
                                  ChoiceChip(
                                    showCheckmark: false,
                                    avatar: loadingPlatforms.contains(a.id)
                                        ? const SizedBox(
                                            width: 14,
                                            height: 14,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 2,
                                            ),
                                          )
                                        : Icon(
                                            a.icon,
                                            size: 16,
                                            color: a.accentColor,
                                          ),
                                    label: Text(a.shortName),
                                    selected: activeFilter == a.id,
                                    onSelected: (_) =>
                                        setModalState(() => activeFilter = a.id),
                                  ),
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
                                  padding: const EdgeInsets.fromLTRB(4, 8, 4, 4),
                                  child: Row(
                                    children: [
                                      Icon(
                                        Icons.bookmark_rounded,
                                        size: 18,
                                        color: Theme.of(ctx).colorScheme.primary,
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
                                        const EdgeInsets.symmetric(horizontal: 4),
                                    secondary: CachedCoverImage(
                                      url: pl.coverUrl,
                                      width: 44,
                                      height: 44,
                                      borderRadius: 8,
                                      fallbackIcon: Icons.queue_music_rounded,
                                    ),
                                    value: selectedKeys.contains(pl.uniqueKey),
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
                                  ),
                                const Divider(height: 12),
                              ],
                              for (final a in visibleAdapters) ...[
                                Padding(
                                  padding: const EdgeInsets.fromLTRB(4, 8, 4, 4),
                                  child: Row(
                                    children: [
                                      Icon(a.icon, size: 18, color: a.accentColor),
                                      const SizedBox(width: 8),
                                      Text(
                                        a.displayName,
                                        style: const TextStyle(
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      if (loadingPlatforms.contains(a.id))
                                        const SizedBox(
                                          width: 14,
                                          height: 14,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                          ),
                                        )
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
                                    duration: const Duration(milliseconds: 240),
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
                                            padding: const EdgeInsets.symmetric(
                                                horizontal: 8, vertical: 4),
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
                                                        vertical: 8),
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
                                                    key: ValueKey(
                                                        'empty_${a.id}'),
                                                    padding: const EdgeInsets
                                                        .symmetric(
                                                        horizontal: 8,
                                                        vertical: 6),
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
                                                    key:
                                                        ValueKey('list_${a.id}'),
                                                    mainAxisSize:
                                                        MainAxisSize.min,
                                                    children: [
                                                      for (final pl
                                                          in _playlistCache[
                                                                  a.id] ??
                                                              const <PlaylistSummary>[])
                                                        CheckboxListTile(
                                                          contentPadding:
                                                              const EdgeInsets
                                                                  .symmetric(
                                                                  horizontal:
                                                                      4),
                                                          secondary:
                                                              CachedCoverImage(
                                                            url: pl.coverUrl,
                                                            width: 44,
                                                            height: 44,
                                                            borderRadius: 8,
                                                            fallbackIcon: Icons
                                                                .queue_music_rounded,
                                                          ),
                                                          value: selectedKeys
                                                              .contains(
                                                                  pl.uniqueKey),
                                                          title: Text(
                                                            pl.title,
                                                            maxLines: 1,
                                                            overflow:
                                                                TextOverflow
                                                                    .ellipsis,
                                                          ),
                                                          subtitle: Text(
                                                              '${pl.trackCount} 首歌曲'),
                                                          onChanged: (v) {
                                                            setModalState(() {
                                                              if (v == true) {
                                                                selectedKeys.add(
                                                                    pl.uniqueKey);
                                                              } else {
                                                                selectedKeys
                                                                    .remove(pl
                                                                        .uniqueKey);
                                                              }
                                                            });
                                                          },
                                                        ),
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
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _syncAllTargets() async {
    if (widget.appState.targets.isEmpty || widget.appState.isSyncing) return;
    try {
      final res = await widget.appState.runAllSyncs();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            res.cancelled
                ? '已停止同步：已传输 ${res.copied} 首，跳过 ${res.skipped} 首，失败 ${res.failed} 首'
                : '全部同步完成：传输 ${res.copied} 首，跳过 ${res.skipped} 首，失败 ${res.failed} 首',
          ),
          action: res.failedTracks.isNotEmpty
              ? SnackBarAction(
                  label: '查看明细',
                  onPressed: () => _showFailedTracksDialog(res.failedTracks),
                )
              : null,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('批量同步中断：$e')),
      );
    }
  }

  Future<void> _showGuideDialog() async {
    final scheme = Theme.of(context).colorScheme;
    await _showAnimatedDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.help_outline_rounded),
            SizedBox(width: 10),
            Text('随身听同步 · 使用说明'),
          ],
        ),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '它是干嘛的？',
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    color: scheme.primary,
                  ),
                ),
                const SizedBox(height: 4),
                const Text(
                  '专门用来把你在网易云、QQ、酷狗等平台收藏的云端歌单，自动同步到 MP3 播放器、车载 U 盘或手机本地文件夹里。'
                  '以后云端歌单加了新歌或删了旧歌，插上设备点一下同步就能自动对齐，不用每次全删重拷，也不会重复下载。',
                ),
                const SizedBox(height: 14),
                Text(
                  '三步上手',
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    color: scheme.primary,
                  ),
                ),
                const SizedBox(height: 6),
                const Text('1. 选文件夹：在 MP3 / U 盘里选一个目标文件夹（一个设备里可以建多个文件夹，分别对应不同歌单）。'),
                const SizedBox(height: 4),
                const Text('2. 选格式与歌单：绑定云端歌单；如果老式随身听不支持 FLAC，可选 MP3 320k / 192k 自动转码后拷入。'),
                const SizedBox(height: 4),
                const Text('3. 一键同步：软件会在目标文件夹里维护一份 .music-sync.json 清单，只补齐新增歌曲；请勿手动删除该文件，否则下次会重新全量校验下载。'),
                const SizedBox(height: 14),
                Text(
                  '关于电脑空间',
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    color: scheme.primary,
                  ),
                ),
                const SizedBox(height: 4),
                const Text(
                  '默认为「省空间直写模式」：下完写进随身听就自动删掉电脑临时文件。如果你有多台随身听想复用同一首歌，可以在「设置」里开启「保留歌曲缓存」。',
                ),
              ],
            ),
          ),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('明白了'),
          ),
        ],
      ),
    );
  }

  Future<({
    _FolderConflictChoice choice,
    FolderManifestPreview? folderPreview,
    SyncTarget? conflictTarget,
  })> _resolveFolderConflict({
    required BuildContext dialogContext,
    required String path,
    String? excludeTargetId,
    required DeviceTranscodeFormat currentFormat,
    required List<PlaylistSummary> currentPlaylists,
  }) async {
    final norm = (PlatformStorageService.isSafUri(path) ||
            PlatformStorageService.isUsbUri(path))
        ? path.trim()
        : p.normalize(path.trim());

    final info = await widget.appState.syncService.inspectFolderManifest(path);

    // 1. Check if another local SyncTarget already uses this path
    final other = widget.appState.targets.cast<SyncTarget?>().firstWhere(
      (t) {
        if (t == null || t.id == excludeTargetId) return false;
        final otherNorm = (PlatformStorageService.isSafUri(t.targetPath) ||
                PlatformStorageService.isUsbUri(t.targetPath))
            ? t.targetPath.trim()
            : p.normalize(t.targetPath.trim());
        return otherNorm == norm;
      },
      orElse: () => null,
    );
    if (other != null) {
      if (!dialogContext.mounted) {
        return (
          choice: _FolderConflictChoice.cancel,
          folderPreview: info,
          conflictTarget: other,
        );
      }
      final hasFolderPlaylists = info != null && info.playlists.isNotEmpty;
      final folderDesc = hasFolderPlaylists
          ? '\n• 目录内 .music-sync.json：${info.format.label}，歌单 ${info.playlistTitles.join('、')}（${info.trackCount} 首）'
          : '';
      final localDesc =
          '• 本机规则「${other.name}」：${other.format.label}，歌单 ${other.boundPlaylists.isEmpty ? '未绑定' : other.boundPlaylists.map((p) => p.title).join('、')}';

      final picked = await _showAnimatedDialog<_FolderConflictChoice>(
        context: dialogContext,
        builder: (ctx) => AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.warning_amber_rounded),
              SizedBox(width: 10),
              Expanded(child: Text('该文件夹已被本机规则使用')),
            ],
          ),
          content: Text(
            '$localDesc$folderDesc\n\n请选择处理方式：',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(_FolderConflictChoice.cancel),
              child: const Text('取消导入'),
            ),
            if (hasFolderPlaylists)
              FilledButton.tonal(
                onPressed: () =>
                    Navigator.of(ctx).pop(_FolderConflictChoice.useFolder),
                child: const Text('用目录配置覆盖本地规则'),
              ),
            FilledButton(
              onPressed: () =>
                  Navigator.of(ctx).pop(_FolderConflictChoice.useLocal),
              child: const Text('用本地规则覆盖那里'),
            ),
          ],
        ),
      );
      return (
        choice: picked ?? _FolderConflictChoice.cancel,
        folderPreview: info,
        conflictTarget: other,
      );
    }

    // 2. Check if the folder on disk has a .music-sync.json that differs from local rule
    if (info != null && info.playlists.isNotEmpty && currentPlaylists.isNotEmpty) {
      final currentKeys = currentPlaylists.map((e) => e.uniqueKey).toSet();
      final folderKeys = info.playlistIds.toSet();
      final isSameTargetId =
          excludeTargetId != null && info.targetId == excludeTargetId;
      final hasSamePlaylists = currentKeys.length == folderKeys.length &&
          currentKeys.containsAll(folderKeys);
      final hasOverlap = info.playlistIds.any(currentKeys.contains);

      final isModifiedSameRule =
          isSameTargetId && (!hasSamePlaylists || info.format != currentFormat);
      final isDifferentRuleFolder = !hasOverlap;

      if (isModifiedSameRule || isDifferentRuleFolder) {
        if (!dialogContext.mounted) {
          return (
            choice: _FolderConflictChoice.cancel,
            folderPreview: info,
            conflictTarget: null,
          );
        }
        final names = info.playlistTitles.isEmpty
            ? '其他歌单'
            : info.playlistTitles.join('、');
        final localNames = currentPlaylists.map((p) => p.title).join('、');
        final picked = await _showAnimatedDialog<_FolderConflictChoice>(
          context: dialogContext,
          builder: (ctx) => AlertDialog(
            title: Row(
              children: [
                const Icon(Icons.sync_problem_rounded),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    isModifiedSameRule
                        ? '检测到目录配置与本地规则不一致'
                        : '检测到目录内已有其他同步配置',
                  ),
                ),
              ],
            ),
            content: Text(
              '• 本地规则：${currentFormat.label}\n  歌单：$localNames\n\n'
              '• 目录内 .music-sync.json（共 ${info.trackCount} 首）：${info.format.label}\n  歌单：$names\n\n'
              '请选择要保留哪一方的配置：',
            ),
            actions: [
              TextButton(
                onPressed: () =>
                    Navigator.of(ctx).pop(_FolderConflictChoice.cancel),
                child: const Text('取消'),
              ),
              FilledButton.tonal(
                onPressed: () =>
                    Navigator.of(ctx).pop(_FolderConflictChoice.useFolder),
                child: const Text('用目录配置覆盖本地规则'),
              ),
              FilledButton(
                onPressed: () =>
                    Navigator.of(ctx).pop(_FolderConflictChoice.useLocal),
                child: const Text('用本地规则覆盖那里'),
              ),
            ],
          ),
        );
        return (
          choice: picked ?? _FolderConflictChoice.cancel,
          folderPreview: info,
          conflictTarget: null,
        );
      }
    }
    return (
      choice: _FolderConflictChoice.none,
      folderPreview: info,
      conflictTarget: null,
    );
  }

  Future<SyncTarget?> _pickAndSaveTargetFolder(SyncTarget target) async {
    String? picked;
    if (!kIsWeb && Platform.isAndroid) {
      final res = await _pickAndroidDirectory();
      picked = res.path;
    } else {
      picked = await FilePicker.getDirectoryPath(
        dialogTitle: '选择「${target.name}」目标文件夹',
      );
    }
    if (picked == null || picked.trim().isEmpty || !mounted) return null;
    final res = await _resolveFolderConflict(
      dialogContext: context,
      path: picked.trim(),
      excludeTargetId: target.id,
      currentFormat: target.format,
      currentPlaylists: target.boundPlaylists,
    );
    if (res.choice == _FolderConflictChoice.cancel) return null;

    var updated = target.copyWith(targetPath: picked.trim());
    if (res.choice == _FolderConflictChoice.useFolder &&
        res.folderPreview != null) {
      final pInfo = res.folderPreview!;
      updated = updated.copyWith(
        name: pInfo.name ?? updated.name,
        format: pInfo.format,
        boundPlaylists: pInfo.playlists,
      );
    }
    await widget.appState.addOrUpdateTarget(updated);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            res.choice == _FolderConflictChoice.useFolder
                ? '已用目录配置覆盖「${updated.name}」'
                : '已更新「${updated.name}」目标目录',
          ),
        ),
      );
    }
    return updated;
  }

  Future<SyncTarget?> _ensureTargetFolderReady(SyncTarget target) async {
    if (PlatformStorageService.isSafUri(target.targetPath) ||
        PlatformStorageService.isUsbUri(target.targetPath)) {
      return target;
    }
    if (await Directory(target.targetPath).exists()) {
      return target;
    }
    if (!mounted) return null;
    final relocate = await _showAnimatedDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.folder_off_rounded),
            SizedBox(width: 10),
            Expanded(child: Text('找不到目标文件夹')),
          ],
        ),
        content: Text(
          '当前路径不存在：\n${target.targetPath}\n\n'
          '可能是随身听或 U 盘重新接入后挂载路径/盘符发生了变化。是否立即重新选择文件夹并继续同步？',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.of(ctx).pop(true),
            icon: const Icon(Icons.folder_open_rounded, size: 18),
            label: const Text('选择新目录并同步'),
          ),
        ],
      ),
    );
    if (relocate != true) return null;
    return _pickAndSaveTargetFolder(target);
  }

  Future<void> _startSync(SyncTarget target) async {
    if (widget.appState.isSyncing) return;
    final readyTarget = await _ensureTargetFolderReady(target);
    if (readyTarget == null || !mounted) return;
    target = readyTarget;

    widget.appState.setSyncChecking(target.id, '正在分析云端与设备差异…');
    try {
      final repoRoot = widget.appState.settings.repositoryDirectory;
      final plan = await widget.appState.syncService.buildPlan(
        repoRoot: repoRoot,
        target: target,
      );
      if (!mounted) {
        widget.appState.clearSyncChecking();
        return;
      }
      final isAlreadyFree = plan.needTransferCount == 0 &&
          (!target.deleteOrphanedOnDevice || plan.orphanedTracks.isEmpty) &&
          !plan.manifestWasCorrupted &&
          plan.renamedTracks.isEmpty;

      final confirmed = await _showAnimatedDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(
            isAlreadyFree ? '🎉 恭喜！当前 MP3 是 Free 的!!' : '同步确认 · ${target.name}',
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (isAlreadyFree) ...[
                Text(
                  '歌单全部 ${plan.uniqueTracks.length} 首歌曲都已整整齐齐躺在「${target.name}」里了，1 首也不用补，直接拔了就能听！',
                  style: const TextStyle(height: 1.45),
                ),
                const SizedBox(height: 8),
                Text(
                  '歌单去重曲目：${plan.uniqueTracks.length} 首 · 文件夹内已有：${plan.alreadySyncedCount} 首',
                  style: TextStyle(
                    fontSize: 12.5,
                    color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                  ),
                ),
              ] else ...[
                if (plan.manifestWasCorrupted)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Text(
                      '⚠️ 检测到目录清单 (.music-sync.json) 部分损坏，已智能抢救恢复 ${plan.manifestRecoveredCount} 条记录，本次同步将自动重写完整清单。',
                      style: TextStyle(
                        color: Theme.of(ctx).colorScheme.error,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                Text('歌单去重曲目：${plan.uniqueTracks.length} 首'),
                Text('需下载并同步：${plan.needTransferCount} 首'),
                Text('文件夹内已有（跳过）：${plan.alreadySyncedCount} 首'),
                if (plan.renamedTracks.isNotEmpty)
                  Text('识别到本地改名曲目：${plan.renamedTracks.length} 首（自动关联跳过）'),
                if (target.deleteOrphanedOnDevice &&
                    plan.orphanedTracks.isNotEmpty)
                  Text('歌单已移出待删除：${plan.orphanedTracks.length} 首'),
                Text(
                  widget.appState.settings.keepSyncLocalCache
                      ? '同步模式：保留电脑本地缓存'
                      : '同步模式：省空间直写（写完自动清理临时文件）',
                ),
              ],
            ],
          ),
          actions: isAlreadyFree
              ? [
                  FilledButton(
                    onPressed: () => Navigator.of(ctx).pop(false),
                    child: const Text('太棒了'),
                  ),
                ]
              : [
                  TextButton(
                    onPressed: () => Navigator.of(ctx).pop(false),
                    child: const Text('取消'),
                  ),
                  FilledButton(
                    onPressed: () => Navigator.of(ctx).pop(true),
                    child: const Text('开始增量同步'),
                  ),
                ],
        ),
      );
      if (confirmed != true) {
        widget.appState.clearSyncChecking();
        return;
      }

      final result = await widget.appState.runSingleSync(
        target: target,
        plan: plan,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            result.cancelled
                ? '已停止同步（已完成 ${result.copiedCount} 首，跳过 ${result.skippedCount} 首，失败 ${result.failedCount} 首）'
                : '同步完成：传输 ${result.copiedCount} 首，跳过 ${result.skippedCount} 首，失败 ${result.failedCount} 首',
          ),
          action: result.failedTracks.isNotEmpty
              ? SnackBarAction(
                  label: '查看明细',
                  onPressed: () =>
                      _showFailedTracksDialog(result.failedTracks),
                )
              : null,
        ),
      );
    } catch (e) {
      widget.appState.clearSyncChecking();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('同步失败：$e')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final targets = widget.appState.targets;
    final syncingTargetId = widget.appState.syncingTargetId;
    final progress = widget.appState.syncProgress;
    final cancelToken = widget.appState.syncCancelToken;
    final lastSummary = widget.appState.lastSyncSummary;
    final lastFailed = widget.appState.lastSyncFailedTracks;
    final scheme = Theme.of(context).colorScheme;
    final compact = MediaQuery.sizeOf(context).width < 600;
    final keepCache = widget.appState.settings.keepSyncLocalCache;

    Widget buildInfoRow(IconData icon, String text, {int maxLines = 1}) {
      return Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 1.5),
              child: Icon(icon, size: 15, color: scheme.onSurfaceVariant),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                text,
                maxLines: maxLines,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: scheme.onSurfaceVariant,
                  fontSize: 12.5,
                  height: 1.35,
                ),
              ),
            ),
          ],
        ),
      );
    }

    Widget buildStatChip(String label, Color bg, Color fg) {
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

    return Scaffold(
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
            child: Card(
              elevation: 0,
              color: scheme.primaryContainer.withValues(alpha: 0.4),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
                side: BorderSide(
                  color: scheme.primary.withValues(alpha: 0.18),
                ),
              ),
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: compact ? 12 : 16,
                  vertical: compact ? 10 : 12,
                ),
                child: Row(
                  children: [
                    Container(
                      width: 38,
                      height: 38,
                      decoration: BoxDecoration(
                        color: scheme.primary.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Icon(
                        Icons.sd_storage_rounded,
                        color: scheme.primary,
                        size: 20,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Flexible(
                                child: Text(
                                  compact ? '随身听同步' : '随身听 / 文件夹增量同步',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.bold,
                                    fontSize: 15,
                                  ),
                                ),
                              ),
                              if (!compact) ...[
                                const SizedBox(width: 8),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: scheme.surface.withValues(alpha: 0.7),
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                  child: Text(
                                    keepCache ? '本地缓存复用' : '省空间直写',
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                      color: scheme.primary,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                          const SizedBox(height: 2),
                          Text(
                            compact
                                ? '${keepCache ? '缓存复用' : '省空间直写'} · 按歌单增量同步'
                                : '按目录内 .music-sync.json 清单增量比对，仅补传新增歌曲（可在设置切换缓存模式）',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: scheme.onSurfaceVariant,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      onPressed: _showGuideDialog,
                      tooltip: '查看使用说明',
                      icon: const Icon(Icons.help_outline_rounded),
                    ),
                    if (targets.length > 1) ...[
                      const SizedBox(width: 4),
                      FilledButton.tonalIcon(
                        onPressed:
                            syncingTargetId != null ? null : _syncAllTargets,
                        icon: const Icon(Icons.sync_rounded, size: 18),
                        label: Text(compact ? '全部同步' : '一键全部同步'),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
          AnimatedSize(
            duration: const Duration(milliseconds: 240),
            curve: Curves.easeOutCubic,
            child: (syncingTargetId != null && progress != null)
                ? Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                    child: Card(
                      elevation: 0,
                      color: scheme.surfaceContainerLow,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16),
                        side: BorderSide(
                          color: scheme.primary.withValues(alpha: 0.45),
                          width: 1.2,
                        ),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2.2,
                                    color: scheme.primary,
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Text(
                                    progress.stage,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w600,
                                      fontSize: 14,
                                    ),
                                  ),
                                ),
                                if (progress.downloadBytesPerSecond > 0) ...[
                                  buildStatChip(
                                    '下载 ${_formatSpeed(progress.downloadBytesPerSecond)}',
                                    scheme.secondaryContainer,
                                    scheme.onSecondaryContainer,
                                  ),
                                  const SizedBox(width: 6),
                                ],
                                if (progress.transferBytesPerSecond > 0) ...[
                                  buildStatChip(
                                    '传输 ${_formatSpeed(progress.transferBytesPerSecond)}',
                                    scheme.tertiaryContainer,
                                    scheme.onTertiaryContainer,
                                  ),
                                  const SizedBox(width: 8),
                                ],
                                if (progress.total > 0)
                                  Text(
                                    '${progress.completed}/${progress.total} · ${((progress.completed / progress.total).clamp(0.0, 1.0) * 100).round()}%',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                                if (cancelToken != null) ...[
                                  const SizedBox(width: 8),
                                  FilledButton.tonalIcon(
                                    style: FilledButton.styleFrom(
                                      visualDensity: VisualDensity.compact,
                                      backgroundColor: scheme.errorContainer,
                                      foregroundColor:
                                          scheme.onErrorContainer,
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 10),
                                    ),
                                    onPressed: cancelToken.isCancelled
                                        ? null
                                        : widget.appState.cancelActiveSync,
                                    icon: const Icon(Icons.stop_rounded,
                                        size: 16),
                                    label: Text(
                                      cancelToken.isCancelled ? '停止中' : '停止',
                                      style: const TextStyle(fontSize: 12),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                            const SizedBox(height: 10),
                            TweenAnimationBuilder<double>(
                              duration: const Duration(milliseconds: 220),
                              curve: Curves.easeOutCubic,
                              tween: Tween<double>(
                                end: progress.total > 0
                                    ? (progress.completed / progress.total)
                                        .clamp(0.0, 1.0)
                                    : 0.0,
                              ),
                              builder: (context, value, _) {
                                return LinearProgressIndicator(
                                  value: progress.total > 0 ? value : null,
                                  minHeight: 6,
                                  borderRadius: BorderRadius.circular(999),
                                );
                              },
                            ),
                            const SizedBox(height: 8),
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    progress.currentItem.isNotEmpty
                                        ? '当前：${progress.currentItem}${progress.itemProgress != null ? ' (${(progress.itemProgress! * 100).round()}%)' : ''}'
                                        : '准备中…',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: scheme.onSurfaceVariant,
                                      fontSize: 12,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Wrap(
                                  spacing: 6,
                                  children: [
                                    if (progress.copiedCount > 0)
                                      buildStatChip(
                                        '写入 ${progress.copiedCount}',
                                        scheme.primaryContainer,
                                        scheme.onPrimaryContainer,
                                      ),
                                    if (progress.skippedCount > 0)
                                      buildStatChip(
                                        '跳过 ${progress.skippedCount}',
                                        scheme.surfaceContainerHighest,
                                        scheme.onSurfaceVariant,
                                      ),
                                    if (progress.failedCount > 0)
                                      buildStatChip(
                                        '失败 ${progress.failedCount}',
                                        scheme.errorContainer,
                                        scheme.onErrorContainer,
                                      ),
                                  ],
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  )
                : (lastSummary != null)
                    ? Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 16, vertical: 4),
                        child: Card(
                          elevation: 0,
                          color: lastFailed.isNotEmpty
                              ? scheme.errorContainer.withValues(alpha: 0.45)
                              : scheme.secondaryContainer
                                  .withValues(alpha: 0.55),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 14, vertical: 10),
                            child: Row(
                              children: [
                                Icon(
                                  lastFailed.isNotEmpty
                                      ? Icons.warning_amber_rounded
                                      : Icons.check_circle_outline_rounded,
                                  size: 18,
                                  color: lastFailed.isNotEmpty
                                      ? scheme.error
                                      : scheme.primary,
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        lastSummary,
                                        style: const TextStyle(fontSize: 12.5),
                                      ),
                                      if (DeviceSyncService
                                              .summarizeFailureAdvice(
                                                  lastFailed) !=
                                          null) ...[
                                        const SizedBox(height: 3),
                                        Text(
                                          DeviceSyncService
                                              .summarizeFailureAdvice(
                                                  lastFailed)!,
                                          style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w600,
                                            color: scheme.error,
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                                if (lastFailed.isNotEmpty)
                                  TextButton(
                                    onPressed: () =>
                                        _showFailedTracksDialog(lastFailed),
                                    child: const Text('查看明细'),
                                  ),
                                IconButton(
                                  visualDensity: VisualDensity.compact,
                                  onPressed:
                                      widget.appState.clearLastSyncSummary,
                                  icon: const Icon(Icons.close_rounded,
                                      size: 18),
                                  tooltip: '关闭提示',
                                ),
                              ],
                            ),
                          ),
                        ),
                      )
                    : const SizedBox.shrink(),
          ),
          Expanded(
            child: targets.isEmpty
                ? SingleChildScrollView(
                    padding: const EdgeInsets.all(20),
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 480),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.devices_rounded,
                              size: 52,
                              color: scheme.primary,
                            ),
                            const SizedBox(height: 10),
                            Text(
                              '把云端歌单同步到 MP3 / 车载 U 盘',
                              style: Theme.of(context)
                                  .textTheme
                                  .titleMedium
                                  ?.copyWith(fontWeight: FontWeight.bold),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              '歌单有新歌时插上设备点一下同步，自动只补新歌、不重复拷，也不用每次手动整理。',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: scheme.onSurfaceVariant,
                                fontSize: 13,
                              ),
                            ),
                            const SizedBox(height: 16),
                            Card.filled(
                              color: scheme.surfaceContainerLow,
                              child: const Padding(
                                padding: EdgeInsets.all(14),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      '怎么用（3 步）：',
                                      style: TextStyle(
                                          fontWeight: FontWeight.w600),
                                    ),
                                    SizedBox(height: 6),
                                    Text('1. 选一个 MP3 / U 盘文件夹（可建多个文件夹分别绑不同歌单）'),
                                    SizedBox(height: 4),
                                    Text('2. 绑定云端歌单，老设备可选自动转成 MP3 320k / 192k'),
                                    SizedBox(height: 4),
                                    Text('3. 点击「检查差异并同步」，写完自动清理电脑临时文件'),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(height: 18),
                            FilledButton.icon(
                              onPressed: _startAddTargetFlow,
                              icon: const Icon(Icons.add_rounded),
                              label: const Text('添加同步文件夹'),
                            ),
                          ],
                        ),
                      ),
                    ),
                  )
                : LayoutBuilder(
                    builder: (context, constraints) {
                      final isWide =
                          constraints.maxWidth >= 860 && targets.length >= 2;
                      const pad = 16.0;
                      const gap = 12.0;
                      final contentW =
                          (constraints.maxWidth - pad * 2).clamp(240.0, 2000.0);
                      final cardW = isWide
                          ? (contentW - gap) / 2
                          : contentW.clamp(240.0, 760.0);
                      return Align(
                        alignment: Alignment.topLeft,
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.fromLTRB(pad, 8, pad, 88),
                          child: SizedBox(
                            width: contentW,
                            child: Wrap(
                              alignment: WrapAlignment.start,
                              spacing: gap,
                              runSpacing: gap,
                              children: [
                                for (final target in targets)
                                  SizedBox(
                                    width: cardW,
                                    child: Card(
                                      elevation: 0,
                                      margin: EdgeInsets.zero,
                                      color: scheme.surfaceContainerLow,
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(16),
                                        side: BorderSide(
                                          color: syncingTargetId == target.id
                                              ? scheme.primary
                                              : scheme.outlineVariant
                                                  .withValues(alpha: 0.65),
                                          width: syncingTargetId == target.id
                                              ? 1.5
                                              : 1,
                                        ),
                                      ),
                                      child: Padding(
                                        padding: const EdgeInsets.all(16),
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Row(
                                              children: [
                                                Container(
                                                  width: 36,
                                                  height: 36,
                                                  decoration: BoxDecoration(
                                                    color: scheme
                                                        .primaryContainer
                                                        .withValues(alpha: 0.7),
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                            10),
                                                  ),
                                                  child: Icon(
                                                    Icons.folder_rounded,
                                                    color: scheme.primary,
                                                    size: 20,
                                                  ),
                                                ),
                                                const SizedBox(width: 10),
                                                Expanded(
                                                  child: Text(
                                                    target.name,
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: Theme.of(context)
                                                        .textTheme
                                                        .titleMedium
                                                        ?.copyWith(
                                                          fontWeight:
                                                              FontWeight.bold,
                                                        ),
                                                  ),
                                                ),
                                                if (syncingTargetId ==
                                                    target.id) ...[
                                                  buildStatChip(
                                                    '同步中',
                                                    scheme.primaryContainer,
                                                    scheme.onPrimaryContainer,
                                                  ),
                                                  const SizedBox(width: 4),
                                                ],
                                                IconButton(
                                                  onPressed: syncingTargetId ==
                                                          target.id
                                                      ? null
                                                      : () => _openTargetEditor(
                                                          target),
                                                  icon: const Icon(
                                                      Icons.edit_outlined),
                                                  tooltip: '编辑',
                                                ),
                                                IconButton(
                                                  onPressed: syncingTargetId ==
                                                          target.id
                                                      ? null
                                                      : () => widget.appState
                                                          .removeTarget(
                                                              target.id),
                                                  icon: const Icon(
                                                      Icons.delete_outline),
                                                  tooltip: '删除',
                                                ),
                                              ],
                                            ),
                                            const SizedBox(height: 8),
                                            buildInfoRow(
                                              Icons.folder_outlined,
                                              target.targetPath,
                                            ),
                                            buildInfoRow(
                                              Icons.graphic_eq_rounded,
                                              target.format.label,
                                            ),
                                            buildInfoRow(
                                              Icons.library_music_outlined,
                                              target.boundPlaylists.isEmpty
                                                  ? '未绑定歌单'
                                                  : target.boundPlaylists
                                                      .map((p) => p.title)
                                                      .join('、'),
                                              maxLines: 2,
                                            ),
                                            buildInfoRow(
                                              Icons.history_rounded,
                                              '最近同步：${_formatLastSynced(target.lastSyncedAt)}',
                                            ),
                                            const SizedBox(height: 14),
                                            Row(
                                              mainAxisAlignment:
                                                  MainAxisAlignment.end,
                                              children: [
                                                OutlinedButton.icon(
                                                  onPressed:
                                                      syncingTargetId != null
                                                          ? null
                                                          : () =>
                                                              _pickAndSaveTargetFolder(
                                                                  target),
                                                  icon: const Icon(
                                                    Icons.folder_open_rounded,
                                                    size: 18,
                                                  ),
                                                  label: const Text('更换目录'),
                                                ),
                                                const SizedBox(width: 8),
                                                FilledButton.icon(
                                                  onPressed:
                                                      syncingTargetId != null
                                                          ? null
                                                          : () => _startSync(
                                                              target),
                                                  icon: syncingTargetId ==
                                                          target.id
                                                      ? const SizedBox(
                                                          width: 16,
                                                          height: 16,
                                                          child:
                                                              CircularProgressIndicator(
                                                            strokeWidth: 2,
                                                          ),
                                                        )
                                                      : const Icon(
                                                          Icons.sync_rounded,
                                                          size: 18,
                                                        ),
                                                  label: Text(
                                                    syncingTargetId == target.id
                                                        ? '同步中…'
                                                        : '检查差异并同步',
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
      floatingActionButton: targets.isNotEmpty
          ? FloatingActionButton.extended(
              onPressed: _startAddTargetFlow,
              icon: const Icon(Icons.add_rounded),
              label: const Text('添加文件夹'),
            )
          : null,
    );
  }
}
