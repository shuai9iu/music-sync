import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart' as mx;

import '../../app/ui_style.dart';
import 'adaptive_controls.dart';

/// Use the same route for all Miuix dialogs. The panel animates in its own
/// bounds so the compact sheet travels only its height.
Future<T?> showUiDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
  AnimationStyle? animationStyle,
}) {
  if (!AppUi.isMiuix(context)) {
    return showDialog<T>(
      context: context,
      barrierDismissible: barrierDismissible,
      animationStyle: animationStyle,
      builder: builder,
    );
  }
  return Navigator.of(context, rootNavigator: true).push(
    _MiuixDialogRoute<T>(
      context: context,
      builder: builder,
      barrierDismissible: barrierDismissible,
    ),
  );
}

class _MiuixDialogRoute<T> extends RawDialogRoute<T> {
  _MiuixDialogRoute({
    required BuildContext context,
    required WidgetBuilder builder,
    required super.barrierDismissible,
  }) : super(
         barrierLabel: MaterialLocalizations.of(context)
             .modalBarrierDismissLabel,
         barrierColor: mx.MiuixTheme.of(context).colors.windowDimming,
         traversalEdgeBehavior: TraversalEdgeBehavior.closedLoop,
         transitionDuration: MediaQuery.disableAnimationsOf(context)
             ? Duration.zero
             : mx.MiuixPopupDefaults.dialogDimEnter.duration,
         pageBuilder: (ctx, _, _) => builder(ctx),
         transitionBuilder: (_, _, _, child) => child,
       );

  @override
  Duration get reverseTransitionDuration => transitionDuration == Duration.zero
      ? Duration.zero
      : mx.MiuixPopupDefaults.smallDialogExit.duration;

  late final CurvedAnimation motion;

  @override
  void install() {
    super.install();
    motion = CurvedAnimation(
      parent: animation!,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
  }

  @override
  void dispose() {
    motion.dispose();
    super.dispose();
  }
}

Widget _animatePanel(BuildContext context, bool compact, Widget panel) {
  final route = ModalRoute.of(context);
  if (route is! _MiuixDialogRoute ||
      route.transitionDuration == Duration.zero) {
    return panel;
  }
  final transition = compact
      ? mx.MiuixPopupDefaults.smallDialogEnter
      : mx.MiuixPopupDefaults.largeDialogEnter;
  final animated = transition.build(context, route.motion, panel);
  // Hide the bottom safe area gap at the start and end of the slide.
  if (!compact) return animated;
  return FadeTransition(
    opacity: route.motion.drive(CurveTween(curve: const Interval(0, .35))),
    child: animated,
  );
}

/// The route owns dismissal, focus, the scrim and the return value. Use one
/// Miuix surface inside that route, without a second overlay or Material dialog.
class UiDialog extends StatelessWidget {
  const UiDialog({
    super.key,
    required this.title,
    required this.content,
    this.icon,
    this.actions = const [],
    this.scrollable = false,
    this.constraints,
    this.insetPadding,
  });

  final Widget title;
  final Widget content;
  final Widget? icon;
  final List<Widget> actions;
  final bool scrollable;
  final BoxConstraints? constraints;
  final EdgeInsets? insetPadding;

  @override
  Widget build(BuildContext context) {
    if (!AppUi.isMiuix(context)) {
      return AlertDialog(
        title: title,
        icon: icon,
        content: content,
        actions: actions,
        scrollable: scrollable,
        constraints: constraints,
        insetPadding: insetPadding,
      );
    }

    final theme = mx.MiuixTheme.of(context);
    final colors = theme.colors;
    final media = MediaQuery.of(context);
    final compact = media.size.width < 600 && media.size.height >= 480;
    final margin = mx.MiuixDialogDefaults.outsideMargin;
    final padding = media.size.width < 380
        ? 16.0
        : mx.MiuixDialogDefaults.insideMargin.width;
    final bodyWidth = content is SizedBox ? (content as SizedBox).width : null;
    final width = (bodyWidth == null || !bodyWidth.isFinite)
        ? mx.MiuixDialogDefaults.maxWidth
        : (bodyWidth + padding * 2).clamp(
            mx.MiuixDialogDefaults.maxWidth,
            780.0,
          );
    final panel = theme.brightness == Brightness.light
        ? colors.background
        : colors.surfaceContainer;
    final radius = mx.MiuixDialogDefaults.cornerRadius;

    return SafeArea(
      child: AnimatedPadding(
        padding:
            media.viewInsets +
            EdgeInsets.symmetric(
              horizontal: margin.width,
              vertical: margin.height,
            ),
        duration: media.disableAnimations
            ? Duration.zero
            : const Duration(milliseconds: 150),
        child: MediaQuery.removeViewInsets(
          context: context,
          removeBottom: true,
          child: Align(
            alignment: compact ? Alignment.bottomCenter : Alignment.center,
            child: _animatePanel(
              context,
              compact,
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: math.min(
                    width,
                    constraints?.maxWidth ?? double.infinity,
                  ),
                  maxHeight: constraints?.maxHeight ?? double.infinity,
                ),
                child: mx.MiuixCard(
                  cornerRadius: radius,
                  colors: mx.MiuixCardColors(
                    color: panel,
                    contentColor: colors.onSurface,
                  ),
                  child: Material(
                    type: MaterialType.transparency,
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(padding, 22, padding, 18),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (icon != null && icon is! Icon)
                            Center(child: icon),
                          Semantics(
                            namesRoute: true,
                            header: true,
                            child: DefaultTextStyle.merge(
                              style: theme.textStyles.title3.copyWith(
                                color: colors.onSurface,
                                fontWeight: FontWeight.w600,
                              ),
                              textAlign: TextAlign.center,
                              child: title,
                            ),
                          ),
                          const SizedBox(height: 16),
                          Flexible(
                            child: DefaultTextStyle.merge(
                              style: theme.textStyles.body1.copyWith(
                                color: colors.onSurfaceVariantSummary,
                              ),
                              child: scrollable
                                  ? SingleChildScrollView(child: content)
                                  : content,
                            ),
                          ),
                          if (actions.isNotEmpty) ...[
                            const SizedBox(height: 18),
                            _DialogActions(actions: actions),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DialogActions extends StatelessWidget {
  const _DialogActions({required this.actions});
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, bounds) {
        final columns = math.min(
          actions.length,
          bounds.maxWidth >= 390 ? 3 : 2,
        );
        const gap = 10.0;
        final width = (bounds.maxWidth - gap * (columns - 1)) / columns;
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          alignment: WrapAlignment.center,
          children: [
            for (final (index, action) in actions.indexed)
              SizedBox(
                width:
                    index == actions.length - 1 && actions.length % columns == 1
                    ? bounds.maxWidth
                    : width,
                child: action is ButtonStyleButton
                    ? action.forUi(
                        context,
                        primary: action is FilledButton || actions.length == 1,
                      )
                    : action,
              ),
          ],
        );
      },
    );
  }
}
