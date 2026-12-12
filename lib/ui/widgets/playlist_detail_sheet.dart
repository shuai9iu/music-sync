import 'package:flutter/material.dart';

import '../../app/app_state.dart';
import '../../core/models/playlist.dart';
import 'track_tile.dart';

class PlaylistDetailSheet extends StatefulWidget {
  const PlaylistDetailSheet({
    super.key,
    required this.appState,
    required this.detail,
  });

  final AppState appState;
  final PlaylistDetail detail;

  @override
  State<PlaylistDetailSheet> createState() => _PlaylistDetailSheetState();
}

class _PlaylistDetailSheetState extends State<PlaylistDetailSheet> {
  final Set<String> _selectedIds = {};
  bool _selectionMode = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tracks = widget.detail.tracks;
    final summary = widget.detail.summary;

    return DraggableScrollableSheet(
      initialChildSize: 0.85,
      minChildSize: 0.5,
      maxChildSize: 0.96,
      expand: false,
      builder: (context, scrollController) {
        return Column(
          children: [
            const SizedBox(height: 8),
            Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: scheme.outlineVariant,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 16, 10),
              child: Row(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: summary.coverUrl != null && summary.coverUrl!.isNotEmpty
                        ? Image.network(
                            summary.coverUrl!,
                            width: 60,
                            height: 60,
                            fit: BoxFit.cover,
                            errorBuilder: (_, __, ___) => _coverFallback(scheme),
                          )
                        : _coverFallback(scheme),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          summary.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.bold,
                              ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '${tracks.length} 首曲目'
                          '${summary.creatorName.isNotEmpty ? ' · ${summary.creatorName}' : ''}',
                          style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    onPressed: () {
                      setState(() {
                        _selectionMode = !_selectionMode;
                        if (!_selectionMode) _selectedIds.clear();
                      });
                    },
                    icon: Icon(
                      _selectionMode ? Icons.checklist_rtl : Icons.checklist_rounded,
                    ),
                    tooltip: _selectionMode ? '退出多选' : '多选歌曲',
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Row(
                children: [
                  FilledButton.icon(
                    onPressed: tracks.isEmpty
                        ? null
                        : () {
                            final chosen = _selectionMode && _selectedIds.isNotEmpty
                                ? tracks
                                    .where((t) => _selectedIds.contains(t.uniqueKey))
                                    .toList()
                                : tracks;
                            widget.appState.downloadPlaylistTracks(
                              chosen,
                              playlistTitle: summary.title,
                            );
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text('已添加 ${chosen.length} 首歌曲到下载队列'),
                              ),
                            );
                            Navigator.of(context).pop();
                          },
                    icon: const Icon(Icons.download_for_offline_rounded),
                    label: Text(
                      _selectionMode && _selectedIds.isNotEmpty
                          ? '下载选中 (${_selectedIds.length})'
                          : '全部下载 (${tracks.length})',
                    ),
                  ),
                  if (_selectionMode) ...[
                    const SizedBox(width: 8),
                    TextButton(
                      onPressed: () {
                        setState(() {
                          if (_selectedIds.length == tracks.length) {
                            _selectedIds.clear();
                          } else {
                            _selectedIds.addAll(tracks.map((t) => t.uniqueKey));
                          }
                        });
                      },
                      child: Text(
                        _selectedIds.length == tracks.length ? '取消全选' : '全选',
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const Divider(height: 12),
            Expanded(
              child: ListView.builder(
                controller: scrollController,
                itemCount: tracks.length,
                itemBuilder: (context, index) {
                  final track = tracks[index];
                  final isSelected = _selectedIds.contains(track.uniqueKey);
                  return TrackTile(
                    track: track,
                    selected: _selectionMode ? isSelected : null,
                    onSelectChanged: _selectionMode
                        ? (v) {
                            setState(() {
                              if (v == true) {
                                _selectedIds.add(track.uniqueKey);
                              } else {
                                _selectedIds.remove(track.uniqueKey);
                              }
                            });
                          }
                        : null,
                    onDownload: () {
                      widget.appState.downloadTrack(
                        track,
                        subfolder: summary.title,
                      );
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text('已加入队列：${track.title}')),
                      );
                    },
                  );
                },
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _coverFallback(ColorScheme scheme) {
    return Container(
      width: 60,
      height: 60,
      color: scheme.surfaceContainerHighest,
      child: Icon(Icons.queue_music_rounded, color: scheme.onSurfaceVariant),
    );
  }
}
