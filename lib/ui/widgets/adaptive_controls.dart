import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart' as mx;
import 'package:m3e_collection/m3e_collection.dart';

import '../../app/ui_style.dart';
import 'miuix_icons.dart';

/// Keep the original Material widgets (including their keys and behavior)
/// for MD3. Only the visual control changes in Miuix mode.
extension AdaptiveCard on Card {
  Widget forUi(BuildContext context) {
    if (!AppUi.isMiuix(context)) return this;
    final c = mx.MiuixTheme.of(context).colors;
    return Padding(
      key: key,
      padding: margin ?? const EdgeInsets.all(4),
      child: mx.MiuixCard(
        colors: mx.MiuixCardColors(
          color: color ?? c.surfaceContainer,
          contentColor: c.onSurfaceContainer,
        ),
        // Ink, ListTile and ExpansionTile need a local Material surface.
        child: Material(
          type: MaterialType.transparency,
          shape: const mx.MiuixSquircleBorder(cornerRadius: 16),
          clipBehavior: Clip.antiAlias,
          child: child,
        ),
      ),
    );
  }
}

String? _plainText(Widget? widget) => widget is Text ? widget.data : null;

extension AdaptiveSwitch on SwitchListTile {
  Widget forUi(BuildContext context) {
    if (!AppUi.isMiuix(context)) return this;
    final label = _plainText(title);
    final summary = _plainText(subtitle);
    if (label == null || (subtitle != null && summary == null)) return this;
    return mx.MiuixSwitchPreference(
      key: key,
      title: label,
      summary: summary,
      startAction: secondary is Icon ? miuixIcon(secondary as Icon) : secondary,
      value: value,
      enabled: onChanged != null,
      onChanged: onChanged ?? (_) {},
      insideMargin: contentPadding == EdgeInsets.zero
          ? const EdgeInsets.symmetric(vertical: 8)
          : contentPadding?.resolve(Directionality.of(context)) ??
                const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
    );
  }
}

extension AdaptiveArrow on ListTile {
  Widget asPreference(BuildContext context) {
    if (!AppUi.isMiuix(context)) return this;
    final label = _plainText(title);
    final summary = _plainText(subtitle);
    if (label == null || (subtitle != null && summary == null)) return this;
    return mx.MiuixArrowPreference(
      key: key,
      title: label,
      summary: summary,
      startAction: leading is Icon ? miuixIcon(leading as Icon) : leading,
      onClick: onTap,
      enabled: enabled,
    );
  }
}

extension AdaptiveChip on ChoiceChip {
  Widget forUi(BuildContext context) {
    if (!AppUi.isMiuix(context)) return this;
    final c = mx.MiuixTheme.of(context).colors;
    return Semantics(
      selected: selected,
      child: mx.MiuixButton(
        key: key,
        minHeight: 36,
        cornerRadius: 12,
        insideMargin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        colors: selected
            ? mx.MiuixButtonDefaults.buttonColorsPrimary(context)
            : null,
        onPressed: onSelected == null ? null : () => onSelected!(!selected),
        child: avatar == null
            ? label
            : Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconTheme.merge(
                    data: IconThemeData(
                      color: selected ? c.onPrimary : c.onSurface,
                      size: 18,
                    ),
                    child: avatar!,
                  ),
                  const SizedBox(width: 6),
                  label,
                ],
              ),
      ),
    );
  }
}

extension AdaptiveAction on ButtonM3E {
  Widget forUi(BuildContext context) {
    if (!AppUi.isMiuix(context)) return this;
    final primary = style == ButtonM3EStyle.filled || selected;
    final callback = toggleable && onSelectedChange != null
        ? () => onSelectedChange!(!selected)
        : onPressed;
    return _miuixButton(
      context,
      key: key,
      callback: enabled ? callback : null,
      primary: primary,
      height: size == ButtonM3ESize.md ? 48 : 40,
      child: icon == null
          ? label
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                icon is Icon ? miuixIcon(icon as Icon, size: 20) : icon!,
                const SizedBox(width: 6),
                Flexible(child: label),
              ],
            ),
    );
  }
}

extension AdaptiveMaterialAction on ButtonStyleButton {
  Widget forUi(BuildContext context, {bool primary = false}) {
    if (!AppUi.isMiuix(context) || child == null) return this;
    return _miuixButton(
      context,
      key: key,
      callback: onPressed,
      primary: primary,
      child: child!,
    );
  }
}

Widget _miuixButton(
  BuildContext context, {
  Key? key,
  required VoidCallback? callback,
  required bool primary,
  required Widget child,
  double height = 40,
}) {
  final colors = primary
      ? mx.MiuixButtonDefaults.buttonColorsPrimary(context)
      : mx.MiuixButtonDefaults.buttonColors(context);
  return mx.MiuixButton(
    key: key,
    onPressed: callback,
    colors: colors,
    minHeight: height,
    insideMargin: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
    child: IconTheme.merge(
      data: IconThemeData(
        color: callback != null
            ? colors.contentColor
            : colors.disabledContentColor,
        size: 20,
      ),
      child: child,
    ),
  );
}

extension AdaptiveIconAction on IconButtonM3E {
  Widget forUi(BuildContext context) {
    if (!AppUi.isMiuix(context)) return this;
    final c = mx.MiuixTheme.of(context).colors;
    final selected = isSelected == true;
    final glyph = selected ? selectedIcon ?? icon : icon;
    final data = glyph is Icon ? glyph.icon : null;
    final ink = onPressed == null
        ? c.disabledOnSurface
        : selected
        ? c.primary
        : c.onSurface;
    final dimension = size == IconButtonM3ESize.xs ? 20.0 : 24.0;
    final button = mx.MiuixIconButton(
      key: key,
      onPressed: onPressed,
      child: IconTheme.merge(
        data: IconThemeData(size: dimension, color: ink),
        child:
            data == Icons.skip_next_rounded ||
                data == Icons.skip_previous_rounded
            ? MiuixSkipIcon(
                previous: data == Icons.skip_previous_rounded,
                size: 27,
                color: ink,
              )
            : glyph is Icon
            ? miuixIcon(glyph, tint: ink, size: dimension)
            : glyph,
      ),
    );
    return Semantics(
      selected: isSelected,
      child: tooltip == null
          ? button
          : Tooltip(message: tooltip!, child: button),
    );
  }
}

class UiLoadingIndicator extends StatelessWidget {
  const UiLoadingIndicator({
    super.key,
    this.size = 36,
    this.expressive = false,
  });
  final double size;
  final bool expressive;

  @override
  Widget build(BuildContext context) {
    if (AppUi.isMiuix(context)) {
      return mx.MiuixInfiniteProgressIndicator(size: size);
    }
    return SizedBox.square(
      dimension: size,
      child: expressive
          ? LoadingIndicatorM3E(
              constraints: BoxConstraints.tight(Size.square(size)),
            )
          : CircularProgressIndicator(strokeWidth: size < 24 ? 2 : 4),
    );
  }
}

extension AdaptiveLinearProgress on LinearProgressIndicator {
  Widget forUi(BuildContext context) => AppUi.isMiuix(context)
      ? mx.MiuixLinearProgressIndicator(progress: value)
      : this;
}

extension AdaptiveProgress on LinearProgressIndicatorM3E {
  Widget forUi(BuildContext context) => AppUi.isMiuix(context)
      ? mx.MiuixLinearProgressIndicator(progress: value)
      : this;
}

extension AdaptiveSlider on SliderM3E {
  Widget forUi(BuildContext context) => AppUi.isMiuix(context)
      ? SizedBox(
          width: double.infinity,
          child: mx.MiuixSlider(
            value: value,
            min: min,
            max: max,
            steps: divisions == null ? 0 : divisions! - 1,
            onValueChanged: onChanged,
          ),
        )
      : this;
}

extension AdaptiveAppBar on AppBar {
  PreferredSizeWidget forUi(BuildContext context, {String? heading}) {
    if (!AppUi.isMiuix(context)) return this;
    final label = heading ?? _plainText(title);
    if (label == null) return this;
    final back =
        automaticallyImplyLeading && (ModalRoute.of(context)?.canPop ?? false);
    return PreferredSize(
      preferredSize: const Size.fromHeight(
        mx.MiuixTopAppBarDefaults.smallTopAppBarCenterHeight,
      ),
      child: mx.MiuixSmallTopAppBar(
        title: label,
        titlePadding: (actions?.length ?? 0) > 1 ? 100 : 52,
        navigationIcon:
            leading ??
            (back
                ? Tooltip(
                    message: MaterialLocalizations.of(context)
                        .backButtonTooltip,
                    child: mx.MiuixIconButton(
                      onPressed: () => Navigator.maybePop(context),
                      child: mx.MiuixIcon(vector: mx.MiuixIcons.os4.back),
                    ),
                  )
                : null),
        actions: actions,
      ),
    );
  }
}

extension AdaptiveCheckbox on Checkbox {
  Widget forUi(BuildContext context) {
    if (!AppUi.isMiuix(context)) return this;
    return Semantics(
      label: semanticLabel,
      child: mx.MiuixCheckbox(
        value: value,
        enabled: onChanged != null,
        onChanged: onChanged,
      ),
    );
  }
}

class UiSectionTitle extends StatelessWidget {
  const UiSectionTitle(this.title, {super.key});

  final String title;

  @override
  Widget build(BuildContext context) {
    if (AppUi.isMiuix(context)) {
      return mx.MiuixSmallTitle(
        title,
        insideMargin: const EdgeInsets.symmetric(horizontal: 16),
      );
    }
    return Text(title, style: Theme.of(context).textTheme.titleSmall);
  }
}

class MiuixPageTitle extends StatelessWidget {
  const MiuixPageTitle(this.title, {super.key});
  final String title;

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 720;
    return Padding(
      padding: EdgeInsets.only(top: wide ? 14 : 6, bottom: wide ? 24 : 16),
      child: mx.MiuixText(
        title,
        fontSize: wide ? 30 : 26,
        fontWeight: FontWeight.w600,
        color: mx.MiuixTheme.of(context).colors.onSurface,
      ),
    );
  }
}

extension AdaptiveRow on ListTile {
  Widget forUi(BuildContext context) {
    if (!AppUi.isMiuix(context)) return this;
    final theme = mx.MiuixTheme.of(context);
    final compact = dense == true;
    return mx.MiuixBasicComponent(
      key: key,
      insideMargin: EdgeInsets.symmetric(
        horizontal: contentPadding == EdgeInsets.zero ? 0 : 12,
        vertical: compact ? 9 : 13,
      ),
      startAction: leading is Icon ? miuixIcon(leading as Icon) : leading,
      endActions: switch (trailing) {
        null => null,
        final Icon icon => [
          miuixIcon(icon, tint: theme.colors.onSurfaceVariantSummary),
        ],
        final action => [action],
      },
      content: [
        if (title case final label?)
          DefaultTextStyle.merge(
            style: theme.textStyles.headline1.copyWith(
              color: theme.colors.onSurface,
              fontSize: compact ? 15 : 16,
              fontWeight: FontWeight.w500,
            ),
            child: label,
          ),
        if (subtitle case final detail?)
          DefaultTextStyle.merge(
            style: theme.textStyles.body2.copyWith(
              color: theme.colors.onSurfaceVariantSummary,
            ),
            child: detail,
          ),
      ],
      enabled: enabled,
      onClick: onTap,
    );
  }
}

extension AdaptiveCheckboxRow on CheckboxListTile {
  Widget forUi(BuildContext context) {
    if (!AppUi.isMiuix(context)) return this;
    return mx.MiuixBasicComponent(
      key: key,
      insideMargin: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
      startAction: secondary,
      content: [
        ?title,
        if (subtitle case final detail?)
          DefaultTextStyle.merge(
            style: TextStyle(
              fontSize: 13,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
            child: detail,
          ),
      ],
      onClick: onChanged == null ? null : () => onChanged!(!(value ?? false)),
      endActions: [
        mx.MiuixCheckbox(
          value: value ?? false,
          enabled: onChanged != null,
          onChanged: onChanged,
        ),
      ],
    );
  }
}

extension AdaptiveIconButton on IconButton {
  Widget forUi(BuildContext context) {
    if (!AppUi.isMiuix(context)) return this;
    final button = mx.MiuixIconButton(
      onPressed: onPressed,
      child: icon is Icon ? miuixIcon(icon as Icon) : icon,
    );
    return tooltip == null ? button : Tooltip(message: tooltip!, child: button);
  }
}

/// Native fields draw the fill and focus outline themselves. Avoid inheriting
/// Material's second decoration inside their editable text.
class MiuixInput extends StatefulWidget {
  const MiuixInput({
    super.key,
    required this.label,
    this.initialValue = '',
    this.controller,
    this.onChanged,
    this.onSubmitted,
    this.autofocus = false,
    this.enabled = true,
    this.obscureText = false,
    this.search = false,
    this.trailing,
  });

  final String label;
  final String initialValue;
  final TextEditingController? controller;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final bool autofocus;
  final bool enabled;
  final bool obscureText;
  final bool search;
  final Widget? trailing;

  @override
  State<MiuixInput> createState() => _MiuixInputState();
}

class _MiuixInputState extends State<MiuixInput> {
  TextEditingController? _local;

  @override
  void dispose() {
    _local?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = mx.MiuixTheme.of(context).colors;
    return Theme(
      data: Theme.of(context).copyWith(
        inputDecorationTheme: const InputDecorationThemeData(filled: false),
      ),
      child: mx.MiuixTextField(
        label: widget.label,
        singleLine: true,
        useLabelAsPlaceholder: widget.search,
        controller:
            widget.controller ??
            (_local ??= TextEditingController(text: widget.initialValue)),
        onChanged: widget.onChanged,
        onSubmitted: widget.onSubmitted,
        autofocus: widget.autofocus,
        enabled: widget.enabled,
        obscureText: widget.obscureText,
        colors: mx.MiuixTextFieldColors(
          backgroundColor: c.secondaryVariant,
          labelColor: c.onSurfaceVariantSummary,
          borderColor: c.primary,
        ),
        leadingIcon: widget.search
            ? Padding(
                padding: const EdgeInsets.only(left: 12, right: 8),
                child: mx.MiuixIcon(
                  vector: mx.MiuixIcons.os4.search,
                  size: 18,
                  tint: c.onSurfaceVariantSummary,
                ),
              )
            : null,
        trailingIcon: widget.trailing,
      ),
    );
  }
}

extension AdaptiveInput on TextField {
  Widget forUi(BuildContext context) {
    if (!AppUi.isMiuix(context)) return this;
    return MiuixInput(
      controller: controller,
      label: decoration?.labelText ?? '',
      onChanged: onChanged,
      onSubmitted: onSubmitted,
      autofocus: autofocus,
      enabled: enabled ?? true,
      obscureText: obscureText,
      search: decoration?.prefixIcon is Icon,
    );
  }
}

/// Keep the same available actions and callbacks in the two menu styles.
class UiActionMenu<T extends Object> extends StatelessWidget {
  const UiActionMenu({
    super.key,
    required this.tooltip,
    required this.items,
    required this.onSelected,
    this.enabled = true,
    this.itemEnabled,
    this.animationStyle,
    this.position = PopupMenuPosition.over,
    this.separateLast = false,
  });

  final String tooltip;
  final List<({T action, IconData icon, String label})> items;
  final ValueChanged<T> onSelected;
  final bool enabled;
  final bool Function(T action)? itemEnabled;
  final AnimationStyle? animationStyle;
  final PopupMenuPosition position;
  final bool separateLast;

  @override
  Widget build(BuildContext context) {
    if (AppUi.isMiuix(context)) {
      return Tooltip(
        message: tooltip,
        child: mx.MiuixWindowIconDropdownMenu(
          enabled: enabled,
          backgroundColor: mx.MiuixTheme.of(context).colors.surfaceContainer,
          entry: mx.MiuixDropdownEntry(
            items: [
              for (final item in items)
                mx.MiuixDropdownItem(
                  text: item.label,
                  icon: miuixIcon(Icon(item.icon, size: 20)),
                  enabled: itemEnabled?.call(item.action) ?? true,
                  onClick: () => onSelected(item.action),
                ),
            ],
          ),
          child: mx.MiuixIcon(vector: mx.MiuixIcons.os4.more, size: 22),
        ),
      );
    }
    return PopupMenuButton<T>(
      tooltip: tooltip,
      icon: const Icon(Icons.more_vert_rounded),
      enabled: enabled,
      position: position,
      popUpAnimationStyle: animationStyle,
      shape: separateLast
          ? RoundedRectangleBorder(borderRadius: BorderRadius.circular(20))
          : null,
      onSelected: onSelected,
      itemBuilder: (_) => [
        for (final item in items) ...[
          if (separateLast && item == items.last) const PopupMenuDivider(),
          PopupMenuItem<T>(
            value: item.action,
            enabled: itemEnabled?.call(item.action) ?? true,
            child: Row(
              children: [
                Icon(item.icon, size: 20),
                const SizedBox(width: 12),
                Flexible(child: Text(item.label)),
              ],
            ),
          ),
        ],
      ],
    );
  }
}
