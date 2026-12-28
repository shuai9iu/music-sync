import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../app/ui_style.dart';
import '../../core/services/cover_cache_service.dart';
import 'miuix_icons.dart';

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
    this.shadow,
  });

  final String? url;
  final double width;
  final double height;
  final double borderRadius;
  final IconData fallbackIcon;
  final double fallbackIconSize;
  final Object? heroTag;
  final BoxShadow? shadow;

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
    final image = _CoverSurface(
      radius: widget.borderRadius,
      shadow: widget.shadow,
      iconSize: widget.fallbackIconSize,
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
        : Hero(
            tag: tag,
            transitionOnUserGestures: true,
            // ArtworkRoute already eases its controller, including the
            // continuation of an interrupted gesture.
            curve: Curves.linear,
            reverseCurve: Curves.linear,
            createRectTween: (begin, end) => RectTween(begin: begin, end: end),
            flightShuttleBuilder: _coverFlight,
            child: image,
          );
  }

  Widget _fallback(ColorScheme scheme) {
    final icon = Icon(
      widget.fallbackIcon,
      size: widget.fallbackIconSize,
      color: scheme.onSurfaceVariant,
    );
    return Container(
      width: widget.width,
      height: widget.height,
      color: scheme.surfaceContainerHighest,
      child: Center(child: AppUi.isMiuix(context) ? miuixIcon(icon) : icon),
    );
  }
}

class _CoverSurface extends StatelessWidget {
  const _CoverSurface({
    required this.radius,
    required this.shadow,
    required this.iconSize,
    required this.child,
  });
  final double radius;
  final BoxShadow? shadow;
  final double iconSize;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final corners = BorderRadius.circular(radius);
    final clipped = ClipRRect(borderRadius: corners, child: child);
    if (shadow == null) return clipped;
    return DecoratedBox(
      decoration: BoxDecoration(borderRadius: corners, boxShadow: [shadow!]),
      child: clipped,
    );
  }
}

Widget _coverFlight(
  BuildContext context,
  Animation<double> animation,
  HeroFlightDirection direction,
  BuildContext source,
  BuildContext destination,
) {
  final from = (source.widget as Hero).child as _CoverSurface;
  final to = (destination.widget as Hero).child as _CoverSurface;
  // Prefer a decoded image over an endpoint that is still loading.
  final face = from.child is Image ? from : to;
  return AnimatedBuilder(
    key: ValueKey(('cover-flight', (source.widget as Hero).tag)),
    animation: animation,
    child: face.child,
    builder: (context, child) {
      final t = direction == HeroFlightDirection.push
          ? animation.value
          : 1 - animation.value;
      final iconSize = from.iconSize + (to.iconSize - from.iconSize) * t;
      return _CoverSurface(
        radius: from.radius + (to.radius - from.radius) * t,
        shadow: BoxShadow.lerp(from.shadow, to.shadow, t),
        iconSize: iconSize,
        child: face.child is Image
            ? child!
            : ColoredBox(
                color: Theme.of(context).colorScheme.surfaceContainerHighest,
                child: Transform.scale(
                  scale: iconSize / face.iconSize,
                  child: child,
                ),
              ),
      );
    },
  );
}
