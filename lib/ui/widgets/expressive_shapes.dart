import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart' as mx;
import 'package:m3e_collection/m3e_collection.dart';

import '../../app/ui_style.dart';
import 'miuix_icons.dart';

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
    extends State<ExpressivePolygonPlayButton>
    with TickerProviderStateMixin {
  late final Morph _morph = Morph(
    MaterialShapes.cookie6Sided,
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
  void didChangeDependencies() {
    super.didChangeDependencies();
    _animate();
  }

  @override
  void didUpdateWidget(covariant ExpressivePolygonPlayButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    _animate();
  }

  void _animate() {
    if (AppUi.isMiuix(context) || MediaQuery.disableAnimationsOf(context)) {
      _spinCtrl.stop();
      _morphCtrl.value = widget.isPlaying ? 1 : 0;
      return;
    }
    if (widget.isPlaying && !_morphCtrl.isForwardOrCompleted) {
      _morphCtrl.forward();
    } else if (!widget.isPlaying && _morphCtrl.isForwardOrCompleted) {
      _morphCtrl.reverse();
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
    final targetSize = math.max(widget.size, 48.0);

    if (AppUi.isMiuix(context)) {
      return Semantics(
        label: widget.isPlaying ? '暂停' : '播放',
        child: mx.MiuixIconButton(
          minWidth: targetSize,
          minHeight: targetSize,
          cornerRadius: targetSize / 2,
          backgroundColor: bg,
          onPressed: widget.isLoading ? null : widget.onPressed,
          child: widget.isLoading
              ? mx.MiuixInfiniteProgressIndicator(size: 24, color: fg)
              : MiuixPlaybackIcon(
                  playing: widget.isPlaying,
                  size: widget.size * .5,
                  color: fg,
                ),
        ),
      );
    }
    return Semantics(
      button: true,
      enabled: !widget.isLoading && widget.onPressed != null,
      label: widget.isPlaying ? '暂停' : '播放',
      child: SizedBox(
        width: targetSize,
        height: targetSize,
        child: Center(
          child: RepaintBoundary(
            child: AnimatedBuilder(
              animation: Listenable.merge([_morphCtrl, _spinCtrl]),
              builder: (context, child) {
                final reduceMotion = MediaQuery.disableAnimationsOf(context);
                final t = reduceMotion
                    ? (widget.isPlaying ? 1.0 : 0.0)
                    : Curves.easeOutBack
                          .transform(_morphCtrl.value)
                          .clamp(0.0, 1.0);
                final rot = reduceMotion ? 0.0 : _spinCtrl.value * math.pi * 2;
                final shape = ExpressivePolygonShapeBorder(
                  morph: _morph,
                  progress: t,
                  rotation: rot * t,
                );
                return Material(
                  // Only the explicit polygon morph should interpolate the shape.
                  animationDuration: Duration.zero,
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
            ),
          ),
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
    this.outerRadius = 20.0,
    this.innerRadius = 6.0,
    this.gap = 2.0,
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
    if (AppUi.isMiuix(context)) {
      return mx.MiuixCard(
        child: Material(
          type: MaterialType.transparency,
          shape: const mx.MiuixSquircleBorder(cornerRadius: 16),
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: children,
          ),
        ),
      );
    }
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final bg =
        color ??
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

/// Material 3 Expressive wavy media seek slider (animated sine-wave active track
/// when playing, flattens when paused, vertical pill thumb, and end stop dot).
class WavySeekSlider extends StatefulWidget {
  const WavySeekSlider({
    super.key,
    required this.value,
    required this.max,
    required this.isPlaying,
    required this.onChanged,
  });

  final double value;
  final double max;
  final bool isPlaying;
  final ValueChanged<double> onChanged;

  @override
  State<WavySeekSlider> createState() => _WavySeekSliderState();
}

class _WavySeekSliderState extends State<WavySeekSlider>
    with TickerProviderStateMixin {
  late final AnimationController _phaseCtrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1400),
  );
  late final AnimationController _ampCtrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 260),
    value: widget.isPlaying ? 1.0 : 0.0,
  );
  bool _dragging = false;
  double? _dragFraction;

  @override
  void initState() {
    super.initState();
    if (widget.isPlaying) {
      _phaseCtrl.repeat();
    }
  }

  @override
  void didUpdateWidget(covariant WavySeekSlider oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isPlaying != oldWidget.isPlaying) {
      if (widget.isPlaying) {
        _ampCtrl.forward();
        if (!_phaseCtrl.isAnimating) _phaseCtrl.repeat();
      } else {
        _ampCtrl.reverse();
        _phaseCtrl.stop();
      }
    }
  }

  @override
  void dispose() {
    _phaseCtrl.dispose();
    _ampCtrl.dispose();
    super.dispose();
  }

  void _seekFromLocalDx(double dx, double width) {
    const pad = 10.0;
    final usable = (width - pad * 2).clamp(1.0, double.infinity);
    final frac = ((dx - pad) / usable).clamp(0.0, 1.0);
    setState(() => _dragFraction = frac);
    widget.onChanged(frac * (widget.max > 0 ? widget.max : 1.0));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final safeMax = widget.max > 0 ? widget.max : 1.0;
    final frac = _dragFraction ?? (widget.value / safeMax).clamp(0.0, 1.0);

    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (d) => _seekFromLocalDx(d.localPosition.dx, w),
          onTapUp: (_) => setState(() => _dragFraction = null),
          onHorizontalDragStart: (d) {
            setState(() => _dragging = true);
            _seekFromLocalDx(d.localPosition.dx, w);
          },
          onHorizontalDragUpdate: (d) =>
              _seekFromLocalDx(d.localPosition.dx, w),
          onHorizontalDragEnd: (_) {
            setState(() {
              _dragging = false;
              _dragFraction = null;
            });
          },
          onHorizontalDragCancel: () {
            setState(() {
              _dragging = false;
              _dragFraction = null;
            });
          },
          child: SizedBox(
            height: 36,
            width: double.infinity,
            child: AnimatedBuilder(
              animation: Listenable.merge([_phaseCtrl, _ampCtrl]),
              builder: (context, _) {
                return CustomPaint(
                  painter: _WavySeekPainter(
                    fraction: frac,
                    phase: _phaseCtrl.value * math.pi * 2,
                    amplitude:
                        3.2 * Curves.easeOutCubic.transform(_ampCtrl.value),
                    activeColor: scheme.primary,
                    trackColor: scheme.surfaceContainerHighest,
                    dragging: _dragging,
                  ),
                );
              },
            ),
          ),
        );
      },
    );
  }
}

class _WavySeekPainter extends CustomPainter {
  _WavySeekPainter({
    required this.fraction,
    required this.phase,
    required this.amplitude,
    required this.activeColor,
    required this.trackColor,
    required this.dragging,
  });

  final double fraction;
  final double phase;
  final double amplitude;
  final Color activeColor;
  final Color trackColor;
  final bool dragging;

  @override
  void paint(Canvas canvas, Size size) {
    const pad = 10.0;
    const gap = 7.0;
    const strokeW = 4.0;
    final cy = size.height / 2;
    final left = pad;
    final right = math.max(left + 1, size.width - pad);
    final thumbX = left + (right - left) * fraction;

    // 1. Inactive flat track (after thumb gap)
    final trackStart = thumbX + gap;
    if (trackStart < right) {
      final trackPaint = Paint()
        ..color = trackColor
        ..strokeWidth = strokeW
        ..strokeCap = StrokeCap.round
        ..style = PaintingStyle.stroke;
      canvas.drawLine(Offset(trackStart, cy), Offset(right, cy), trackPaint);
    }

    // Stop dot at right end
    canvas.drawCircle(Offset(right, cy), 2.2, Paint()..color = activeColor);

    // 2. Active wavy track (before thumb gap)
    final activeEnd = math.max(left, thumbX - gap);
    if (activeEnd > left + 1) {
      final activePaint = Paint()
        ..color = activeColor
        ..strokeWidth = strokeW
        ..strokeCap = StrokeCap.round
        ..style = PaintingStyle.stroke;

      if (amplitude <= 0.1) {
        canvas.drawLine(Offset(left, cy), Offset(activeEnd, cy), activePaint);
      } else {
        final path = Path();
        const wavelength = 24.0;
        const step = 2.0;
        for (var x = left; x <= activeEnd; x += step) {
          final dist = x - left;
          // Taper wave smoothly at both ends
          final edgeFade = math
              .min(1.0, math.min(dist / 8.0, (activeEnd - x) / 8.0))
              .clamp(0.0, 1.0);
          final y =
              cy +
              math.sin((dist / wavelength) * math.pi * 2 - phase) *
                  amplitude *
                  edgeFade;
          if (x == left) {
            path.moveTo(x, y);
          } else {
            path.lineTo(x, y);
          }
        }
        path.lineTo(activeEnd, cy);
        canvas.drawPath(path, activePaint);
      }
    }

    // 3. Expressive vertical pill thumb handle
    final thumbW = dragging ? 6.0 : 4.5;
    final thumbH = dragging ? 26.0 : 22.0;
    final thumbRect = RRect.fromRectAndRadius(
      Rect.fromCenter(
        center: Offset(thumbX, cy),
        width: thumbW,
        height: thumbH,
      ),
      Radius.circular(thumbW / 2),
    );
    canvas.drawRRect(thumbRect, Paint()..color = activeColor);
  }

  @override
  bool shouldRepaint(covariant _WavySeekPainter old) =>
      old.fraction != fraction ||
      old.phase != phase ||
      old.amplitude != amplitude ||
      old.activeColor != activeColor ||
      old.trackColor != trackColor ||
      old.dragging != dragging;
}
