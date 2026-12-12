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
    final bound = List<PlaylistSummary>.from(existing?.boundPlaylists ?? const []);

    final saved = await showDialog<SyncTarget>(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setModalState) {
            return AlertDialog(
              title: Text(existing == null ? '添加随身听 / 目标文件夹' : '编辑设备配置'),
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
                          labelText: '设备名称',
                          hintText: '例如：索尼 Walkman / 车载 U 盘',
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
                                hintText: '/run/media/... 或手机音乐目录',
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          IconButton.filledTonal(
                            onPressed: () async {
                              final picked = await FilePicker.getDirectoryPath(
                                dialogTitle: '选择随身听或目标音乐文件夹',
                              );
                              if (picked != null) {
                                setModalState(() => pathCtrl.text = picked);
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
                        decoration: const InputDecoration(labelText: '设备输出格式 / 码率'),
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
                        title: const Text('同步时清理已取消绑定的歌单目录'),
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
                    final name = nameCtrl.text.trim();
                    final path = pathCtrl.text.trim();
                    if (name.isEmpty || path.isEmpty) return;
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
              Text('仓库缺少待拉取：${plan.missingInRepoCount} 首'),
              Text('设备需新增/更新：${plan.needTransferCount} 首'),
              Text('设备已同步跳过：${plan.alreadySyncedCount} 首'),
              if (plan.obsoleteFolders.isNotEmpty)
                Text('未绑定旧目录：${plan.obsoleteFolders.join(', ')}'),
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
                            '随身听 / MP3 文件夹增量同步管理器',
                            style: TextStyle(fontWeight: FontWeight.bold),
                          ),
                          Text(
                            '母版仓库：${widget.appState.settings.repositoryDirectory}',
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
                          '还没有配置随身听或目标文件夹',
                          style: TextStyle(color: scheme.onSurfaceVariant),
                        ),
                        const SizedBox(height: 12),
                        FilledButton.icon(
                          onPressed: () => _openTargetEditor(),
                          icon: const Icon(Icons.add_rounded),
                          label: const Text('添加第一台设备'),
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
                                  Icon(Icons.headphones_rounded, color: scheme.primary),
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
                                '格式：${target.format.label} · 已绑定 ${target.boundPlaylists.length} 个歌单',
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
              label: const Text('添加设备'),
            )
          : null,
    );
  }
}
