import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:m3e_collection/m3e_collection.dart';

import '../../app/app_state.dart';
import '../../core/models/playlist.dart';
import '../../core/models/track.dart';
import '../../core/platform/music_platform.dart';
import '../widgets/adaptive_controls.dart';
import '../widgets/artwork_route.dart';
import '../widgets/cached_cover_image.dart';
import '../widgets/download_confirm_sheet.dart';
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
    this.coverHeroTag,
  });

  final AppState appState;
  final MusicPlatformAdapter adapter;
  final PlaylistSummary? initialSummary;
  final String? playlistId;
  final PlaylistDetail? preloadedDetail;
  final Object? coverHeroTag;

  @override
  State<PlaylistDetailPage> createState() => _PlaylistDetailPageState();
}

class _PlaylistDetailPageState extends State<PlaylistDetailPage> {
  List<Track> _tracks = [];
  final Set<String> _selectedIds = {};
  final Object _trackCoverScope = Object();
  final Map<int, GlobalKey> _trackRowKeys = {};

  PlaylistSummary? _summary;
  bool _loading = false;
  bool _refreshFailed = false;
  bool _pulling = false;
  bool _selectionMode = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _summary = widget.preloadedDetail?.summary ?? widget.initialSummary;
    if (widget.preloadedDetail != null) {
      _tracks.addAll(widget.preloadedDetail!.tracks);
    } else {
      _loadPlaylist();
    }
  }

  Future<void> _loadPlaylist({bool refresh = false}) async {
    final pid = widget.playlistId ?? _summary?.playlistId;
    if (pid == null || _loading) return;
    setState(() {
      _loading = true;
      _refreshFailed = false;
      _pulling = refresh;
      _error = null;
    });

    var page = 1;
    String? cursor;
    final refreshedTracks = <Track>[];
    try {
      while (true) {
        final result = await widget.adapter.getPlaylistPage(
          pid,
          page: page,
          pageSize: 50,
          cursor: cursor,
        );
        if (!mounted) return;
        if (refresh) {
          refreshedTracks.addAll(result.tracks);
          if (!result.hasMore) {
            setState(() {
              _summary = result.summary;
              _tracks = refreshedTracks;
              _trackRowKeys.removeWhere((index, _) => index >= _tracks.length);
              _selectedIds.retainAll(_tracks.map((track) => track.uniqueKey));
            });
          }
        } else {
          setState(() {
            _summary = result.summary;
            _tracks.addAll(result.tracks);
          });
        }
        if (!result.hasMore) break;
        cursor = result.nextCursor;
        page++;
      }
    } catch (error) {
      if (!mounted) return;
      _refreshFailed = refresh;
      if (refresh && _tracks.isNotEmpty) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('刷新歌单失败：$error')));
      } else {
        setState(() => _error = error.toString());
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Object _coverTag(Track track, int index) =>
      (_trackCoverScope, index, track.uniqueKey);

  Object? _visibleCoverTag(Track track, int index) {
    if (index < 0 ||
        index >= _tracks.length ||
        _tracks[index].uniqueKey != track.uniqueKey) {
      return null;
    }
    final row = _trackRowKeys[index]?.currentContext?.findRenderObject();
    if (row is! RenderBox || !row.attached || !row.hasSize) return null;
    final viewport = RenderAbstractViewport.maybeOf(row);
    if (viewport == null) return null;
    final center = row.localToGlobal(
      row.size.center(Offset.zero),
      ancestor: viewport,
    );
    return viewport.paintBounds.contains(center)
        ? _coverTag(track, index)
        : null;
  }

  void _playTrack(Track track, int index) {
    widget.appState.playerService.playTrack(
      track,
      queue: _tracks,
      sourceLabel: _summary?.title,
    );
    Navigator.of(context, rootNavigator: true).push(
      ArtworkRoute(
        context: context,
        builder: (_) => PlayerPage(
          appState: widget.appState,
          playlistArtworkTag: (current, queueIndex) => _visibleCoverTag(
            current,
            current.uniqueKey == track.uniqueKey ? index : queueIndex,
          ),
        ),
      ),
    );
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

    final result = await showDownloadConfirmSheet(
      context,
      appState: widget.appState,
      tracks: chosen,
      playlistTitle: _summary?.title,
    );

    if (result != null && mounted) {
      widget.appState.downloadPlaylistTracks(
        chosen,
        playlistTitle: _summary?.title,
        quality: result.quality,
        targetDirectory: result.targetDirectory,
      );
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('已添加 ${chosen.length} 首歌曲到下载队列')));
      _exitSelectionMode();
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tracks = _tracks;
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
                  final saved = widget.appState.isPlaylistBookmarked(
                    _summary!.uniqueKey,
                  );
                  return IconButton(
                    tooltip: saved ? '取消收藏歌单' : '收藏到链接歌单',
                    onPressed: () async {
                      final added = await widget.appState
                          .toggleBookmarkPlaylist(_summary!);
                      if (!context.mounted) return;
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            added ? '已收藏歌单，可在“链接解析”与“随身听同步”中使用' : '已取消收藏歌单',
                          ),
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
                ).forUi(context),
              ),
          ],
        ).forUi(context),
        body: Column(
          children: [
            if (_summary != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                child: Row(
                  children: [
                    CachedCoverImage(
                      url: _summary!.coverUrl,
                      width: 72,
                      height: 72,
                      borderRadius: 16,
                      fallbackIcon: Icons.queue_music_rounded,
                      heroTag: widget.coverHeroTag,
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
                            ' · 长按歌曲可多选',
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
            if (_error != null)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 6,
                ),
                child: Text(_error!, style: TextStyle(color: scheme.error)),
              ),
            const Divider(height: 1),
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Md3PolygonRefreshIndicator(
                    onRefresh: () => _loadPlaylist(refresh: true),
                    failed: () => _refreshFailed,
                    child: ListView.builder(
                      physics: const AlwaysScrollableScrollPhysics(),
                      itemCount: tracks.length,
                      itemBuilder: (context, index) {
                        final track = tracks[index];
                        final isSelected = _selectedIds.contains(
                          track.uniqueKey,
                        );
                        return TrackTile(
                          key: _trackRowKeys.putIfAbsent(index, GlobalKey.new),
                          track: track,
                          coverHeroTag: _coverTag(track, index),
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
                          onPlay: () => _playTrack(track, index),
                          onDownload: _selectionMode
                              ? null
                              : () {
                                  widget.appState.downloadTrack(
                                    track,
                                    subfolder: _summary?.title,
                                  );
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text('已加入下载队列：${track.title}'),
                                    ),
                                  );
                                },
                        );
                      },
                    ),
                  ),
                  if (_tracks.isEmpty && _loading && !_pulling)
                    const IgnorePointer(
                      child: Center(child: UiLoadingIndicator()),
                    ),
                ],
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
                    onPressed: _selectedIds.isEmpty
                        ? null
                        : _showDownloadConfirmCard,
                    icon: const Icon(Icons.download_for_offline_rounded),
                    label: Text('下载已选 (${_selectedIds.length} 首)'),
                  ).forUi(context, primary: true),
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
