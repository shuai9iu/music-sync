import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:m3e_collection/m3e_collection.dart';
import 'package:material_new_shapes/material_new_shapes.dart';

/// A [ShapeBorder] driven by [RoundedPolygon] / [Morph] from `material_new_shapes`.
class ExpressivePolygonShapeBorder extends ShapeBorder {
  const ExpressivePolygonShapeBorder({
    required this.morph,
    required this.progress,
    this.rotation = 0.0,
  });

  final Morph morph;
  final double progress;
  final double rotation;

  @override
  EdgeInsetsGeometry get dimensions => EdgeInsets.zero;

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) =>
      getOuterPath(rect, textDirection: textDirection);

  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) {
    final unitPath = morph.toPath(progress: progress.clamp(0.0, 1.0));
    final matrix = Matrix4.identity()
      ..translateByDouble(rect.center.dx, rect.center.dy, 0.0, 1.0)
      ..rotateZ(rotation)
      ..scaleByDouble(rect.width, rect.height, 1.0, 1.0)
      ..translateByDouble(-0.5, -0.5, 0.0, 1.0);
    return unitPath.transform(matrix.storage);
  }

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {}

  @override
  ShapeBorder scale(double t) => this;
}

/// Material 3 Expressive morphing polygonal Play/Pause button.
class ExpressivePolygonPlayButton extends StatefulWidget {
  const ExpressivePolygonPlayButton({
    super.key,
    required this.size,
    required this.isPlaying,
    this.isLoading = false,
    required this.onPressed,
    this.backgroundColor,
    this.foregroundColor,
  });

  final double size;
  final bool isPlaying;
  final bool isLoading;
  final VoidCallback? onPressed;
  final Color? backgroundColor;
  final Color? foregroundColor;

  @override
  State<ExpressivePolygonPlayButton> createState() =>
      _ExpressivePolygonPlayButtonState();
}

class _ExpressivePolygonPlayButtonState
    extends State<ExpressivePolygonPlayButton> with TickerProviderStateMixin {
  late final Morph _morph = Morph(
    MaterialShapes.square,
    MaterialShapes.cookie9Sided,
  );
  late final AnimationController _morphCtrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 380),
    value: widget.isPlaying ? 1.0 : 0.0,
  );
  late final AnimationController _spinCtrl = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 18),
  );

  @override
  void initState() {
    super.initState();
    if (widget.isPlaying && !widget.isLoading) {
      _spinCtrl.repeat();
    }
  }

  @override
  void didUpdateWidget(covariant ExpressivePolygonPlayButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isPlaying != oldWidget.isPlaying) {
      if (widget.isPlaying) {
        _morphCtrl.forward();
      } else {
        _morphCtrl.reverse();
      }
    }
    if (widget.isPlaying && !widget.isLoading) {
      if (!_spinCtrl.isAnimating) _spinCtrl.repeat();
    } else {
      _spinCtrl.stop();
    }
  }

  @override
  void dispose() {
    _morphCtrl.dispose();
    _spinCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final bg = widget.backgroundColor ?? scheme.primary;
    final fg = widget.foregroundColor ?? scheme.onPrimary;

    return AnimatedBuilder(
      animation: Listenable.merge([_morphCtrl, _spinCtrl]),
      builder: (context, child) {
        final t = Curves.easeOutBack.transform(_morphCtrl.value).clamp(0.0, 1.0);
        final rot = _spinCtrl.value * math.pi * 2;
        final shape = ExpressivePolygonShapeBorder(
          morph: _morph,
          progress: t,
          rotation: rot * t,
        );
        return Material(
          color: bg,
          shape: shape,
          clipBehavior: Clip.antiAlias,
          elevation: widget.isPlaying ? 2 : 0,
          child: InkWell(
            onTap: widget.isLoading ? null : widget.onPressed,
            customBorder: shape,
            child: SizedBox(
              width: widget.size,
              height: widget.size,
              child: child,
            ),
          ),
        );
      },
      child: Center(
        child: widget.isLoading
            ? LoadingIndicatorM3E(
                color: fg,
                constraints: BoxConstraints.tight(
                  Size(widget.size * 0.45, widget.size * 0.45),
                ),
              )
            : Icon(
                widget.isPlaying
                    ? Icons.pause_rounded
                    : Icons.play_arrow_rounded,
                size: widget.size * 0.50,
                color: fg,
              ),
      ),
    );
  }
}

/// Material 3 Expressive segmented list group:
/// outer corners 24dp, inner corners 6dp, 3dp gaps, zero hairline borders.
class ExpressiveSegmentedGroup extends StatelessWidget {
  const ExpressiveSegmentedGroup({
    super.key,
    required this.children,
    this.outerRadius = 24.0,
    this.innerRadius = 6.0,
    this.gap = 3.0,
    this.color,
  });

  final List<Widget> children;
  final double outerRadius;
  final double innerRadius;
  final double gap;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    if (children.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final bg = color ??
        (theme.brightness == Brightness.light
            ? scheme.surfaceContainerLowest
            : scheme.surfaceContainerHigh);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < children.length; i++) ...[
          if (i > 0) SizedBox(height: gap),
          Material(
            color: bg,
            clipBehavior: Clip.antiAlias,
            shape: RoundedRectangleBorder(
              borderRadius: _radiusFor(i, children.length),
            ),
            child: children[i],
          ),
        ],
      ],
    );
  }

  BorderRadius _radiusFor(int index, int count) {
    if (count == 1) {
      return BorderRadius.circular(outerRadius);
    }
    if (index == 0) {
      return BorderRadius.vertical(
        top: Radius.circular(outerRadius),
        bottom: Radius.circular(innerRadius),
      );
    }
    if (index == count - 1) {
      return BorderRadius.vertical(
        top: Radius.circular(innerRadius),
        bottom: Radius.circular(outerRadius),
      );
    }
    return BorderRadius.circular(innerRadius);
  }
}
