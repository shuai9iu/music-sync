import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../../app/app_state.dart';
import '../../core/models/playlist.dart';
import '../../core/models/track.dart';
import '../widgets/cached_cover_image.dart';
import '../widgets/md3_pill_switcher.dart';
import '../widgets/md3_polygon_refresh.dart';
import '../widgets/qr_login_dialog.dart';
import '../widgets/track_tile.dart';
import 'player_page.dart';
import 'playlist_detail_page.dart';

class DiscoverScreen extends StatefulWidget {
  const DiscoverScreen({super.key, required this.appState});

  final AppState appState;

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
  String? _error;
  List<Track> _searchResults = [];
  List<PlaylistSummary> _myPlaylists = [];
  String? _loadedPlaylistsFor;

  @override
  void dispose() {
    _searchCtrl.dispose();
    _linkCtrl.dispose();
    _platformScrollCtrl.dispose();
    super.dispose();
  }

  bool _isRealVipLabel(String? label) {
    if (label == null) return false;
    final t = label.trim();
    if (t.isEmpty) return false;
    return t != '已登录' && t != '已配置' && t != '已配置凭证' && t != '普通账号';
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
      if (_loadedPlaylistsFor != platform.id) {
        _myPlaylists = [];
      }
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

  void _openPlaylistPage(PlaylistSummary pl) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PlaylistDetailPage(
          appState: widget.appState,
          adapter: widget.appState.activePlatform,
          initialSummary: pl,
          playlistId: pl.playlistId,
        ),
      ),
    );
  }

  Future<void> _resolveLink({bool bookmark = false}) async {
    final input = _linkCtrl.text.trim();
    if (input.isEmpty) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final detail = await widget.appState.activePlatform.resolveInput(input);
      if (bookmark) {
        await widget.appState.addBookmarkPlaylist(detail.summary);
      }
      if (!mounted) return;
      setState(() => _loading = false);
      if (bookmark) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('已收藏歌单「${detail.summary.title}」'),
          ),
        );
      }
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => PlaylistDetailPage(
            appState: widget.appState,
            adapter: widget.appState.activePlatform,
            preloadedDetail: detail,
          ),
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

  Future<void> _openLoginDialog() async {
    final platform = widget.appState.activePlatform;
    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => QrLoginDialog(appState: widget.appState, adapter: platform),
    );
    if (ok == true && mounted) {
      setState(() => _error = null);
      if (_section == 1) _loadMyPlaylists();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已登录 ${platform.displayName}')),
      );
    }
  }

  Future<void> _confirmLogout() async {
    final platform = widget.appState.activePlatform;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('退出 ${platform.displayName}？'),
        content: const Text('退出后将清除本地登录凭证，需要重新登录才能拉取个人歌单与会员音质。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('确认退出'),
          ),
        ],
      ),
    );
    if (ok == true) {
      await widget.appState.logoutPlatform(platform);
    }
  }

  @override
  Widget build(BuildContext context) {
    final platform = widget.appState.activePlatform;
    final account = platform.currentAccount;
    final scheme = Theme.of(context).colorScheme;
    final compact = MediaQuery.sizeOf(context).width < 600;
    final adapters = widget.appState.registry.all;
    final supportsLogin = platform.capabilities.supportsQrLogin ||
        platform.capabilities.supportsCookieLogin ||
        platform.capabilities.supportsSmsLogin ||
        platform.capabilities.supportsPasswordLogin;

    return Column(
      children: [
        // Platform Selector Bar (left-aligned horizontal scroll + mouse wheel, MD3 ChoiceChip)
        SizedBox(
          height: 52,
          child: Listener(
            onPointerSignal: (event) {
              if (event is PointerScrollEvent &&
                  _platformScrollCtrl.hasClients) {
                final next = (_platformScrollCtrl.offset +
                        event.scrollDelta.dy +
                        event.scrollDelta.dx)
                    .clamp(0.0, _platformScrollCtrl.position.maxScrollExtent);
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
                label: Text(compact ? adapter.shortName : adapter.displayName),
                selected: selected,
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
              );
            },
            ),
          ),
        ),

        // Inline Account Status Pill (fixed height so switching platforms never jumps)
        Padding(
          padding: EdgeInsets.fromLTRB(16, compact ? 0 : 2, 16, compact ? 6 : 8),
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 220),
            switchInCurve: Curves.easeOutCubic,
            switchOutCurve: Curves.easeInCubic,
            child: Container(
              key: ValueKey('${platform.id}_${account?.userId ?? 'guest'}'),
              height: compact ? 40 : 44,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerLow,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Row(
                children: [
                  Icon(
                    account != null
                        ? Icons.verified_user_rounded
                        : Icons.person_outline_rounded,
                    size: 16,
                    color: account != null
                        ? scheme.primary
                        : scheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      account != null
                          ? (compact
                              ? account.nickname
                              : '${account.nickname}${_isRealVipLabel(account.vipLabel) ? ' · ${account.vipLabel}' : ''}')
                          : (supportsLogin
                              ? (compact
                                  ? '未登录'
                                  : '未登录 ${platform.displayName}（登录后可拉取歌单与 VIP 音质）')
                              : (compact
                                  ? '免登录可用'
                                  : '${platform.displayName} 免登录可用')),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  if (account != null &&
                      compact &&
                      _isRealVipLabel(account.vipLabel)) ...[
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 6, vertical: 1),
                      decoration: BoxDecoration(
                        color: scheme.primaryContainer,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        account.vipLabel!,
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                          color: scheme.onPrimaryContainer,
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                  ],
                  if (account != null)
                    compact
                        ? IconButton(
                            tooltip: '退出账号',
                            visualDensity: VisualDensity.compact,
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(
                              minWidth: 32,
                              minHeight: 32,
                            ),
                            onPressed: _confirmLogout,
                            icon: Icon(
                              Icons.logout_rounded,
                              size: 17,
                              color: scheme.error,
                            ),
                          )
                        : SizedBox(
                            height: 30,
                            child: TextButton(
                              style: TextButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 10),
                              ),
                              onPressed: _confirmLogout,
                              child: Text(
                                '退出',
                                style: TextStyle(
                                    color: scheme.error, fontSize: 12.5),
                              ),
                            ),
                          )
                  else if (supportsLogin)
                    compact
                        ? IconButton.filledTonal(
                            tooltip: '登录 ${platform.shortName}',
                            visualDensity: VisualDensity.compact,
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(
                              minWidth: 32,
                              minHeight: 32,
                            ),
                            onPressed: _openLoginDialog,
                            icon: const Icon(Icons.login_rounded, size: 17),
                          )
                        : SizedBox(
                            height: 30,
                            child: FilledButton.tonal(
                              style: FilledButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 12),
                              ),
                              onPressed: _openLoginDialog,
                              child: const Text('登录',
                                  style: TextStyle(fontSize: 12.5)),
                            ),
                          ),
                ],
              ),
            ),
          ),
        ),

        // Mode A Sub-navigation (borderless MD3E tonal pill switcher)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
          child: Md3PillSwitcher<int>(
            expanded: true,
            compact: true,
            selected: _section,
            onChanged: (next) {
              setState(() {
                _sectionDirection = next >= _section ? 1 : -1;
                _section = next;
                _error = null;
              });
              if (next == 1) _loadMyPlaylists();
            },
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

        if (_error != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Card.filled(
              color: scheme.errorContainer,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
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
            ),
          ),

        if (_loading)
          const Padding(
            padding: EdgeInsets.only(top: 6),
            child: LinearProgressIndicator(),
          ),

        Expanded(
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 260),
            switchInCurve: Curves.easeOutCubic,
            switchOutCurve: Curves.easeInCubic,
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
        ),
      ],
    );
  }

  Widget _buildSearchView(ColorScheme scheme) {
    final platform = widget.appState.activePlatform;
    final compact = MediaQuery.sizeOf(context).width < 600;
    return Column(
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(16, compact ? 6 : 10, 16, 8),
          child: SearchBar(
            controller: _searchCtrl,
            elevation: const WidgetStatePropertyAll(0),
            backgroundColor: WidgetStatePropertyAll(scheme.surfaceContainerHigh),
            padding: const WidgetStatePropertyAll(
              EdgeInsets.symmetric(horizontal: 14),
            ),
            leading: const Icon(Icons.search_rounded),
            hintText: compact
                ? '搜索歌曲、歌手…'
                : '在 ${platform.displayName} 搜索歌曲、歌手或专辑…',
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
          child: _searchResults.isEmpty
              ? Center(
                  child: Text(
                    platform.capabilities.supportsSearch
                        ? (compact
                            ? '输入歌名或歌手开始搜索'
                            : '输入关键词开始搜索，支持最高音质下载')
                        : '${platform.shortName} 暂不支持搜索',
                    style: TextStyle(color: scheme.onSurfaceVariant),
                  ),
                )
              : Md3PolygonRefreshIndicator(
                  onRefresh: _doSearch,
                  child: ListView.builder(
                    physics: const AlwaysScrollableScrollPhysics(),
                    itemCount: _searchResults.length,
                    itemBuilder: (context, index) {
                      final track = _searchResults[index];
                      return TrackTile(
                        track: track,
                        onPlay: () {
                          widget.appState.playerService
                              .playTrack(track, queue: _searchResults);
                          Navigator.of(context, rootNavigator: true).push(
                            MaterialPageRoute<void>(
                              builder: (_) => PlayerPage(appState: widget.appState),
                            ),
                          );
                        },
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
        ),
      ],
    );
  }

  Widget _buildMyPlaylistsView(ColorScheme scheme) {
    final platform = widget.appState.activePlatform;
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
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: _openLoginDialog,
                icon: const Icon(Icons.login_rounded, size: 18),
                label: Text('登录 ${platform.displayName}'),
              ),
            ],
          ),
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
    return Md3PolygonRefreshIndicator(
      onRefresh: _loadMyPlaylists,
      child: ListView.builder(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(12),
        itemCount: _myPlaylists.length,
        itemBuilder: (context, index) {
          final pl = _myPlaylists[index];
          return Card(
            margin: const EdgeInsets.only(bottom: 10),
            child: ListTile(
              leading: CachedCoverImage(
                url: pl.coverUrl,
                width: 52,
                height: 52,
                borderRadius: 10,
                fallbackIcon: Icons.queue_music_rounded,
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
              onTap: () => _openPlaylistPage(pl),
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
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                ),
                const SizedBox(height: 6),
                Text(
                  compact
                      ? '粘贴分享链接、文案或歌单 ID'
                      : '支持粘贴官方分享文案、短链接或纯数字 ID，收藏后可直接用于随身听同步或收听。',
                  style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _linkCtrl,
                  maxLines: compact ? 2 : 3,
                  decoration: const InputDecoration(
                    hintText: '粘贴分享链接或 ID…',
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    OutlinedButton.icon(
                      onPressed:
                          _loading ? null : () => _resolveLink(bookmark: true),
                      icon: const Icon(Icons.bookmark_add_outlined),
                      label: const Text('解析并收藏'),
                    ),
                    const SizedBox(width: 10),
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
                style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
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
                style: TextStyle(
                  color: scheme.onSurfaceVariant,
                  fontSize: 13,
                ),
              ),
            ),
          )
        else
          for (final pl in bookmarked)
            Builder(builder: (context) {
              final adapter = widget.appState.registry.byId(pl.platformId);
              return Card(
                margin: const EdgeInsets.only(bottom: 10),
                child: ListTile(
                  leading: CachedCoverImage(
                    url: pl.coverUrl,
                    width: 48,
                    height: 48,
                    borderRadius: 10,
                    fallbackIcon: Icons.queue_music_rounded,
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
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => PlaylistDetailPage(
                          appState: widget.appState,
                          adapter: adapter,
                          initialSummary: pl,
                          playlistId: pl.playlistId,
                        ),
                      ),
                    );
                  },
                ),
              );
            }),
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
