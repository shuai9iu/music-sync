import 'package:flutter/material.dart';

Future<T?> showDeviceDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
}) {
  final reduceMotion = MediaQuery.disableAnimationsOf(context);
  return showGeneralDialog<T>(
    context: context,
    barrierDismissible: barrierDismissible,
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    barrierColor: Colors.black54,
    transitionDuration: reduceMotion
        ? Duration.zero
        : const Duration(milliseconds: 230),
    pageBuilder: (context, _, _) => builder(context),
    transitionBuilder: (context, animation, _, child) {
      if (reduceMotion) return child;
      final progress = animation.drive(CurveTween(curve: Curves.easeOutCubic));
      return FadeTransition(
        opacity: progress,
        child: ScaleTransition(
          scale: Tween(begin: .965, end: 1.0).animate(progress),
          child: child,
        ),
      );
    },
  );
}
