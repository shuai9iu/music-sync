import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart' as mx;

import '../../app/ui_style.dart';

class Md3PillSegment<T> {
  const Md3PillSegment({
    required this.value,
    this.label = '',
    this.icon,
    this.tooltip,
    this.enabled = true,
  });

  final T value;
  final String label;
  final IconData? icon;
  final String? tooltip;
  final bool enabled;
}

/// Borderless Material 3 Expressive tonal pill switcher.
class Md3PillSwitcher<T> extends StatelessWidget {
  const Md3PillSwitcher({
    super.key,
    required this.segments,
    required this.selected,
    required this.onChanged,
    this.expanded = false,
    this.compact = false,
    this.duration = const Duration(milliseconds: 220),
    this.curve = Curves.easeOutCubic,
  });

  final List<Md3PillSegment<T>> segments;
  final T selected;
  final ValueChanged<T> onChanged;
  final bool expanded;
  final bool compact;
  final Duration duration;
  final Curve curve;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (AppUi.isMiuix(context)) {
      if (segments.every((segment) => segment.label.isEmpty)) {
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final segment in segments)
              Tooltip(
                message: segment.tooltip ?? '',
                child: mx.MiuixIconButton(
                  backgroundColor: selected == segment.value
                      ? scheme.primaryContainer
                      : null,
                  onPressed: segment.enabled
                      ? () => onChanged(segment.value)
                      : null,
                  child: Icon(
                    segment.icon,
                    size: 20,
                    color: selected == segment.value
                        ? scheme.onPrimaryContainer
                        : scheme.onSurfaceVariant,
                  ),
                ),
              ),
          ],
        );
      }
      final tabs = mx.MiuixTabRowWithContour(
        tabs: [for (final segment in segments) segment.label],
        selectedTabIndex: segments.indexWhere(
          (segment) => segment.value == selected,
        ),
        onTabSelected: (index) {
          final segment = segments[index];
          if (segment.enabled) onChanged(segment.value);
        },
        colors: mx.MiuixTabRowColors(
          backgroundColor: scheme.surfaceContainerHighest,
          contentColor: scheme.onSurfaceVariant,
          selectedBackgroundColor: scheme.surface,
          selectedContentColor: scheme.onSurface,
        ),
      );
      return expanded ? tabs : SizedBox(width: 260, child: tabs);
    }
    final row = Row(
      mainAxisSize: expanded ? MainAxisSize.max : MainAxisSize.min,
      children: [
        for (final seg in segments)
          if (expanded)
            Expanded(child: _buildItem(context, scheme, seg))
          else
            _buildItem(context, scheme, seg),
      ],
    );

    return Container(
      padding: EdgeInsets.all(compact ? 3 : 4),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(999),
      ),
      child: row,
    );
  }

  Widget _buildItem(
    BuildContext context,
    ColorScheme scheme,
    Md3PillSegment<T> seg,
  ) {
    final isSelected = seg.value == selected;
    final fgColor = !seg.enabled
        ? scheme.onSurface.withValues(alpha: 0.35)
        : (isSelected ? scheme.onSecondaryContainer : scheme.onSurfaceVariant);

    final child = Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: seg.enabled ? () => onChanged(seg.value) : null,
        borderRadius: BorderRadius.circular(999),
        child: AnimatedContainer(
          duration: duration,
          curve: curve,
          padding: EdgeInsets.symmetric(
            horizontal: seg.label.isEmpty || !compact
                ? 16
                : (expanded ? 6 : 14),
            vertical: compact ? 6 : 9,
          ),
          decoration: BoxDecoration(
            color: isSelected ? scheme.secondaryContainer : Colors.transparent,
            borderRadius: BorderRadius.circular(999),
            boxShadow: isSelected
                ? [
                    BoxShadow(
                      color: scheme.shadow.withValues(alpha: 0.06),
                      blurRadius: 6,
                      offset: const Offset(0, 2),
                    ),
                  ]
                : null,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (seg.icon != null)
                Icon(seg.icon, size: compact ? 18 : 18, color: fgColor),
              if (seg.label.isNotEmpty) ...[
                if (seg.icon != null) const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    seg.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: fgColor,
                      fontSize: compact ? 12.5 : 13.5,
                      fontWeight: isSelected
                          ? FontWeight.w600
                          : FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
    if (seg.tooltip != null && seg.tooltip!.isNotEmpty) {
      return Tooltip(message: seg.tooltip!, child: child);
    }
    return child;
  }
}
