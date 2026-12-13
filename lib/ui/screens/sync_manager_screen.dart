import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../app/app_state.dart';
import '../../core/models/audio_quality.dart';
import '../../core/models/playlist.dart';
import '../../core/models/sync_target.dart';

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
    var keepLocalCache = existing?.keepLocalCache ?? false;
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
                        title: const Text('清理歌单中已移出的歌曲'),
                        subtitle: const Text('仅清理本同步清单记录的文件'),
                        value: deleteOrphaned,
                        onChanged: (v) => setModalState(() => deleteOrphaned = v),
                      ),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('在本地仓库保留母版缓存'),
                        subtitle: const Text('关闭则下载并写入目标目录后立即删除本地临时文件'),
                        value: keepLocalCache,
                        onChanged: (v) => setModalState(() => keepLocalCache = v),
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
                      keepLocalCache: keepLocalCache,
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
                  ? const Center(child: Text('请先在“平台账号”中登录至少一个音乐平台'))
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
                Text('歌单已移出待清理：${plan.orphanedTracks.length} 首'),
              Text(
                target.keepLocalCache
                    ? '本地缓存：保留在母版仓库'
                    : '本地缓存：直写后立即删除临时文件',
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
                            '每个文件夹对应绑定云端歌单，通过目录内清单增量对比，默认不占本地空间',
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
                    if (targets.length > 1) ...[
                      const SizedBox(width: 8),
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
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.devices_rounded, size: 56, color: scheme.outline),
                        const SizedBox(height: 10),
                        Text(
                          '还没有配置同步文件夹',
                          style: TextStyle(color: scheme.onSurfaceVariant),
                        ),
                        const SizedBox(height: 12),
                        FilledButton.icon(
                          onPressed: () => _openTargetEditor(),
                          icon: const Icon(Icons.add_rounded),
                          label: const Text('添加同步文件夹'),
                        ),
                      ],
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
                                '格式：${target.format.label} · ${target.keepLocalCache ? '保留本地缓存' : '无本地缓存'} · 歌单：${target.boundPlaylists.isEmpty ? '未绑定' : target.boundPlaylists.map((p) => p.title).join('、')}',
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
