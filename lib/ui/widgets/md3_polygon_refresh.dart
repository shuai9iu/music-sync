import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart' as mx;

import '../../app/ui_style.dart';

class Md3PolygonRefreshIndicator extends StatefulWidget {
  const Md3PolygonRefreshIndicator({
    super.key,
    required this.onRefresh,
    required this.child,
    this.failed,
  });

  final Future<void> Function() onRefresh;
  final Widget child;
  final bool Function()? failed;

  @override
  State<Md3PolygonRefreshIndicator> createState() =>
      _Md3PolygonRefreshIndicatorState();
}

class _Md3PolygonRefreshIndicatorState extends State<Md3PolygonRefreshIndicator>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  RefreshIndicatorStatus? _status;
  bool _refreshing = false;
  bool _failed = false;

  Future<void> _refresh() async {
    if (_refreshing) return;
    setState(() {
      _refreshing = true;
      _failed = false;
    });
    try {
      await widget.onRefresh();
      if (mounted) _failed = widget.failed?.call() ?? false;
    } catch (_) {
      _failed = true;
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)
            ?.showSnackBar(const SnackBar(content: Text('刷新失败，请稍后重试')));
      }
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1800),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  bool get _visible =>
      _status == RefreshIndicatorStatus.drag ||
      _status == RefreshIndicatorStatus.armed ||
      _status == RefreshIndicatorStatus.snap ||
      _status == RefreshIndicatorStatus.refresh;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (AppUi.isMiuix(context)) {
      return mx.MiuixPullToRefresh(
        isRefreshing: _refreshing,
        onRefresh: _refresh,
        color: scheme.primary,
        refreshTexts: ['下拉刷新', '松开刷新', '正在刷新…', _failed ? '刷新失败' : '刷新完成'],
        refreshTextStyle: TextStyle(
          color: scheme.onSurfaceVariant,
          fontSize: 14,
        ),
        // Miuix listens for overscroll notifications. Bouncing physics
        // consumes those, while the Android stretch duplicates the header.
        child: ScrollConfiguration(
          behavior: ScrollConfiguration.of(context).copyWith(
            overscroll: false,
            physics: const ClampingScrollPhysics(
              parent: AlwaysScrollableScrollPhysics(),
            ),
          ),
          child: NotificationListener<OverscrollNotification>(
            onNotification: (event) => event.dragDetails == null,
            child: widget.child,
          ),
        ),
      );
    }
    return Stack(
      children: [
        RefreshIndicator.noSpinner(
          onRefresh: widget.onRefresh,
          onStatusChange: (status) {
            setState(() => _status = status);
            if (status == RefreshIndicatorStatus.refresh ||
                status == RefreshIndicatorStatus.armed) {
              if (!_controller.isAnimating) {
                _controller.repeat();
              }
            } else if (status == RefreshIndicatorStatus.done ||
                status == RefreshIndicatorStatus.canceled ||
                status == null) {
              _controller.stop();
            }
          },
          child: widget.child,
        ),
        Positioned(
          top: 12,
          left: 0,
          right: 0,
          child: IgnorePointer(
            child: Center(
              child: AnimatedScale(
                scale: _visible ? 1.0 : 0.0,
                duration: const Duration(milliseconds: 180),
                curve: Curves.easeOutBack,
                child: AnimatedOpacity(
                  opacity: _visible ? 1.0 : 0.0,
                  duration: const Duration(milliseconds: 150),
                  child: Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: scheme.primaryContainer,
                      shape: BoxShape.circle,
                      boxShadow: [
                        BoxShadow(
                          color: scheme.shadow.withValues(alpha: 0.16),
                          blurRadius: 8,
                          offset: const Offset(0, 3),
                        ),
                      ],
                    ),
                    child: AnimatedBuilder(
                      animation: _controller,
                      builder: (context, _) {
                        return CustomPaint(
                          painter: _Md3PolygonPainter(
                            progress: _controller.value,
                            color: scheme.primary,
                          ),
                        );
                      },
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _Md3PolygonPainter extends CustomPainter {
  _Md3PolygonPainter({required this.progress, required this.color});

  final double progress;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final baseR = size.width * 0.28;
    // Morph smoothly between 4-lobe clover, 6-petal scallop, and 8-point burst
    final phase = progress * 2 * math.pi;
    final lobes = 5 + (math.sin(phase) * 2).round().clamp(-1, 3);
    final amp = baseR * (0.14 + 0.08 * math.cos(phase * 2));

    final path = Path();
    const steps = 72;
    for (var i = 0; i <= steps; i++) {
      final theta = (i / steps) * 2 * math.pi;
      final r = baseR + amp * math.cos(lobes * theta);
      final angle = theta + phase;
      final pt = Offset(
        center.dx + r * math.cos(angle),
        center.dy + r * math.sin(angle),
      );
      if (i == 0) {
        path.moveTo(pt.dx, pt.dy);
      } else {
        path.lineTo(pt.dx, pt.dy);
      }
    }
    path.close();

    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.fill,
    );
  }

  @override
  bool shouldRepaint(covariant _Md3PolygonPainter oldDelegate) {
    return oldDelegate.progress != progress || oldDelegate.color != color;
  }
}

/// Keep short and empty states draggable without shifting their alignment.
Widget refreshPlaceholder(Widget child) => CustomScrollView(
  physics: const AlwaysScrollableScrollPhysics(),
  slivers: [SliverFillRemaining(hasScrollBody: false, child: child)],
);
