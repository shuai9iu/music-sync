import 'package:flutter/material.dart';

import '../../app/ui_style.dart';
import 'ui_dialog.dart';

Future<T?> showDeviceDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
}) {
  if (AppUi.isMiuix(context)) {
    return showUiDialog<T>(
      context: context,
      builder: builder,
      barrierDismissible: barrierDismissible,
    );
  }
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

Future<void> showDeviceList({
  required BuildContext context,
  required String title,
  required IconData icon,
  required Widget Function(BuildContext, ScrollController?) content,
  required List<Widget> Function(BuildContext) actions,
}) {
  if (AppUi.isMiuix(context) || MediaQuery.sizeOf(context).width >= 600) {
    return showDeviceDialog<void>(
      context: context,
      builder: (ctx) => UiDialog(
        icon: Icon(icon),
        title: Text(title),
        content: content(ctx, null),
        actions: actions(ctx),
      ),
    );
  }
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (ctx) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: .76,
      minChildSize: .5,
      maxChildSize: .94,
      builder: (context, scroll) => SafeArea(
        child: Column(
          children: [
            ListTile(
              leading: Icon(icon),
              title: Text(
                title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(ctx).textTheme.titleMedium,
              ),
            ),
            Expanded(child: content(ctx, scroll)),
            Padding(
              padding: const EdgeInsets.all(8),
              child: Wrap(
                alignment: WrapAlignment.end,
                spacing: 4,
                children: actions(ctx),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
