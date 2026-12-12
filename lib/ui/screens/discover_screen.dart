import 'package:flutter/material.dart';

import '../../app/app_state.dart';
import '../../core/models/playlist.dart';
import '../../core/models/track.dart';
import '../widgets/playlist_detail_sheet.dart';
import '../widgets/qr_login_dialog.dart';
import '../widgets/track_tile.dart';

class DiscoverScreen extends StatefulWidget {
  const DiscoverScreen({super.key, required this.appState});

  final AppState appState;

  @override
  State<DiscoverScreen> createState() => _DiscoverScreenState();
}

class _DiscoverScreenState extends State<DiscoverScreen> {
  int _section = 0; // 0: 搜索, 1: 我的歌单, 2: 链接/ID解析
  final TextEditingController _searchCtrl = TextEditingController();
  final TextEditingController _linkCtrl = TextEditingController();

  bool _loading = false;
  String? _error;
  List<Track> _searchResults = [];
  List<PlaylistSummary> _myPlaylists = [];
  String? _loadedPlaylistsFor;

  @override
  void dispose() {
    _searchCtrl.dispose();
    _linkCtrl.dispose();
    super.dispose();
  }

  Future<void> _openLogin() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => QrLoginDialog(
        appState: widget.appState,
        adapter: widget.appState.activePlatform,
      ),
    );
    if (ok == true && _section == 1) {
      _loadMyPlaylists();
    }
  }

  Future<void> _doSearch() async {
    final kw = _searchCtrl.text.trim();
    if (kw.isEmpty) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final results = await widget.appState.activePlatform.searchTracks(kw);
      if (!mounted) return;
      setState(() {
        _searchResults = results;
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

  Future<void> _loadMyPlaylists() async {
    final platform = widget.appState.activePlatform;
    if (!platform.isLoggedIn) {
      setState(() {
        _myPlaylists = [];
        _error = '请先登录 ${platform.displayName} 账号后再查看我的歌单';
      });
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await platform.getUserPlaylists();
      if (!mounted) return;
      setState(() {
        _myPlaylists = list;
        _loadedPlaylistsFor = platform.id;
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

  Future<void> _openPlaylistDetail(String playlistId) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final detail =
          await widget.appState.activePlatform.getPlaylistDetail(playlistId);
      if (!mounted) return;
      setState(() => _loading = false);
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        builder: (_) => PlaylistDetailSheet(
          appState: widget.appState,
          detail: detail,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  Future<void> _resolveLink() async {
    final input = _linkCtrl.text.trim();
    if (input.isEmpty) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final detail = await widget.appState.activePlatform.resolveInput(input);
      if (!mounted) return;
      setState(() => _loading = false);
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        builder: (_) => PlaylistDetailSheet(
          appState: widget.appState,
          detail: detail,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final platform = widget.appState.activePlatform;
    final scheme = Theme.of(context).colorScheme;

    return Column(
      children: [
        // Platform Selector Bar
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final adapter in widget.appState.registry.all) ...[
                  ChoiceChip(
                    avatar: Icon(
                      adapter.icon,
                      size: 18,
                      color: adapter.id == platform.id
                          ? scheme.onSecondaryContainer
                          : adapter.accentColor,
                    ),
                    label: Text(adapter.displayName),
                    selected: adapter.id == platform.id,
                    onSelected: (_) {
                      widget.appState.setActivePlatform(adapter.id);
                      setState(() {
                        _error = null;
                        _searchResults = [];
                        if (_section == 0 && !adapter.capabilities.supportsSearch) {
                          _section = 1;
                        }
                      });
                      if (_section == 1 && _loadedPlaylistsFor != adapter.id) {
                        _loadMyPlaylists();
                      }
                    },
                  ),
                  const SizedBox(width: 8),
                ],
                ActionChip(
                  avatar: Icon(
                    platform.isLoggedIn ? Icons.verified_user_rounded : Icons.login_rounded,
                    size: 18,
                  ),
                  label: Text(
                    platform.isLoggedIn
                        ? platform.currentAccount!.nickname
                        : '登录${platform.shortName}',
                  ),
                  onPressed: _openLogin,
                ),
              ],
            ),
          ),
        ),

        // Mode A Sub-navigation
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
          child: SegmentedButton<int>(
            segments: [
              ButtonSegment(
                value: 0,
                enabled: platform.capabilities.supportsSearch,
                icon: const Icon(Icons.search_rounded),
                label: const Text('搜索'),
              ),
              const ButtonSegment(
                value: 1,
                icon: Icon(Icons.library_music_rounded),
                label: Text('我的歌单'),
              ),
              const ButtonSegment(
                value: 2,
                icon: Icon(Icons.link_rounded),
                label: Text('指定歌单/链接'),
              ),
            ],
            selected: {_section},
            onSelectionChanged: (sel) {
              final next = sel.first;
              setState(() {
                _section = next;
                _error = null;
              });
              if (next == 1) _loadMyPlaylists();
            },
          ),
        ),

        if (_error != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            child: MaterialBanner(
              content: Text(_error!),
              backgroundColor: scheme.errorContainer,
              actions: [
                if (!platform.isLoggedIn)
                  TextButton(
                    onPressed: _openLogin,
                    child: const Text('去登录'),
                  ),
                TextButton(
                  onPressed: () => setState(() => _error = null),
                  child: const Text('关闭'),
                ),
              ],
            ),
          ),

        if (_loading) const LinearProgressIndicator(),

        Expanded(
          child: switch (_section) {
            0 => _buildSearchView(scheme),
            1 => _buildMyPlaylistsView(scheme),
            _ => _buildLinkResolverView(scheme),
          },
        ),
      ],
    );
  }

  Widget _buildSearchView(ColorScheme scheme) {
    final platform = widget.appState.activePlatform;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _searchCtrl,
                  onSubmitted: (_) => _doSearch(),
                  decoration: InputDecoration(
                    hintText: '在 ${platform.displayName} 中搜索歌曲、歌手或专辑…',
                    prefixIcon: const Icon(Icons.search_rounded),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              FilledButton(
                onPressed: _loading ? null : _doSearch,
                child: const Text('搜索'),
              ),
            ],
          ),
        ),
        Expanded(
          child: _searchResults.isEmpty
              ? Center(
                  child: Text(
                    platform.capabilities.supportsSearch
                        ? '输入关键词开始搜索，支持最高音质下载'
                        : '${platform.displayName} 暂不支持搜索，请使用“我的歌单”或“链接解析”',
                    style: TextStyle(color: scheme.onSurfaceVariant),
                  ),
                )
              : ListView.builder(
                  itemCount: _searchResults.length,
                  itemBuilder: (context, index) {
                    final track = _searchResults[index];
                    return TrackTile(
                      track: track,
                      onDownload: () {
                        widget.appState.downloadTrack(track);
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(content: Text('已加入下载队列：${track.title}')),
                        );
                      },
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _buildMyPlaylistsView(ColorScheme scheme) {
    final platform = widget.appState.activePlatform;
    if (!platform.isLoggedIn) {
      return Center(
        child: FilledButton.icon(
          onPressed: _openLogin,
          icon: const Icon(Icons.qr_code_2_rounded),
          label: Text('登录 ${platform.displayName} 查看歌单'),
        ),
      );
    }
    if (_myPlaylists.isEmpty && !_loading) {
      return Center(
        child: OutlinedButton.icon(
          onPressed: _loadMyPlaylists,
          icon: const Icon(Icons.refresh_rounded),
          label: const Text('刷新我的歌单'),
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: _loadMyPlaylists,
      child: ListView.builder(
        padding: const EdgeInsets.all(12),
        itemCount: _myPlaylists.length,
        itemBuilder: (context, index) {
          final pl = _myPlaylists[index];
          return Card(
            margin: const EdgeInsets.only(bottom: 10),
            child: ListTile(
              leading: ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: pl.coverUrl != null && pl.coverUrl!.isNotEmpty
                    ? Image.network(
                        pl.coverUrl!,
                        width: 52,
                        height: 52,
                        fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) => _plPlaceholder(scheme),
                      )
                    : _plPlaceholder(scheme),
              ),
              title: Text(
                pl.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              subtitle: Text(
                '${pl.trackCount} 首歌曲'
                '${pl.creatorName.isNotEmpty ? ' · ${pl.creatorName}' : ''}',
              ),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => _openPlaylistDetail(pl.playlistId),
            ),
          );
        },
      ),
    );
  }

  Widget _buildLinkResolverView(ColorScheme scheme) {
    final platform = widget.appState.activePlatform;
    return Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '解析 ${platform.displayName} 歌单 / 专辑 / 单曲链接',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '支持粘贴官方分享文案、短链接或纯数字 ID，解析后可批量下载全部或部分曲目。',
                    style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13),
                  ),
                  const SizedBox(height: 14),
                  TextField(
                    controller: _linkCtrl,
                    maxLines: 3,
                    decoration: const InputDecoration(
                      hintText: '粘贴分享链接、分享文本或歌单 ID…',
                    ),
                  ),
                  const SizedBox(height: 12),
                  Align(
                    alignment: Alignment.centerRight,
                    child: FilledButton.icon(
                      onPressed: _loading ? null : _resolveLink,
                      icon: const Icon(Icons.auto_fix_high_rounded),
                      label: const Text('解析歌单'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _plPlaceholder(ColorScheme scheme) {
    return Container(
      width: 52,
      height: 52,
      color: scheme.surfaceContainerHighest,
      child: Icon(Icons.queue_music_rounded, color: scheme.onSurfaceVariant),
    );
  }
}
