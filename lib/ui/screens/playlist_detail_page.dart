import 'package:flutter/material.dart';
import 'package:m3e_collection/m3e_collection.dart';

import '../../app/app_state.dart';
import '../../core/models/playlist.dart';
import '../../core/models/track.dart';
import '../../core/platform/music_platform.dart';
import '../widgets/cached_cover_image.dart';
import '../widgets/md3_polygon_refresh.dart';
import '../widgets/track_tile.dart';
import 'player_page.dart';

class PlaylistDetailPage extends StatefulWidget {
  const PlaylistDetailPage({
    super.key,
    required this.appState,
    required this.adapter,
    this.initialSummary,
    this.playlistId,
    this.preloadedDetail,
  });

  final AppState appState;
  final MusicPlatformAdapter adapter;
  final PlaylistSummary? initialSummary;
  final String? playlistId;
  final PlaylistDetail? preloadedDetail;

  @override
  State<PlaylistDetailPage> createState() => _PlaylistDetailPageState();
}

class _PlaylistDetailPageState extends State<PlaylistDetailPage> {
  final List<Track> _tracks = [];
  final Set<String> _selectedIds = {};

  PlaylistSummary? _summary;
  int _page = 1;
  String? _cursor;
  bool _hasMore = true;
  bool _loading = false;
  bool _selectionMode = false;
  bool _disposed = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _summary = widget.preloadedDetail?.summary ?? widget.initialSummary;
    if (widget.preloadedDetail != null) {
      _tracks.addAll(widget.preloadedDetail!.tracks);
      _hasMore = false;
    } else {
      _loadAllInBackground();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  Future<void> _loadAllInBackground() async {
    final pid = widget.playlistId ?? _summary?.playlistId;
    if (pid == null) return;
    while (_hasMore && !_disposed && mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
      try {
        final result = await widget.adapter.getPlaylistPage(
          pid,
          page: _page,
          pageSize: 50,
          cursor: _cursor,
        );
        if (_disposed || !mounted) return;
        setState(() {
          _summary = result.summary;
          _tracks.addAll(result.tracks);
          _hasMore = result.hasMore;
          _cursor = result.nextCursor;
          _page++;
          _loading = false;
        });
      } catch (e) {
        if (_disposed || !mounted) return;
        setState(() {
          _error = e.toString();
          _loading = false;
          _hasMore = false;
        });
        break;
      }
    }
  }

  void _playTrack(Track track) {
    widget.appState.playerService.playTrack(track, queue: _tracks);
    Navigator.of(context, rootNavigator: true).push(
      MaterialPageRoute<void>(
        builder: (_) => PlayerPage(appState: widget.appState),
      ),
    );
  }

  Future<void> _refreshPlaylist() async {
    _tracks.clear();
    _page = 1;
    _cursor = null;
    _hasMore = true;
    await _loadAllInBackground();
  }

  void _enterSelectionMode(Track initialTrack) {
    setState(() {
      _selectionMode = true;
      _selectedIds.add(initialTrack.uniqueKey);
    });
  }

  void _exitSelectionMode() {
    setState(() {
      _selectionMode = false;
      _selectedIds.clear();
    });
  }

  Future<void> _showDownloadConfirmCard() async {
    final chosen = _tracks
        .where((t) => _selectedIds.contains(t.uniqueKey))
        .toList();
    if (chosen.isEmpty) return;

    final scheme = Theme.of(context).colorScheme;
    final confirmed = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) {
        return DraggableScrollableSheet(
          initialChildSize: 0.62,
          minChildSize: 0.4,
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
                  Text(
                    '确认下载已选歌曲 (${chosen.length} 首)',
                    style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '默认音质：${widget.appState.settings.preferredQuality.label} · '
                    '目标歌单：${_summary?.title ?? '默认目录'}',
                    style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12.5),
                  ),
                  const Divider(height: 20),
                  Expanded(
                    child: ListView.builder(
                      controller: sc,
                      itemCount: chosen.length,
                      itemBuilder: (_, idx) {
                        final t = chosen[idx];
                        return ListTile(
                          dense: true,
                          leading: Text(
                            '${idx + 1}',
                            style: TextStyle(color: scheme.onSurfaceVariant),
                          ),
                          title: Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis),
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
                          onPressed: () => Navigator.of(ctx).pop(false),
                          child: const Text('取消'),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: () => Navigator.of(ctx).pop(true),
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
      },
    );

    if (confirmed == true && mounted) {
      widget.appState.downloadPlaylistTracks(
        chosen,
        playlistTitle: _summary?.title,
      );
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已添加 ${chosen.length} 首歌曲到下载队列')),
      );
      _exitSelectionMode();
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final allSelected =
        _tracks.isNotEmpty && _selectedIds.length == _tracks.length;

    return PopScope(
      canPop: !_selectionMode,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _selectionMode) {
          _exitSelectionMode();
        }
      },
      child: Scaffold(
        appBar: AppBar(
          leading: _selectionMode
              ? IconButton(
                  onPressed: _exitSelectionMode,
                  icon: const Icon(Icons.close_rounded),
                  tooltip: '取消多选',
                )
              : null,
          title: Text(
            _selectionMode
                ? '已选 ${_selectedIds.length} 首'
                : (_summary?.title ?? '歌单详情'),
          ),
          actions: [
            if (!_selectionMode && _summary != null)
              ListenableBuilder(
                listenable: widget.appState,
                builder: (context, _) {
                  final saved =
                      widget.appState.isPlaylistBookmarked(_summary!.uniqueKey);
                  return IconButton(
                    tooltip: saved ? '取消收藏歌单' : '收藏到链接歌单',
                    onPressed: () async {
                      final added = await widget.appState
                          .toggleBookmarkPlaylist(_summary!);
                      if (!context.mounted) return;
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(added
                              ? '已收藏歌单，可在“链接解析”与“随身听同步”中使用'
                              : '已取消收藏歌单'),
                        ),
                      );
                    },
                    icon: Icon(
                      saved
                          ? Icons.bookmark_rounded
                          : Icons.bookmark_border_rounded,
                      color: saved ? scheme.primary : null,
                    ),
                  );
                },
              ),
            if (_selectionMode && _tracks.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: ButtonM3E(
                  style: ButtonM3EStyle.tonal,
                  size: ButtonM3ESize.xs,
                  toggleable: true,
                  selected: allSelected,
                  onPressed: null,
                  onSelectedChange: (selectAll) {
                    setState(() {
                      if (selectAll) {
                        _selectedIds.addAll(_tracks.map((t) => t.uniqueKey));
                      } else {
                        _selectedIds.clear();
                      }
                    });
                  },
                  icon: Icon(
                    allSelected
                        ? Icons.deselect_rounded
                        : Icons.select_all_rounded,
                    size: 18,
                  ),
                  label: Text(allSelected ? '取消全选' : '全选'),
                ),
              ),
          ],
        ),
        body: Column(
          children: [
            if (_summary != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                child: Row(
                  children: [
                    CachedCoverImage(
                      url: _summary!.coverUrl,
                      width: 56,
                      height: 56,
                      borderRadius: 12,
                      fallbackIcon: Icons.queue_music_rounded,
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _summary!.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 16,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            '已加载 ${_tracks.length}'
                            '${_summary!.trackCount > 0 ? ' / ${_summary!.trackCount}' : ''} 首'
                            '${_hasMore ? ' · 后台加载中…' : ' · 长按歌曲可多选'}',
                            style: TextStyle(
                              color: scheme.onSurfaceVariant,
                              fontSize: 12.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            if (_loading && _tracks.isNotEmpty) const LinearProgressIndicator(),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                child: Text(
                  _error!,
                  style: TextStyle(color: scheme.error),
                ),
              ),
            const Divider(height: 1),
            Expanded(
              child: _tracks.isEmpty && _loading
                  ? const Center(child: CircularProgressIndicator())
                  : Md3PolygonRefreshIndicator(
                      onRefresh: _refreshPlaylist,
                      child: ListView.builder(
                        physics: const AlwaysScrollableScrollPhysics(),
                        itemCount: _tracks.length,
                        itemBuilder: (context, index) {
                          final track = _tracks[index];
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
                            onLongPress: _selectionMode
                                ? null
                                : () => _enterSelectionMode(track),
                            onPlay: () => _playTrack(track),
                            onDownload: _selectionMode
                                ? null
                                : () {
                                    widget.appState.downloadTrack(
                                      track,
                                      subfolder: _summary?.title,
                                    );
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(content: Text('已加入下载队列：${track.title}')),
                                    );
                                  },
                          );
                        },
                      ),
                    ),
            ),
          ],
        ),
        bottomNavigationBar: !_selectionMode
            ? null
            : SafeArea(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                  child: FilledButton.icon(
                    onPressed: _selectedIds.isEmpty ? null : _showDownloadConfirmCard,
                    icon: const Icon(Icons.download_for_offline_rounded),
                    label: Text('下载已选 (${_selectedIds.length} 首)'),
                  ),
                ),
              ),
      ),
    );
  }

  Widget _coverFallback(ColorScheme scheme) {
    return Container(
      width: 56,
      height: 56,
      color: scheme.surfaceContainerHighest,
      child: Icon(Icons.queue_music_rounded, color: scheme.onSurfaceVariant),
    );
  }
}
