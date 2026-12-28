import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart' as mx;

import '../../core/models/playlist.dart';
import '../../core/platform/music_platform.dart';
import 'cached_cover_image.dart';

class MiuixDiscoveryHeader extends StatelessWidget {
  const MiuixDiscoveryHeader({
    super.key,
    required this.platform,
    required this.platforms,
    required this.section,
    required this.selectPlatform,
    required this.selectSection,
  });

  final MusicPlatformAdapter platform;
  final Iterable<MusicPlatformAdapter> platforms;
  final int section;
  final ValueChanged<MusicPlatformAdapter> selectPlatform;
  final ValueChanged<int> selectSection;

  @override
  Widget build(BuildContext context) {
    final theme = mx.MiuixTheme.of(context);
    final colors = theme.colors;
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 600;
        final compact = constraints.maxWidth < 420;
        const labels = ['搜索', '我的歌单', '链接解析'];
        final picker = mx.MiuixWindowIconDropdownMenu(
          backgroundColor: colors.surfaceContainer,
          cornerRadius: 24,
          maxHeight: MediaQuery.sizeOf(context).height * .65,
          entry: mx.MiuixDropdownEntry(
            items: [
              for (final item in platforms)
                mx.MiuixDropdownItem(
                  text: item.displayName,
                  icon: Icon(item.icon, color: item.accentColor, size: 20),
                  selected: item.id == platform.id,
                  onClick: () => selectPlatform(item),
                ),
            ],
          ),
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: compact ? 9 : 14),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(platform.icon, size: 19, color: platform.accentColor),
                if (!compact) ...[
                  const SizedBox(width: 8),
                  mx.MiuixText(
                    wide ? platform.displayName : platform.shortName,
                    fontSize: 15,
                  ),
                ],
                const SizedBox(width: 8),
                mx.MiuixIcon(
                  vector: mx.MiuixIcons.basic.arrowUpDown,
                  size: 14,
                  tint: colors.onSurfaceVariantSummary,
                ),
              ],
            ),
          ),
        );
        final tabs = Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            for (var i = 0; i < labels.length; i++) ...[
              if (i > 0) SizedBox(width: wide ? 28 : 14),
              Semantics(
                button: true,
                selected: section == i,
                child: mx.MiuixPressable(
                  enabled: i != 0 || platform.capabilities.supportsSearch,
                  onPressed: () => selectSection(i),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: AnimatedDefaultTextStyle(
                      duration: const Duration(milliseconds: 180),
                      curve: Curves.easeOutCubic,
                      style: DefaultTextStyle.of(context).style.copyWith(
                        fontSize: section == i
                            ? (wide ? 30 : 23)
                            : (wide ? 20 : 17),
                        fontWeight: section == i
                            ? FontWeight.w600
                            : FontWeight.w500,
                        color: i == 0 && !platform.capabilities.supportsSearch
                            ? colors.disabledOnSurface
                            : section == i
                            ? colors.onSurface
                            : colors.onSurfaceVariantSummary,
                      ),
                      child: Text(labels[i], maxLines: 1),
                    ),
                  ),
                ),
              ),
            ],
          ],
        );
        return Padding(
          padding: EdgeInsets.fromLTRB(16, wide ? 22 : 8, 16, wide ? 18 : 6),
          child: Row(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: tabs,
                ),
              ),
              const SizedBox(width: 8),
              Tooltip(message: '切换平台 · ${platform.displayName}', child: picker),
            ],
          ),
        );
      },
    );
  }
}

class MiuixLinkResolver extends StatelessWidget {
  const MiuixLinkResolver({
    super.key,
    required this.platformName,
    required this.controller,
    required this.loading,
    required this.resolve,
    required this.playlists,
    required this.sourceName,
    required this.open,
    required this.remove,
  });

  final String platformName;
  final TextEditingController controller;
  final bool loading;
  final ValueChanged<bool> resolve;
  final List<PlaylistSummary> playlists;
  final String Function(PlaylistSummary) sourceName;
  final void Function(PlaylistSummary, Object) open;
  final ValueChanged<PlaylistSummary> remove;

  @override
  Widget build(BuildContext context) {
    final theme = mx.MiuixTheme.of(context);
    final c = theme.colors;
    final wide = MediaQuery.sizeOf(context).width >= 720;
    final inset = wide ? 24.0 : 16.0;
    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
          sliver: SliverToBoxAdapter(
            child: mx.MiuixCard(
              cornerRadius: 22,
              insideMargin: EdgeInsets.all(inset),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  mx.MiuixText(
                    '解析 $platformName 链接',
                    style: theme.textStyles.title4,
                    fontWeight: FontWeight.w600,
                  ),
                  const SizedBox(height: 5),
                  mx.MiuixText(
                    '支持歌单、专辑和单曲，可直接粘贴分享文案或 ID',
                    style: theme.textStyles.body2,
                    color: c.onSurfaceVariantSummary,
                  ),
                  const SizedBox(height: 18),
                  // Miuix paints the field itself. An inherited Material fill would
                  // paint a second rectangle inside the squircle.
                  Theme(
                    data: Theme.of(context).copyWith(
                      inputDecorationTheme: const InputDecorationThemeData(
                        filled: false,
                      ),
                    ),
                    child: mx.MiuixTextField(
                      controller: controller,
                      singleLine: true,
                      onSubmitted: loading ? null : (_) => resolve(false),
                      textInputAction: TextInputAction.go,
                      label: '粘贴分享链接或 ID',
                      useLabelAsPlaceholder: true,
                      leadingIcon: Padding(
                        padding: const EdgeInsets.only(left: 16, right: 10),
                        child: mx.MiuixIcon(
                          vector: mx.MiuixIcons.os4.link,
                          size: 20,
                          tint: c.onSurfaceVariantSummary,
                        ),
                      ),
                      colors: mx.MiuixTextFieldColors(
                        backgroundColor: c.secondaryVariant,
                        labelColor: c.onSurfaceVariantSummary,
                        borderColor: c.primary,
                      ),
                      trailingIcon: ValueListenableBuilder(
                        valueListenable: controller,
                        builder: (_, value, _) => value.text.isEmpty
                            ? const SizedBox(width: 16)
                            : Tooltip(
                                message: '清空',
                                child: mx.MiuixIconButton(
                                  onPressed: controller.clear,
                                  child: mx.MiuixIcon(
                                    vector: mx.MiuixIcons.basic.searchCleanup,
                                    size: 20,
                                    tint: c.onSurfaceVariantSummary,
                                  ),
                                ),
                              ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 18),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      for (final bookmark in [true, false]) ...[
                        if (!bookmark) const SizedBox(width: 12),
                        Flexible(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 168),
                            child: SizedBox(
                              width: double.infinity,
                              child: mx.MiuixButton(
                                cornerRadius: 26,
                                insideMargin: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 10,
                                ),
                                minHeight: 46,
                                onPressed: loading
                                    ? null
                                    : () => resolve(bookmark),
                                colors: bookmark
                                    ? null
                                    : mx.MiuixButtonDefaults.buttonColorsPrimary(
                                        context,
                                      ),
                                child: Text(
                                  bookmark ? '解析并收藏' : '解析歌单',
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w600,
                                    fontSize: 16,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.fromLTRB(inset + 16, 26, inset + 16, 10),
            child: Row(
              children: [
                mx.MiuixText(
                  '收藏的歌单',
                  style: theme.textStyles.body2,
                  fontWeight: FontWeight.w500,
                  color: c.onSurfaceVariantSummary,
                ),
                const SizedBox(width: 6),
                mx.MiuixText(
                  '${playlists.length}',
                  style: theme.textStyles.body2,
                  color: c.onSurfaceVariantSummary,
                ),
              ],
            ),
          ),
        ),
        if (playlists.isEmpty)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: mx.MiuixCard(
                cornerRadius: 22,
                insideMargin: EdgeInsets.all(inset),
                child: mx.MiuixText(
                  '收藏的歌单会显示在这里',
                  color: c.onSurfaceVariantSummary,
                  style: theme.textStyles.body1,
                ),
              ),
            ),
          )
        else
          MiuixPlaylistGroup(
            playlists: playlists,
            sourceName: sourceName,
            open: open,
            remove: remove,
          ),
      ],
    );
  }
}

/// One continuous surface, with cover images built only as rows scroll in.
class MiuixPlaylistGroup extends StatelessWidget {
  const MiuixPlaylistGroup({
    super.key,
    required this.playlists,
    required this.open,
    this.remove,
    this.sourceName,
  });

  final List<PlaylistSummary> playlists;
  final void Function(PlaylistSummary, Object) open;
  final ValueChanged<PlaylistSummary>? remove;
  final String Function(PlaylistSummary)? sourceName;

  @override
  Widget build(BuildContext context) {
    final colors = mx.MiuixTheme.of(context).colors;
    final inset = MediaQuery.sizeOf(context).width >= 720 ? 24.0 : 16.0;
    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
      sliver: DecoratedSliver(
        decoration: ShapeDecoration(
          color: colors.surfaceContainer,
          shape: const mx.MiuixSquircleBorder(cornerRadius: 22),
        ),
        sliver: SliverList.builder(
          itemCount: playlists.length,
          itemBuilder: (context, index) {
            final playlist = playlists[index];
            final tag = remove != null
                ? ('playlist-art', 'saved', playlist.uniqueKey)
                : ('playlist-art', 'mine', index, playlist.uniqueKey);
            return mx.MiuixBasicComponent(
              key: ValueKey(tag),
              insideMargin: EdgeInsets.fromLTRB(inset, 14, inset - 8, 14),
              startAction: CachedCoverImage(
                url: playlist.coverUrl,
                width: 50,
                height: 50,
                borderRadius: 12,
                fallbackIcon: Icons.queue_music_rounded,
                heroTag: tag,
              ),
              content: [
                mx.MiuixText(
                  playlist.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  fontWeight: FontWeight.w500,
                ),
                const SizedBox(height: 3),
                mx.MiuixText(
                  [
                    if (sourceName != null) sourceName!(playlist),
                    '${playlist.trackCount} 首',
                    if (playlist.creatorName.isNotEmpty) playlist.creatorName,
                  ].join(' · '),
                  fontSize: 14,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  color: colors.onSurfaceVariantSummary,
                ),
              ],
              endActions: [
                if (remove == null)
                  mx.MiuixIcon(
                    vector: mx.MiuixIcons.basic.arrowRight,
                    tint: colors.onSurfaceVariantActions,
                    size: 16,
                  )
                else
                  Tooltip(
                    message: '取消收藏',
                    child: mx.MiuixIconButton(
                      onPressed: () => remove!(playlist),
                      child: mx.MiuixIcon(
                        vector: mx.MiuixIcons.os4.favoritesFill,
                        tint: colors.primary,
                        size: 22,
                      ),
                    ),
                  ),
              ],
              onClick: () => open(playlist, tag),
            );
          },
        ),
      ),
    );
  }
}
