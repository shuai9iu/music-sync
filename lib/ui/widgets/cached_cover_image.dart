import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../core/services/cover_cache_service.dart';

class CachedCoverImage extends StatefulWidget {
  const CachedCoverImage({
    super.key,
    required this.url,
    required this.width,
    required this.height,
    this.borderRadius = 8,
    this.fallbackIcon = Icons.music_note_rounded,
    this.fallbackIconSize = 24,
    this.heroTag,
  });

  final String? url;
  final double width;
  final double height;
  final double borderRadius;
  final IconData fallbackIcon;
  final double fallbackIconSize;
  final Object? heroTag;

  @override
  State<CachedCoverImage> createState() => _CachedCoverImageState();
}

class _CachedCoverImageState extends State<CachedCoverImage> {
  Uint8List? _bytes;
  String? _loadedUrl;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant CachedCoverImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url) {
      _load();
    }
  }

  String _optimizeUrl(String raw) {
    if (raw.contains('music.126.net') && !raw.contains('param=')) {
      final sep = raw.contains('?') ? '&' : '?';
      return '$raw${sep}param=300y300';
    }
    return raw;
  }

  Future<void> _load() async {
    final raw = widget.url?.trim() ?? '';
    if (raw.isEmpty) {
      if (mounted) {
        setState(() {
          _bytes = null;
          _loadedUrl = null;
        });
      }
      return;
    }

    final url = _optimizeUrl(raw);
    final mem = CoverCacheService.instance.getFromMemory(url);
    if (mem != null) {
      if (mounted) {
        setState(() {
          _bytes = mem;
          _loadedUrl = url;
        });
      }
      return;
    }

    final fetched = await CoverCacheService.instance.fetchCover(url);
    if (!mounted) return;
    if ((widget.url?.trim() ?? '') == raw) {
      setState(() {
        _bytes = fetched;
        _loadedUrl = url;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final image = ClipRRect(
      borderRadius: BorderRadius.circular(widget.borderRadius),
      child: _bytes != null && _loadedUrl != null
          ? Image.memory(
              _bytes!,
              width: widget.width,
              height: widget.height,
              fit: BoxFit.cover,
              gaplessPlayback: true,
              errorBuilder: (_, _, _) => _fallback(scheme),
            )
          : _fallback(scheme),
    );
    final tag = widget.heroTag;
    return tag == null || MediaQuery.disableAnimationsOf(context)
        ? image
        : Hero(tag: tag, child: image);
  }

  Widget _fallback(ColorScheme scheme) {
    return Container(
      width: widget.width,
      height: widget.height,
      color: scheme.surfaceContainerHighest,
      child: Icon(
        widget.fallbackIcon,
        size: widget.fallbackIconSize,
        color: scheme.onSurfaceVariant,
      ),
    );
  }
}
