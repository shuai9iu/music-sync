import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../../app/app_state.dart';
import '../../core/models/audio_quality.dart';
import '../../core/models/track.dart';
import '../../core/utils/file_utils.dart';
import 'android_directory_browser.dart';

class DownloadConfirmResult {
  const DownloadConfirmResult({
    required this.quality,
    required this.targetDirectory,
    this.allowSourceFallback = true,
  });

  final AudioQuality quality;
  final String targetDirectory;
  final bool allowSourceFallback;
}

Future<DownloadConfirmResult?> showDownloadConfirmSheet(
  BuildContext context, {
  required AppState appState,
  required List<Track> tracks,
  String? playlistTitle,
  String? sourcePlatformName,
}) {
  return showModalBottomSheet<DownloadConfirmResult>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (ctx) => _DownloadConfirmSheet(
      appState: appState,
      tracks: tracks,
      playlistTitle: playlistTitle,
      sourcePlatformName: sourcePlatformName,
    ),
  );
}

class _DownloadConfirmSheet extends StatefulWidget {
  const _DownloadConfirmSheet({
    required this.appState,
    required this.tracks,
    this.playlistTitle,
    this.sourcePlatformName,
  });

  final AppState appState;
  final List<Track> tracks;
  final String? playlistTitle;
  final String? sourcePlatformName;

  @override
  State<_DownloadConfirmSheet> createState() => _DownloadConfirmSheetState();
}

enum _ExpandedOption { none, quality, directory }

class _DownloadConfirmSheetState extends State<_DownloadConfirmSheet> {
  late AudioQuality _quality;
  late bool _createSubfolder;
  String? _customBaseDir;
  bool _allowOtherSources = false;
  _ExpandedOption _expanded = _ExpandedOption.none;

  @override
  void initState() {
    super.initState();
    final settings = widget.appState.settings;
    _quality = settings.preferredQuality;
    _createSubfolder = settings.autoCreatePlaylistSubfolder;
  }

  String get _baseDir =>
      _customBaseDir ?? widget.appState.settings.downloadDirectory;

  String get _effectiveDir {
    final title = widget.playlistTitle;
    if (_createSubfolder && title != null && title.isNotEmpty) {
      return p.join(_baseDir, safeFileName(title));
    }
    return _baseDir;
  }

  String _shortDirLabel(String dir) {
    final base = p.basename(dir);
    if (base.isEmpty) return dir;
    final parent = p.basename(p.dirname(dir));
    if (parent.isNotEmpty && parent != '.' && parent != '/') {
      return '.../$parent/$base';
    }
    return base;
  }

  Future<void> _pickCustomDirectory() async {
    String? picked;
    if (!kIsWeb && Platform.isAndroid) {
      picked = await showDialog<String>(
        context: context,
        builder: (_) => AndroidDirectoryBrowserDialog(initialPath: _baseDir),
      );
    } else {
      picked = await FilePicker.getDirectoryPath(
        dialogTitle: '选择本次下载目录',
        initialDirectory: _baseDir,
      );
    }
    if (picked == null || picked.trim().isEmpty || !mounted) return;
    setState(() {
      _customBaseDir = picked!.trim();
    });
  }

  void _toggleExpanded(_ExpandedOption option) {
    setState(() {
      _expanded = _expanded == option ? _ExpandedOption.none : option;
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final singleTrackMode =
        widget.tracks.length == 1 && widget.playlistTitle == null;
    final hasPlaylist =
        widget.playlistTitle != null && widget.playlistTitle!.isNotEmpty;
    final source = widget.sourcePlatformName;
    final canAllowOtherSources =
        widget.appState.settings.autoReplaceAudioSource;
    final isModified =
        _quality != widget.appState.settings.preferredQuality ||
        _allowOtherSources ||
        _customBaseDir != null ||
        _createSubfolder !=
            widget.appState.settings.autoCreatePlaylistSubfolder;

    return DraggableScrollableSheet(
      initialChildSize: source != null
          ? 0.54
          : singleTrackMode
          ? 0.44
          : 0.62,
      minChildSize: 0.35,
      maxChildSize: 0.9,
      expand: false,
      builder: (ctx, sc) {
        return Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: scheme.outlineVariant,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      singleTrackMode
                          ? '确认下载歌曲'
                          : '确认下载已选歌曲 (${widget.tracks.length} 首)',
                      style: Theme.of(ctx).textTheme.titleMedium
                          ?.copyWith(fontWeight: FontWeight.bold),
                    ),
                  ),
                  if (isModified)
                    TextButton(
                      onPressed: () {
                        final s = widget.appState.settings;
                        setState(() {
                          _quality = s.preferredQuality;
                          _customBaseDir = null;
                          _createSubfolder = s.autoCreatePlaylistSubfolder;
                          _allowOtherSources = false;
                        });
                      },
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                      ),
                      child: const Text('恢复默认'),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  FilterChip(
                    selected: _expanded == _ExpandedOption.quality,
                    showCheckmark: false,
                    avatar: const Icon(Icons.high_quality_rounded, size: 16),
                    label: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text('音质：${_quality.label}'),
                        const SizedBox(width: 2),
                        Icon(
                          _expanded == _ExpandedOption.quality
                              ? Icons.expand_less_rounded
                              : Icons.expand_more_rounded,
                          size: 16,
                        ),
                      ],
                    ),
                    onSelected: (_) => _toggleExpanded(_ExpandedOption.quality),
                    visualDensity: VisualDensity.compact,
                  ),
                  FilterChip(
                    selected: _expanded == _ExpandedOption.directory,
                    showCheckmark: false,
                    avatar: const Icon(Icons.folder_outlined, size: 16),
                    label: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 190),
                          child: Text(
                            '目录：${_shortDirLabel(_effectiveDir)}',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: 2),
                        Icon(
                          _expanded == _ExpandedOption.directory
                              ? Icons.expand_less_rounded
                              : Icons.expand_more_rounded,
                          size: 16,
                        ),
                      ],
                    ),
                    onSelected: (_) =>
                        _toggleExpanded(_ExpandedOption.directory),
                    visualDensity: VisualDensity.compact,
                  ),
                ],
              ),
              AnimatedSize(
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeOutCubic,
                child: _expanded == _ExpandedOption.none
                    ? const SizedBox.shrink()
                    : Container(
                        margin: const EdgeInsets.only(top: 10),
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: scheme.surfaceContainerHighest.withValues(
                            alpha: 0.55,
                          ),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: _expanded == _ExpandedOption.quality
                            ? Wrap(
                                spacing: 8,
                                runSpacing: 8,
                                children: AudioQuality.values.map((q) {
                                  return ChoiceChip(
                                    label: Text(q.label),
                                    selected: _quality == q,
                                    onSelected: (_) {
                                      setState(() {
                                        _quality = q;
                                        _expanded = _ExpandedOption.none;
                                      });
                                    },
                                  );
                                }).toList(),
                              )
                            : Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    _effectiveDir,
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: scheme.onSurfaceVariant,
                                    ),
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  const SizedBox(height: 8),
                                  Row(
                                    children: [
                                      FilledButton.tonalIcon(
                                        onPressed: _pickCustomDirectory,
                                        icon: const Icon(
                                          Icons.folder_open_rounded,
                                          size: 18,
                                        ),
                                        label: const Text('选择其他目录'),
                                      ),
                                      if (_customBaseDir != null) ...[
                                        const SizedBox(width: 8),
                                        TextButton(
                                          onPressed: () => setState(() {
                                            _customBaseDir = null;
                                          }),
                                          child: const Text('用默认目录'),
                                        ),
                                      ],
                                    ],
                                  ),
                                  if (hasPlaylist) ...[
                                    const SizedBox(height: 4),
                                    SwitchListTile.adaptive(
                                      dense: true,
                                      contentPadding: EdgeInsets.zero,
                                      title: Text(
                                        '按歌单名建子文件夹 (${safeFileName(widget.playlistTitle!)})',
                                        style: const TextStyle(fontSize: 13),
                                      ),
                                      value: _createSubfolder,
                                      onChanged: (v) =>
                                          setState(() => _createSubfolder = v),
                                    ),
                                  ],
                                ],
                              ),
                      ),
              ),
              const Divider(height: 20),
              Expanded(
                child: ListView.builder(
                  controller: sc,
                  itemCount: widget.tracks.length + (source == null ? 0 : 1),
                  itemBuilder: (_, idx) {
                    if (source != null && idx == 0) {
                      if (!canAllowOtherSources) {
                        return ListTile(
                          dense: true,
                          leading: const Icon(Icons.lock_outline_rounded),
                          title: Text('只从$source下载'),
                        );
                      }
                      return SwitchListTile(
                        dense: true,
                        secondary: const Icon(Icons.swap_horiz_rounded),
                        title: const Text('允许换音源'),
                        subtitle: Text(
                          _allowOtherSources
                              ? '$source无法下载时，继续尝试备用平台'
                              : '只从$source下载',
                        ),
                        value: _allowOtherSources,
                        onChanged: (value) =>
                            setState(() => _allowOtherSources = value),
                      );
                    }
                    final trackIndex = source == null ? idx : idx - 1;
                    final t = widget.tracks[trackIndex];
                    return ListTile(
                      dense: true,
                      leading: Text(
                        '${trackIndex + 1}',
                        style: TextStyle(color: scheme.onSurfaceVariant),
                      ),
                      title: Text(
                        t.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        t.artistDisplay,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: t.maxQualityHint != null
                          ? Text(
                              t.maxQualityHint!,
                              style: TextStyle(
                                color: scheme.primary,
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                              ),
                            )
                          : null,
                    );
                  },
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => Navigator.of(ctx).pop(null),
                      child: const Text('取消'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: () => Navigator.of(ctx).pop(
                        DownloadConfirmResult(
                          quality: _quality,
                          targetDirectory: _effectiveDir,
                          allowSourceFallback:
                              source == null ||
                              (canAllowOtherSources && _allowOtherSources),
                        ),
                      ),
                      icon: const Icon(Icons.download_rounded),
                      label: const Text('开始下载'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}
