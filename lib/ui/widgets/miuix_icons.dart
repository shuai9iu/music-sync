import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart' as mx;

/// Reuse the OS4 glyphs for shared actions without changing Material screens.
Widget miuixIcon(Icon icon, {Color? tint, double? size}) {
  const icons = mx.MiuixIcons.os4;
  final vector = switch (icon.icon) {
    Icons.keyboard_arrow_down_rounded => icons.chevronForward,
    Icons.download_rounded => icons.download,
    Icons.play_arrow_rounded => icons.play,
    Icons.pause_rounded => icons.pause,
    Icons.music_note_rounded => icons.music,
    Icons.queue_music_rounded => icons.playlist,
    Icons.folder_rounded ||
    Icons.folder_open_rounded ||
    Icons.folder_open_outlined ||
    Icons.folder_outlined ||
    Icons.folder_special_outlined ||
    Icons.folder_special_rounded => icons.folder,
    Icons.sd_storage_outlined ||
    Icons.headphones_rounded ||
    Icons.usb_rounded => icons.recordingTape,
    Icons.playlist_add_rounded || Icons.playlist_play_rounded => icons.playlist,
    Icons.library_music_rounded || Icons.music_note_outlined => icons.music,
    Icons.description_outlined || Icons.lyrics_outlined => icons.notes,
    Icons.open_in_new || Icons.open_in_new_rounded => icons.forward,
    Icons.chevron_right || Icons.chevron_right_rounded => icons.chevronForward,
    Icons.edit_outlined || Icons.edit_rounded => icons.edit,
    Icons.list_alt_rounded => icons.tasks,
    Icons.bookmark_outline => icons.addBookmark,
    Icons.bookmark_rounded => icons.favoritesFill,
    Icons.health_and_safety_outlined => icons.report,
    Icons.sync_rounded => icons.refresh,
    Icons.auto_delete_outlined => icons.delete,
    Icons.search => icons.search,
    Icons.storage_rounded => icons.backup,
    Icons.timer_outlined => icons.timer,
    Icons.graphic_eq_rounded => icons.music,
    Icons.create_new_folder_rounded => icons.addFolder,
    Icons.translate_rounded => icons.translate,
    Icons.sd_storage_rounded => icons.backup,
    Icons.inventory_2_rounded => icons.folder,
    Icons.swap_horiz_rounded => icons.replace,
    Icons.tune_rounded => icons.tune,
    Icons.low_priority_rounded => icons.sort,
    Icons.bug_report_outlined => icons.report,
    Icons.code_rounded => icons.link,
    Icons.more_vert_rounded => icons.more,
    Icons.refresh_rounded => icons.refresh,
    Icons.update_rounded || Icons.system_update_rounded => icons.update,
    Icons.delete_outline_rounded => icons.delete,
    Icons.copy_rounded => icons.copy,
    Icons.close_rounded => icons.close,
    Icons.info_outline_rounded => icons.info,
    Icons.help_outline_rounded => icons.help,
    Icons.arrow_back_rounded => icons.back,
    _ => null,
  };
  if (vector == null) return icon;
  final symbol = mx.MiuixIcon(
    vector: vector,
    tint: tint ?? icon.color,
    size: size ?? icon.size ?? 22,
    contentDescription: icon.semanticLabel,
  );
  return icon.icon == Icons.keyboard_arrow_down_rounded
      ? RotatedBox(quarterTurns: 1, child: symbol)
      : symbol;
}

/// Solid transport marks keep the same visual weight at both player sizes.
class MiuixPlaybackIcon extends StatelessWidget {
  const MiuixPlaybackIcon({
    super.key,
    required this.playing,
    required this.size,
    required this.color,
  });
  final bool playing;
  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: Size.square(size),
    painter: _PlaybackPainter(playing, color),
  );
}

class _PlaybackPainter extends CustomPainter {
  const _PlaybackPainter(this.playing, this.color);
  final bool playing;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = color;
    canvas.save();
    canvas.scale(size.width / 32, size.height / 32);
    if (playing) {
      for (final x in [6.5, 19.0]) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(x, 3, 6.5, 26),
            const Radius.circular(2.6),
          ),
          paint,
        );
      }
    } else {
      canvas.drawPath(
        Path()
          ..moveTo(7, 6)
          ..quadraticBezierTo(7, 1.5, 11, 3.8)
          ..lineTo(28, 13.5)
          ..quadraticBezierTo(32, 16, 28, 18.5)
          ..lineTo(11, 28.2)
          ..quadraticBezierTo(7, 30.5, 7, 26)
          ..close(),
        paint,
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_PlaybackPainter oldDelegate) =>
      oldDelegate.playing != playing || oldDelegate.color != color;
}

class MiuixSkipIcon extends StatelessWidget {
  const MiuixSkipIcon({
    super.key,
    required this.previous,
    this.size = 22,
    this.color,
  });

  final bool previous;
  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final ink = color ?? mx.MiuixTheme.of(context).colors.onSurface;
    return RotatedBox(
      quarterTurns: previous ? 2 : 0,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          MiuixPlaybackIcon(playing: false, size: size * .89, color: ink),
          Container(
            width: size * .13,
            height: size * .72,
            decoration: BoxDecoration(
              color: ink,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
        ],
      ),
    );
  }
}
