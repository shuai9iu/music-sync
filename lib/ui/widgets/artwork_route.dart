import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';

/// Keep the page and the cover on one clock. The route supplies the easing
/// for taps and releases, while an active Android gesture supplies position.
class ArtworkRoute extends MaterialPageRoute<void> {
  ArtworkRoute({
    required BuildContext context,
    required super.builder,
    this.canPreviewBack,
  }) : _reduceMotion = MediaQuery.disableAnimationsOf(context),
       _android = Theme.of(context).platform == TargetPlatform.android,
       _ios = Theme.of(context).platform == TargetPlatform.iOS,
       super(allowSnapshotting: false);

  final bool Function()? canPreviewBack;
  final bool _reduceMotion;
  final bool _android;
  final bool _ios;
  final _sample = Stopwatch();
  double _velocity = 0;

  @override
  Duration get transitionDuration =>
      _reduceMotion ? Duration.zero : const Duration(milliseconds: 500);

  @override
  Duration get reverseTransitionDuration =>
      _reduceMotion ? Duration.zero : const Duration(milliseconds: 400);

  // Keep the source row stationary, including inside the discovery Navigator.
  @override
  bool canTransitionFrom(TransitionRoute<dynamic> previousRoute) =>
      _ios && super.canTransitionFrom(previousRoute);

  @override
  DelegatedTransitionBuilder? get delegatedTransition =>
      _ios ? super.delegatedTransition : null;

  @override
  bool get popGestureEnabled =>
      !_reduceMotion &&
      (canPreviewBack?.call() ?? true) &&
      super.popGestureEnabled;

  @override
  Simulation? createSimulation({required bool forward}) =>
      _reduceMotion || _ios ? null : _spring(forward ? 1 : 0);

  SpringSimulation _spring(double end) {
    final start = controller!.value;
    final distance = end - start;
    final releasing = popGestureInProgress;
    final frequency = releasing
        ? 29.0
        : end == 1
        ? 18.0
        : 22.0;
    // Critical damping and a bounded release velocity keep the flight inside
    // both endpoints, even on a fast reversal just before the finger lifts.
    final speed = releasing && _sample.elapsedMilliseconds < 90
        ? (_velocity * distance.sign).clamp(0.0, distance.abs() * frequency)
        : 0.0;
    return SpringSimulation(
      SpringDescription.withDampingRatio(
        mass: 1,
        stiffness: frequency * frequency,
        ratio: 1,
      ),
      start,
      end,
      speed * distance.sign,
      snapToEnd: true,
      tolerance: const Tolerance(distance: .0006, velocity: .012),
    );
  }

  @override
  void handleStartBackGesture({double progress = 1}) {
    _velocity = 0;
    _sample
      ..reset()
      ..start();
    super.handleStartBackGesture(progress: 1);
    if (progress != 1) handleUpdateBackGestureProgress(progress: progress);
  }

  @override
  void handleUpdateBackGestureProgress({required double progress}) {
    if (!isCurrent) return;
    // Reaching zero marks a route dismissed. Wait for the system's commit.
    final position = progress.clamp(.0001, 1.0);
    final seconds =
        _sample.elapsedMicroseconds / Duration.microsecondsPerSecond;
    if (seconds > .001) {
      _velocity =
          .65 * ((position - controller!.value) / seconds) + .35 * _velocity;
    }
    _sample.reset();
    super.handleUpdateBackGestureProgress(progress: position);
  }

  @override
  void handleCommitBackGesture() => _settle(commit: true);

  @override
  void handleCancelBackGesture() => _settle(commit: false);

  void _settle({required bool commit}) {
    final nav = navigator;
    final motion = controller;
    if (nav == null || motion == null || !nav.userGestureInProgress) return;
    if (isCurrent) {
      if (commit && popDisposition != RoutePopDisposition.doNotPop) {
        // didPop runs createSimulation from the current value. The default
        // Android commit would restart the reverse animation from 1.
        nav.pop();
      } else if (!motion.isCompleted) {
        motion.animateWith(_spring(1));
      }
    }
    _sample.stop();
    if (!motion.isAnimating) {
      nav.didStopUserGesture();
      return;
    }
    void finished(AnimationStatus status) {
      if (status.isAnimating) return;
      motion.removeStatusListener(finished);
      nav.didStopUserGesture();
    }

    motion.addStatusListener(finished);
  }

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (_reduceMotion) return child;
    if (_ios) {
      return super.buildTransitions(
        context,
        animation,
        secondaryAnimation,
        child,
      );
    }
    final surface = Theme.of(context).scaffoldBackgroundColor;
    final travel = math.min(40.0, MediaQuery.sizeOf(context).height * .045);
    final page = AnimatedBuilder(
      animation: animation,
      child: child,
      builder: (context, child) {
        final t = animation.value;
        final rest = 1 - t;
        // Let the two sets of text fade through the surface, while the
        // shared cover stays fully opaque in the navigator overlay.
        const backdrop = Interval(0, .58, curve: Curves.easeInOut);
        const content = Interval(.36, 1, curve: Curves.easeInOut);
        return Stack(
          fit: StackFit.expand,
          children: [
            ColoredBox(color: surface.withValues(alpha: backdrop.transform(t))),
            Transform.translate(
              offset: Offset(0, travel * rest),
              child: Transform.scale(
                scale: 1 - rest * .055,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(28 * rest),
                  child: Opacity(opacity: content.transform(t), child: child),
                ),
              ),
            ),
          ],
        );
      },
    );
    return _android ? _AndroidArtworkBack(route: this, child: page) : page;
  }
}

class _AndroidArtworkBack extends StatefulWidget {
  const _AndroidArtworkBack({required this.route, required this.child});
  final ArtworkRoute route;
  final Widget child;

  @override
  State<_AndroidArtworkBack> createState() => _AndroidArtworkBackState();
}

class _AndroidArtworkBackState extends State<_AndroidArtworkBack>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  bool handleStartBackGesture(PredictiveBackEvent backEvent) {
    final route = widget.route;
    if ((backEvent.isButtonEvent && backEvent.progress == 0) ||
        !route.isCurrent ||
        !route.popGestureEnabled ||
        route.popGestureInProgress) {
      return false;
    }
    route.handleStartBackGesture(progress: 1 - backEvent.progress);
    return true;
  }

  @override
  void handleUpdateBackGestureProgress(PredictiveBackEvent event) => widget
      .route
      .handleUpdateBackGestureProgress(progress: 1 - event.progress);

  @override
  void handleCancelBackGesture() => widget.route.handleCancelBackGesture();

  @override
  void handleCommitBackGesture() => widget.route.handleCommitBackGesture();

  @override
  Widget build(BuildContext context) => widget.child;
}
