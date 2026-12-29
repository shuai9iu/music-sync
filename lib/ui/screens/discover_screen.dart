import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart' as mx;

import '../../app/app_state.dart';
import '../../app/ui_style.dart';
import '../../core/models/playlist.dart';
import '../../core/models/track.dart';
import '../../core/platform/music_platform.dart';
import '../widgets/adaptive_controls.dart';
import '../widgets/artwork_route.dart';
import '../widgets/cached_cover_image.dart';
import '../widgets/md3_pill_switcher.dart';
import '../widgets/md3_polygon_refresh.dart';
import '../widgets/miuix_discovery.dart';
import '../widgets/qr_login_dialog.dart';
import '../widgets/track_tile.dart';
import '../widgets/ui_dialog.dart';
import 'accounts_screen.dart';
import 'player_page.dart';
import 'playlist_detail_page.dart';

class DiscoverScreen extends StatefulWidget {
  const DiscoverScreen({
    super.key,
    required this.appState,
    required this.canPreviewBack,
  });

  final AppState appState;
  final bool Function() canPreviewBack;

  @override
  State<DiscoverScreen> createState() => _DiscoverScreenState();
}

class _DiscoverScreenState extends State<DiscoverScreen> {
  int _section = 0; // 0: 搜索, 1: 我的歌单, 2: 链接/ID解析
  int _sectionDirection = 1;
  final TextEditingController _searchCtrl = TextEditingController();
  final TextEditingController _linkCtrl = TextEditingController();
  final ScrollController _platformScrollCtrl = ScrollController();

  bool _loading = false;
  int? _pullRequest;
  String? _lastSearch;

  Future<void> _pull(Future<void> Function() action) async {
    if (_loading || !mounted) return;
    final request = _requestGeneration + 1;
    _pullRequest = request;
    try {
      await action();
    } finally {
      if (mounted && _pullRequest == request) {
        setState(() => _pullRequest = null);
      }
    }
  }

  String? _error;
  List<Track> _searchResults = [];
  List<PlaylistSummary> _myPlaylists = [];
  String? _loadedPlaylistsFor;
  int _requestGeneration = 0;

  @override
  void dispose() {
    _searchCtrl.dispose();
    _linkCtrl.dispose();
    _platformScrollCtrl.dispose();
    super.dispose();
  }

  Future<void> _doSearch() async {
    final kw = _searchCtrl.text.trim();
    if (kw.isEmpty) return;
    final platform = widget.appState.activePlatform;
    final generation = ++_requestGeneration;
    setState(() {
      _lastSearch = kw;
      _loading = true;
      _error = null;
    });
    try {
      final results = await platform.searchTracks(kw);
      if (!mounted || generation != _requestGeneration) return;
      setState(() {
        _searchResults = results;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || generation != _requestGeneration) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  Future<void> _loadMyPlaylists() async {
    final platform = widget.appState.activePlatform;
    final generation = ++_requestGeneration;
    if (!platform.isLoggedIn) {
      setState(() {
        _myPlaylists = [];
        _loadedPlaylistsFor = null;
        _loading = false;
        _error = '请先登录 ${platform.displayName} 账号后再查看我的歌单';
      });
      return;
    }
    setState(() {
      if (_loadedPlaylistsFor != platform.id) {
        _myPlaylists = [];
        _loadedPlaylistsFor = null;
      }
      _loading = true;
      _error = null;
    });
    try {
      final list = await platform.getUserPlaylists();
      if (!mounted || generation != _requestGeneration) return;
      setState(() {
        _myPlaylists = list;
        _loadedPlaylistsFor = platform.id;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || generation != _requestGeneration) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  void _openPlaylistPage(
    PlaylistSummary pl,
    MusicPlatformAdapter adapter,
    Object coverTag,
  ) {
    _pushPlaylist(
      PlaylistDetailPage(
        appState: widget.appState,
        adapter: adapter,
        initialSummary: pl,
        playlistId: pl.playlistId,
        coverHeroTag: coverTag,
      ),
    );
  }

  Future<void> _pushPlaylist(PlaylistDetailPage page) async {
    await Navigator.of(context).push(
      ArtworkRoute(
        context: context,
        builder: (_) => page,
        canPreviewBack: widget.canPreviewBack,
      ),
    );
  }

  Future<void> _resolveLink({bool bookmark = false}) async {
    final input = _linkCtrl.text.trim();
    if (input.isEmpty) return;
    final platform = widget.appState.activePlatform;
    final generation = ++_requestGeneration;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final detail = await platform.resolveInput(input);
      if (!mounted || generation != _requestGeneration) return;
      if (bookmark) {
        await widget.appState.addBookmarkPlaylist(detail.summary);
      }
      if (!mounted || generation != _requestGeneration) return;
      setState(() => _loading = false);
      if (bookmark) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('已收藏歌单「${detail.summary.title}」')),
        );
      }
      await _pushPlaylist(
        PlaylistDetailPage(
          appState: widget.appState,
          adapter: platform,
          preloadedDetail: detail,
        ),
      );
    } catch (e) {
      if (!mounted || generation != _requestGeneration) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  Future<void> _openLoginDialog() async {
    final platform = widget.appState.activePlatform;
    final ok = await showUiDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) =>
          QrLoginDialog(appState: widget.appState, adapter: platform),
    );
    if (ok == true && mounted) {
      setState(() => _error = null);
      if (_section == 1) _loadMyPlaylists();
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('已登录 ${platform.displayName}')));
    }
  }

  Future<void> _openAccountsPage() async {
    await Navigator.of(context, rootNavigator: true).push(
      MaterialPageRoute<void>(
        builder: (_) => AccountsScreen(appState: widget.appState),
      ),
    );
    if (mounted && _section == 1 && widget.appState.activePlatform.isLoggedIn) {
      _loadMyPlaylists();
    }
  }

  void _selectPlatform(MusicPlatformAdapter adapter) {
    if (adapter.id == widget.appState.activePlatform.id) return;
    widget.appState.setActivePlatform(adapter.id);
    setState(() {
      _requestGeneration++;
      _loading = false;
      _error = null;
      _searchResults = [];
      _lastSearch = null;
      if (_section == 0 && !adapter.capabilities.supportsSearch) {
        _section = 1;
      }
    });
    if (_section == 1 && _loadedPlaylistsFor != adapter.id) {
      _loadMyPlaylists();
    }
  }

  void _selectSection(int next) {
    setState(() {
      _requestGeneration++;
      _loading = false;
      _sectionDirection = next >= _section ? 1 : -1;
      _section = next;
      _error = null;
    });
    if (next == 1) _loadMyPlaylists();
  }

  @override
  Widget build(BuildContext context) {
    final platform = widget.appState.activePlatform;
    final scheme = Theme.of(context).colorScheme;
    final compact = MediaQuery.sizeOf(context).width < 600;
    final adapters = widget.appState.registry.all;

    return Column(
      children: [
        if (AppUi.isMiuix(context))
          MiuixDiscoveryHeader(
            platform: platform,
            platforms: adapters,
            section: _section,
            selectPlatform: _selectPlatform,
            selectSection: _selectSection,
          )
        else ...[
          SizedBox(
            height: 52,
            child: Listener(
              onPointerSignal: (event) {
                if (event is PointerScrollEvent &&
                    _platformScrollCtrl.hasClients) {
                  final next =
                      (_platformScrollCtrl.offset +
                              event.scrollDelta.dy +
                              event.scrollDelta.dx)
                          .clamp(
                            0.0,
                            _platformScrollCtrl.position.maxScrollExtent,
                          );
                  _platformScrollCtrl.jumpTo(next);
                }
              },
              child: ListView.separated(
                controller: _platformScrollCtrl,
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
                itemCount: adapters.length,
                separatorBuilder: (_, __) => const SizedBox(width: 8),
                itemBuilder: (context, index) {
                  final adapter = adapters[index];
                  final selected = adapter.id == platform.id;
                  return ChoiceChip(
                    showCheckmark: false,
                    avatar: Icon(
                      adapter.icon,
                      size: 18,
                      color: selected
                          ? scheme.onSecondaryContainer
                          : adapter.accentColor,
                    ),
                    label: Text(
                      compact ? adapter.shortName : adapter.displayName,
                    ),
                    selected: selected,
                    onSelected: (_) => _selectPlatform(adapter),
                  );
                },
              ),
            ),
          ),

          // Mode A Sub-navigation (borderless MD3E tonal pill switcher)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 2, 16, 4),
            child: Md3PillSwitcher<int>(
              expanded: true,
              compact: true,
              selected: _section,
              onChanged: _selectSection,
              segments: [
                Md3PillSegment<int>(
                  value: 0,
                  enabled: platform.capabilities.supportsSearch,
                  icon: Icons.search_rounded,
                  label: '搜索',
                ),
                const Md3PillSegment<int>(
                  value: 1,
                  icon: Icons.library_music_rounded,
                  label: '我的歌单',
                ),
                const Md3PillSegment<int>(
                  value: 2,
                  icon: Icons.link_rounded,
                  label: '链接解析',
                ),
              ],
            ),
          ),
        ],
        if (_error != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Card.filled(
              color: scheme.errorContainer,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.error_outline_rounded,
                      size: 18,
                      color: scheme.onErrorContainer,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _error!,
                        style: TextStyle(
                          color: scheme.onErrorContainer,
                          fontSize: 13,
                        ),
                      ),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      onPressed: () => setState(() => _error = null),
                      icon: Icon(
                        Icons.close_rounded,
                        size: 18,
                        color: scheme.onErrorContainer,
                      ),
                    ),
                  ],
                ),
              ),
            ).forUi(context),
          ),

        Expanded(
          child: Stack(
            fit: StackFit.expand,
            children: [
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 260),
                switchInCurve: Curves.easeOutCubic,
                switchOutCurve: Curves.easeInCubic,
                layoutBuilder: (current, previous) => Stack(
                  alignment: Alignment.center,
                  children: [
                    for (final child in previous)
                      HeroMode(
                        key: child.key,
                        enabled: false,
                        child: IgnorePointer(child: child),
                      ),
                    if (current != null) current,
                  ],
                ),
                transitionBuilder: (child, anim) {
                  final dx = 0.05 * _sectionDirection;
                  return FadeTransition(
                    opacity: anim,
                    child: SlideTransition(
                      position: Tween<Offset>(
                        begin: Offset(dx, 0),
                        end: Offset.zero,
                      ).animate(anim),
                      child: child,
                    ),
                  );
                },
                child: KeyedSubtree(
                  key: ValueKey('${platform.id}_$_section'),
                  child: switch (_section) {
                    0 => _buildSearchView(scheme),
                    1 => _buildMyPlaylistsView(scheme),
                    _ => _buildLinkResolverView(scheme),
                  },
                ),
              ),
              if (_loading &&
                  _pullRequest != _requestGeneration &&
                  (_section != 1 || _myPlaylists.isEmpty))
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: const LinearProgressIndicator(minHeight: 2)
                      .forUi(context),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildSearchView(ColorScheme scheme) {
    final platform = widget.appState.activePlatform;
    final compact = MediaQuery.sizeOf(context).width < 600;
    final results = _searchResults;
    final hint = compact ? '搜索歌曲、歌手…' : '在 ${platform.displayName} 搜索歌曲、歌手或专辑…';
    return Column(
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(16, compact ? 6 : 10, 16, 8),
          child: AppUi.isMiuix(context)
              ? Row(
                  children: [
                    Expanded(
                      child: Theme(
                        data: Theme.of(context).copyWith(
                          inputDecorationTheme: const InputDecorationThemeData(
                            filled: false,
                          ),
                        ),
                        child: mx.MiuixInputField(
                          color: mx.MiuixTheme.of(context)
                              .colors
                              .surfaceContainer,
                          query: _searchCtrl.text,
                          label: hint,
                          expanded: false,
                          onExpandedChange: (_) {},
                          onQueryChange: (value) =>
                              setState(() => _searchCtrl.text = value),
                          onSearch: (_) => _doSearch(),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    mx.MiuixButton(
                      minHeight: 45,
                      cornerRadius: 24,
                      colors: mx.MiuixButtonDefaults.buttonColorsPrimary(
                        context,
                      ),
                      insideMargin: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 8,
                      ),
                      onPressed: _loading ? null : _doSearch,
                      child: const Text('搜索'),
                    ),
                  ],
                )
              : SearchBar(
                  controller: _searchCtrl,
                  elevation: const WidgetStatePropertyAll(0),
                  backgroundColor: WidgetStatePropertyAll(
                    scheme.surfaceContainerHigh,
                  ),
                  padding: const WidgetStatePropertyAll(
                    EdgeInsets.symmetric(horizontal: 14),
                  ),
                  leading: const Icon(Icons.search_rounded),
                  hintText: hint,
                  onSubmitted: (_) => _doSearch(),
                  onChanged: (_) => setState(() {}),
                  trailing: [
                    if (_searchCtrl.text.isNotEmpty)
                      IconButton(
                        tooltip: '清空',
                        onPressed: () {
                          _searchCtrl.clear();
                          setState(() {});
                        },
                        icon: const Icon(Icons.close_rounded),
                      ),
                    if (compact)
                      IconButton.filledTonal(
                        tooltip: '搜索',
                        visualDensity: VisualDensity.compact,
                        onPressed: _loading ? null : _doSearch,
                        icon: const Icon(Icons.arrow_forward_rounded, size: 18),
                      )
                    else
                      FilledButton.tonal(
                        style: FilledButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                        ),
                        onPressed: _loading ? null : _doSearch,
                        child: const Text('搜索'),
                      ),
                  ],
                ),
        ),
        Expanded(
          child:
              results.isEmpty &&
                  (!AppUi.isMiuix(context) ||
                      _lastSearch == null ||
                      _lastSearch != _searchCtrl.text.trim())
              ? Center(
                  child: Text(
                    platform.capabilities.supportsSearch
                        ? (compact ? '输入歌名或歌手开始搜索' : '输入关键词开始搜索，支持最高音质下载')
                        : '${platform.shortName} 暂不支持搜索',
                    style: TextStyle(color: scheme.onSurfaceVariant),
                  ),
                )
              : Md3PolygonRefreshIndicator(
                  onRefresh: () => _pull(_doSearch),
                  failed: () => _error != null,
                  child: results.isEmpty
                      ? refreshPlaceholder(
                          Center(
                            child: Text(
                              _loading
                                  ? ''
                                  : _error != null
                                  ? '下拉重试'
                                  : '没有找到相关歌曲',
                              style: TextStyle(color: scheme.onSurfaceVariant),
                            ),
                          ),
                        )
                      : ListView.builder(
                          physics: const AlwaysScrollableScrollPhysics(),
                          itemCount: results.length,
                          itemBuilder: (context, index) {
                            final track = results[index];
                            return TrackTile(
                              track: track,
                              onPlay: () {
                                widget.appState.playerService.playTrack(
                                  track,
                                  queue: results,
                                  sourceLabel: '搜索结果',
                                );
                                Navigator.of(context, rootNavigator: true).push(
                                  ArtworkRoute(
                                    context: context,
                                    builder: (_) =>
                                        PlayerPage(appState: widget.appState),
                                  ),
                                );
                              },
                              onDownload: () {
                                widget.appState.downloadTrack(track);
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
        ),
      ],
    );
  }

  Widget _buildMyPlaylistsView(ColorScheme scheme) {
    final platform = widget.appState.activePlatform;
    // AnimatedSwitcher keeps the old delegate alive while its section fades out.
    final playlists = _myPlaylists;
    if (!platform.isLoggedIn) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.account_circle_outlined,
                size: 48,
                color: scheme.outline,
              ),
              const SizedBox(height: 10),
              Text(
                '登录 ${platform.displayName} 后可查看我的歌单',
                textAlign: TextAlign.center,
                style: TextStyle(color: scheme.onSurfaceVariant),
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  FilledButton.icon(
                    onPressed: _openAccountsPage,
                    icon: const Icon(Icons.manage_accounts_rounded, size: 18),
                    label: const Text('前往平台账号登录'),
                  ).forUi(context, primary: true),
                  OutlinedButton.icon(
                    onPressed: _openLoginDialog,
                    icon: const Icon(Icons.login_rounded, size: 18),
                    label: Text('直接登录 ${platform.shortName}'),
                  ).forUi(context),
                ],
              ),
            ],
          ),
        ),
      );
    }
    if (playlists.isEmpty && !_loading) {
      final empty = Center(
        child: OutlinedButton.icon(
          onPressed: _loadMyPlaylists,
          icon: const Icon(Icons.refresh_rounded),
          label: const Text('刷新我的歌单'),
        ).forUi(context),
      );
      if (!AppUi.isMiuix(context)) return empty;
      return Md3PolygonRefreshIndicator(
        onRefresh: () => _pull(_loadMyPlaylists),
        failed: () => _error != null,
        child: refreshPlaceholder(empty),
      );
    }
    return Md3PolygonRefreshIndicator(
      onRefresh: () => _pull(_loadMyPlaylists),
      failed: () => _error != null,
      child: AppUi.isMiuix(context)
          ? CustomScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              slivers: [
                MiuixPlaylistGroup(
                  playlists: playlists,
                  open: (playlist, tag) =>
                      _openPlaylistPage(playlist, platform, tag),
                ),
              ],
            )
          : ListView.builder(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.all(12),
              itemCount: playlists.length,
              itemBuilder: (context, index) {
                final pl = playlists[index];
                final coverTag = ('playlist-art', 'mine', index, pl.uniqueKey);
                return Card(
                  margin: const EdgeInsets.only(bottom: 10),
                  child: ListTile(
                    leading: CachedCoverImage(
                      url: pl.coverUrl,
                      width: 52,
                      height: 52,
                      borderRadius: 10,
                      fallbackIcon: Icons.queue_music_rounded,
                      heroTag: coverTag,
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
                    onTap: () => _openPlaylistPage(pl, platform, coverTag),
                  ),
                );
              },
            ),
    );
  }

  Widget _buildLinkResolverView(ColorScheme scheme) {
    final platform = widget.appState.activePlatform;
    final compact = MediaQuery.sizeOf(context).width < 600;
    final bookmarked = widget.appState.bookmarkedPlaylists;
    if (AppUi.isMiuix(context)) {
      return MiuixLinkResolver(
        platformName: platform.displayName,
        controller: _linkCtrl,
        loading: _loading,
        resolve: (bookmark) => _resolveLink(bookmark: bookmark),
        playlists: bookmarked,
        sourceName: (playlist) =>
            widget.appState.registry.byId(playlist.platformId)?.shortName ??
            playlist.platformId,
        open: (playlist, tag) {
          final adapter = widget.appState.registry.byId(playlist.platformId);
          if (adapter != null) _openPlaylistPage(playlist, adapter, tag);
        },
        remove: (playlist) =>
            widget.appState.removeBookmarkPlaylist(playlist.uniqueKey),
      );
    }
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  compact
                      ? '解析 ${platform.shortName} 链接'
                      : '解析 ${platform.displayName} 歌单 / 专辑 / 单曲链接',
                  style: Theme.of(context).textTheme.titleMedium
                      ?.copyWith(fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 6),
                Text(
                  compact
                      ? '粘贴分享链接、文案或歌单 ID'
                      : '支持粘贴官方分享文案、短链接或纯数字 ID，收藏后可直接用于随身听同步或收听。',
                  style: TextStyle(
                    color: scheme.onSurfaceVariant,
                    fontSize: 13,
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _linkCtrl,
                  maxLines: compact ? 2 : 3,
                  decoration: const InputDecoration(hintText: '粘贴分享链接或 ID…'),
                ),
                const SizedBox(height: 12),
                Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 10,
                  runSpacing: 8,
                  children: [
                    OutlinedButton.icon(
                      onPressed: _loading
                          ? null
                          : () => _resolveLink(bookmark: true),
                      icon: const Icon(Icons.bookmark_add_outlined),
                      label: const Text('解析并收藏'),
                    ),
                    FilledButton.icon(
                      onPressed: _loading ? null : _resolveLink,
                      icon: const Icon(Icons.auto_fix_high_rounded),
                      label: const Text('解析歌单'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
          child: Row(
            children: [
              Icon(Icons.bookmark_rounded, size: 18, color: scheme.primary),
              const SizedBox(width: 8),
              Text(
                '已收藏的链接歌单 (${bookmarked.length})',
                style: Theme.of(context).textTheme.titleSmall
                    ?.copyWith(fontWeight: FontWeight.bold),
              ),
            ],
          ),
        ),
        const SizedBox(height: 6),
        if (bookmarked.isEmpty)
          Card.filled(
            color: scheme.surfaceContainerLow,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                '暂无收藏的链接歌单。点击上方“解析并收藏”，或在任意歌单详情页右上角点击书签图标即可收藏。',
                style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13),
              ),
            ),
          )
        else
          for (final pl in bookmarked)
            Builder(
              builder: (context) {
                final adapter = widget.appState.registry.byId(pl.platformId);
                final coverTag = ('playlist-art', 'saved', pl.uniqueKey);
                return Card(
                  margin: const EdgeInsets.only(bottom: 10),
                  child: ListTile(
                    leading: CachedCoverImage(
                      url: pl.coverUrl,
                      width: 48,
                      height: 48,
                      borderRadius: 10,
                      fallbackIcon: Icons.queue_music_rounded,
                      heroTag: coverTag,
                    ),
                    title: Text(
                      pl.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    subtitle: Text(
                      '${adapter?.shortName ?? pl.platformId} · ${pl.trackCount} 首歌曲'
                      '${pl.creatorName.isNotEmpty ? ' · ${pl.creatorName}' : ''}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: IconButton(
                      tooltip: '取消收藏',
                      onPressed: () =>
                          widget.appState.removeBookmarkPlaylist(pl.uniqueKey),
                      icon: Icon(
                        Icons.delete_outline_rounded,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    onTap: () {
                      if (adapter == null) return;
                      _pushPlaylist(
                        PlaylistDetailPage(
                          appState: widget.appState,
                          adapter: adapter,
                          initialSummary: pl,
                          playlistId: pl.playlistId,
                          coverHeroTag: coverTag,
                        ),
                      );
                    },
                  ),
                );
              },
            ),
      ],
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
