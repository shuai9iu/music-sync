import 'package:flutter/material.dart';

import '../../app/app_state.dart';
import '../../core/models/playlist.dart';
import '../../core/models/track.dart';
import '../../core/platform/music_platform.dart';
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
  final ScrollController _scrollCtrl = ScrollController();
  final List<Track> _tracks = [];
  final Set<String> _selectedIds = {};

  PlaylistSummary? _summary;
  int _page = 1;
  String? _cursor;
  bool _hasMore = true;
  bool _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _summary = widget.preloadedDetail?.summary ?? widget.initialSummary;
    if (widget.preloadedDetail != null) {
      _tracks.addAll(widget.preloadedDetail!.tracks);
      _hasMore = false;
    } else {
      _loadNextPage();
    }
    _scrollCtrl.addListener(_onScroll);
  }

  @override
  void dispose() {
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_scrollCtrl.position.pixels >=
            _scrollCtrl.position.maxScrollExtent - 280 &&
        !_loading &&
        _hasMore) {
      _loadNextPage();
    }
  }

  Future<void> _loadNextPage() async {
    final pid = widget.playlistId ?? _summary?.playlistId;
    if (pid == null || _loading || !_hasMore) return;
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
      if (!mounted) return;
      setState(() {
        _summary = result.summary;
        _tracks.addAll(result.tracks);
        _hasMore = result.hasMore;
        _cursor = result.nextCursor;
        _page++;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  void _playTrack(Track track) {
    widget.appState.playerService.playTrack(track);
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PlayerPage(appState: widget.appState),
      ),
    );
  }

  Future<void> _showDownloadConfirmCard() async {
    final chosen = _selectedIds.isEmpty
        ? List<Track>.from(_tracks)
        : _tracks.where((t) => _selectedIds.contains(t.uniqueKey)).toList();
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
      setState(() => _selectedIds.clear());
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final allSelected =
        _tracks.isNotEmpty && _selectedIds.length == _tracks.length;

    return Scaffold(
      appBar: AppBar(
        title: Text(_summary?.title ?? '歌单详情'),
        actions: [
          if (_tracks.isNotEmpty)
            TextButton(
              onPressed: () {
                setState(() {
                  if (allSelected) {
                    _selectedIds.clear();
                  } else {
                    _selectedIds.addAll(_tracks.map((t) => t.uniqueKey));
                  }
                });
              },
              child: Text(allSelected ? '取消全选' : '全选已加载'),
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
                  ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: _summary!.coverUrl != null &&
                            _summary!.coverUrl!.isNotEmpty
                        ? Image.network(
                            _summary!.coverUrl!,
                            width: 56,
                            height: 56,
                            fit: BoxFit.cover,
                            errorBuilder: (_, _, _) => _coverFallback(scheme),
                          )
                        : _coverFallback(scheme),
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
                          '${_hasMore ? '（下滑自动加载更多）' : ''}',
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
                : ListView.builder(
                    controller: _scrollCtrl,
                    itemCount: _tracks.length + (_hasMore ? 1 : 0),
                    itemBuilder: (context, index) {
                      if (index >= _tracks.length) {
                        return const Padding(
                          padding: EdgeInsets.symmetric(vertical: 20),
                          child: Center(child: CircularProgressIndicator()),
                        );
                      }
                      final track = _tracks[index];
                      final isSelected = _selectedIds.contains(track.uniqueKey);
                      return TrackTile(
                        track: track,
                        selected: isSelected,
                        onSelectChanged: (v) {
                          setState(() {
                            if (v == true) {
                              _selectedIds.add(track.uniqueKey);
                            } else {
                              _selectedIds.remove(track.uniqueKey);
                            }
                          });
                        },
                        onPlay: () => _playTrack(track),
                      );
                    },
                  ),
          ),
        ],
      ),
      bottomNavigationBar: _tracks.isEmpty
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: FilledButton.icon(
                  onPressed: _showDownloadConfirmCard,
                  icon: const Icon(Icons.download_for_offline_rounded),
                  label: Text(
                    _selectedIds.isNotEmpty
                        ? '确认下载已选 (${_selectedIds.length} 首)'
                        : '确认下载已加载 (${_tracks.length} 首)',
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
