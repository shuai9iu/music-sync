import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../app/app_state.dart';
import '../../core/models/audio_quality.dart';
import '../../core/models/playlist.dart';
import '../../core/models/sync_target.dart';
import '../../core/services/platform_storage_service.dart';

class SyncManagerScreen extends StatefulWidget {
  const SyncManagerScreen({super.key, required this.appState});

  final AppState appState;

  @override
  State<SyncManagerScreen> createState() => _SyncManagerScreenState();
}

class _SyncManagerScreenState extends State<SyncManagerScreen> {
  String? _syncingTargetId;
  SyncProgress? _progress;

  Future<void> _openTargetEditor([SyncTarget? existing]) async {
    final nameCtrl = TextEditingController(text: existing?.name ?? '');
    final pathCtrl = TextEditingController(text: existing?.targetPath ?? '');
    var format = existing?.format ?? DeviceTranscodeFormat.mp3_192;
    var deleteOrphaned = existing?.deleteOrphanedOnDevice ?? false;
    final bound = List<PlaylistSummary>.from(existing?.boundPlaylists ?? const []);

    final saved = await showDialog<SyncTarget>(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setModalState) {
            return AlertDialog(
              title: Text(existing == null ? '添加同步文件夹' : '编辑同步文件夹'),
              content: SizedBox(
                width: 440,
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
                                setModalState(() {
                                  pathCtrl.text = picked;
                                  if (nameCtrl.text.trim().isEmpty) {
                                    final parts = picked.split(RegExp(r'[/\\]')).where((e) => e.isNotEmpty).toList();
                                    if (parts.isNotEmpty) nameCtrl.text = parts.last;
                                  }
                                });
                              }
                            },
                            icon: const Icon(Icons.folder_open_rounded),
                            tooltip: '浏览文件夹',
                          ),
                          if (!kIsWeb && Platform.isAndroid) ...[
                            const SizedBox(width: 6),
                            IconButton.filledTonal(
                              onPressed: () async {
                                final uri =
                                    await PlatformStorageService.pickSafDirectory();
                                if (uri != null && uri.isNotEmpty) {
                                  final display =
                                      await PlatformStorageService.safDisplayName(uri);
                                  setModalState(() {
                                    pathCtrl.text = uri;
                                    if (nameCtrl.text.trim().isEmpty &&
                                        display != null &&
                                        display.isNotEmpty) {
                                      nameCtrl.text = display;
                                    }
                                  });
                                }
                              },
                              icon: const Icon(Icons.sd_card_rounded),
                              tooltip: 'SAF 授权外接存储 / 内存卡 / MP3',
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 12),
                      DropdownButtonFormField<DeviceTranscodeFormat>(
                        initialValue: format,
                        decoration: const InputDecoration(labelText: '输出格式 / 码率'),
                        items: DeviceTranscodeFormat.values
                            .map((f) => DropdownMenuItem(value: f, child: Text(f.label)))
                            .toList(),
                        onChanged: (v) {
                          if (v != null) setModalState(() => format = v);
                        },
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
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(ctx).pop(),
                  child: const Text('取消'),
                ),
                FilledButton(
                  onPressed: () {
                    final path = pathCtrl.text.trim();
                    if (path.isEmpty) return;
                    var name = nameCtrl.text.trim();
                    if (name.isEmpty) {
                      if (bound.isNotEmpty) {
                        name = bound.first.title;
                      } else {
                        final parts = path.split(RegExp(r'[/\\]')).where((e) => e.isNotEmpty).toList();
                        name = parts.isNotEmpty ? parts.last : '同步文件夹';
                      }
                    }
                    Navigator.of(ctx).pop(SyncTarget(
                      id: existing?.id ??
                          DateTime.now().microsecondsSinceEpoch.toString(),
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
    final loaded = <PlaylistSummary>[];
    for (final adapter in widget.appState.registry.all) {
      if (adapter.isLoggedIn && adapter.capabilities.supportsUserPlaylists) {
        try {
          loaded.addAll(await adapter.getUserPlaylists());
        } catch (_) {}
      }
    }
    if (!context.mounted) return null;

    final selectedKeys = current.map((e) => e.uniqueKey).toSet();
    final mapByKey = <String, PlaylistSummary>{
      for (final p in current) p.uniqueKey: p,
      for (final p in loaded) p.uniqueKey: p,
    };

    return showDialog<List<PlaylistSummary>>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) {
          final items = mapByKey.values.toList();
          return AlertDialog(
            title: const Text('选择要同步的歌单'),
            content: SizedBox(
              width: 400,
              height: 340,
              child: items.isEmpty
                  ? const Center(child: Text('请先在“设置 → 平台账号”或“发现下载”中登录至少一个音乐平台'))
                  : ListView.builder(
                      itemCount: items.length,
                      itemBuilder: (_, idx) {
                        final pl = items[idx];
                        final checked = selectedKeys.contains(pl.uniqueKey);
                        final adapter = widget.appState.registry.byId(pl.platformId);
                        return CheckboxListTile(
                          value: checked,
                          title: Text(pl.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                          subtitle: Text(
                            '${adapter?.shortName ?? pl.platformId} · ${pl.trackCount} 首',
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
                        );
                      },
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
                    selectedKeys.map((k) => mapByKey[k]).whereType<PlaylistSummary>().toList(),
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
    final targets = List<SyncTarget>.from(widget.appState.targets);
    if (targets.isEmpty) return;
    var totalCopied = 0;
    var totalSkipped = 0;
    var totalFailed = 0;
    final repoRoot = widget.appState.settings.repositoryDirectory;
    try {
      for (final target in targets) {
        if (!mounted) return;
        setState(() {
          _syncingTargetId = target.id;
          _progress = SyncProgress(
            stage: '正在检查「${target.name}」…',
            completed: 0,
            total: 1,
          );
        });
        final plan = await widget.appState.syncService.buildPlan(
          repoRoot: repoRoot,
          target: target,
        );
        final res = await widget.appState.syncService.executeSync(
          repoRoot: repoRoot,
          plan: plan,
          masterQuality: widget.appState.settings.preferredQuality,
          keepLocalCache: widget.appState.settings.keepSyncLocalCache,
          onProgress: (p) {
            if (mounted) setState(() => _progress = p);
          },
        );
        totalCopied += res.copiedCount;
        totalSkipped += res.skippedCount;
        totalFailed += res.failedCount;
        await widget.appState.addOrUpdateTarget(
          target.copyWith(lastSyncedAt: DateTime.now()),
        );
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '全部同步完成：传输 $totalCopied 首，跳过 $totalSkipped 首，失败 $totalFailed 首',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('批量同步中断：$e')),
      );
    } finally {
      if (mounted) {
        setState(() {
          _syncingTargetId = null;
          _progress = null;
        });
      }
    }
  }

  Future<void> _showGuideDialog() async {
    final scheme = Theme.of(context).colorScheme;
    await showDialog<void>(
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
                const Text('3. 一键同步：软件会在目标文件夹里维护一份清单，只补齐新增歌曲；若开启「自动删除歌单里已移除的歌」，还会顺便清理移出的歌（不会动你手动放的文件）。'),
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

  Future<void> _startSync(SyncTarget target) async {
    setState(() {
      _syncingTargetId = target.id;
      _progress = const SyncProgress(stage: '正在分析云端与设备差异…', completed: 0, total: 1);
    });
    try {
      final repoRoot = widget.appState.settings.repositoryDirectory;
      final plan = await widget.appState.syncService.buildPlan(
        repoRoot: repoRoot,
        target: target,
      );
      if (!mounted) return;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('同步确认 · ${target.name}'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('歌单去重曲目：${plan.uniqueTracks.length} 首'),
              Text('需下载并同步：${plan.needTransferCount} 首'),
              Text('文件夹内已有（跳过）：${plan.alreadySyncedCount} 首'),
              if (target.deleteOrphanedOnDevice && plan.orphanedTracks.isNotEmpty)
                Text('歌单已移出待删除：${plan.orphanedTracks.length} 首'),
              Text(
                widget.appState.settings.keepSyncLocalCache
                    ? '同步模式：保留电脑本地缓存'
                    : '同步模式：省空间直写（写完自动清理临时文件）',
              ),
            ],
          ),
          actions: [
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
        if (mounted) setState(() => _syncingTargetId = null);
        return;
      }

      final result = await widget.appState.syncService.executeSync(
        repoRoot: repoRoot,
        plan: plan,
        masterQuality: widget.appState.settings.preferredQuality,
        keepLocalCache: widget.appState.settings.keepSyncLocalCache,
        onProgress: (p) {
          if (mounted) setState(() => _progress = p);
        },
      );
      await widget.appState.addOrUpdateTarget(
        target.copyWith(lastSyncedAt: DateTime.now()),
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '同步完成：传输 ${result.copiedCount} 首，跳过 ${result.skippedCount} 首，失败 ${result.failedCount} 首',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('同步失败：$e')),
      );
    } finally {
      if (mounted) {
        setState(() {
          _syncingTargetId = null;
          _progress = null;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final targets = widget.appState.targets;
    final scheme = Theme.of(context).colorScheme;

    return Scaffold(
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Card(
              color: scheme.primaryContainer.withValues(alpha: 0.45),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Row(
                  children: [
                    Icon(Icons.sd_storage_rounded, color: scheme.primary),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            '随身听 / 文件夹增量同步',
                            style: TextStyle(fontWeight: FontWeight.bold),
                          ),
                          Text(
                            '每个文件夹对应绑定歌单，按目录内清单比对增量更新（当前：${widget.appState.settings.keepSyncLocalCache ? '本地缓存复用模式' : '省空间直写模式'}，可在设置中切换）',
                            maxLines: 2,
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
                        onPressed: _syncingTargetId != null ? null : _syncAllTargets,
                        icon: const Icon(Icons.sync_rounded, size: 18),
                        label: const Text('一键全部同步'),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
          if (_syncingTargetId != null && _progress != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _progress!.stage,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 6),
                      LinearProgressIndicator(
                        value: _progress!.total > 0
                            ? _progress!.completed / _progress!.total
                            : null,
                      ),
                      if (_progress!.currentItem.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(
                          '${_progress!.currentItem} (${_progress!.completed}/${_progress!.total})',
                          style: TextStyle(
                            color: scheme.onSurfaceVariant,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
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
                              onPressed: () => _openTargetEditor(),
                              icon: const Icon(Icons.add_rounded),
                              label: const Text('添加同步文件夹'),
                            ),
                          ],
                        ),
                      ),
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.all(12),
                    itemCount: targets.length,
                    itemBuilder: (context, index) {
                      final target = targets[index];
                      final isSyncing = _syncingTargetId == target.id;
                      return Card(
                        margin: const EdgeInsets.only(bottom: 10),
                        child: Padding(
                          padding: const EdgeInsets.all(14),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Icon(Icons.folder_rounded, color: scheme.primary),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Text(
                                      target.name,
                                      style: Theme.of(context)
                                          .textTheme
                                          .titleMedium
                                          ?.copyWith(fontWeight: FontWeight.bold),
                                    ),
                                  ),
                                  IconButton(
                                    onPressed: isSyncing
                                        ? null
                                        : () => _openTargetEditor(target),
                                    icon: const Icon(Icons.edit_outlined),
                                    tooltip: '编辑',
                                  ),
                                  IconButton(
                                    onPressed: isSyncing
                                        ? null
                                        : () => widget.appState.removeTarget(target.id),
                                    icon: const Icon(Icons.delete_outline),
                                    tooltip: '删除',
                                  ),
                                ],
                              ),
                              const SizedBox(height: 4),
                              Text(
                                '目录：${target.targetPath}',
                                style: TextStyle(
                                  color: scheme.onSurfaceVariant,
                                  fontSize: 12.5,
                                ),
                              ),
                              Text(
                                '格式：${target.format.label} · 歌单：${target.boundPlaylists.isEmpty ? '未绑定' : target.boundPlaylists.map((p) => p.title).join('、')}',
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: scheme.onSurfaceVariant,
                                  fontSize: 12.5,
                                ),
                              ),
                              const SizedBox(height: 10),
                              Align(
                                alignment: Alignment.centerRight,
                                child: FilledButton.icon(
                                  onPressed: _syncingTargetId != null
                                      ? null
                                      : () => _startSync(target),
                                  icon: const Icon(Icons.sync_rounded),
                                  label: const Text('检查差异并同步'),
                                ),
                              ),
                            ],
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
              onPressed: () => _openTargetEditor(),
              icon: const Icon(Icons.add_rounded),
              label: const Text('添加文件夹'),
            )
          : null,
    );
  }
}
