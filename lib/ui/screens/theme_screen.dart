import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_miuix/miuix.dart' as mx;

import '../../app/app_state.dart';
import '../../app/ui_style.dart';
import '../../core/models/app_settings.dart';
import '../widgets/adaptive_controls.dart';
import '../widgets/md3_pill_switcher.dart';
import '../widgets/ui_dialog.dart';

class ThemeScreen extends StatelessWidget {
  const ThemeScreen({super.key, required this.appState});

  final AppState appState;

  static const _colors = [
    Color(0xffcb354a),
    Color(0xffdc6825),
    Color(0xffbb8a12),
    Color(0xff439243),
    Color(0xff00897b),
    Color(0xff0288ad),
    Color(0xff1976d2),
    AppSettings.defaultCustomColor,
    Color(0xff8546cb),
    Color(0xffbe408b),
  ];

  String _hex(Color color) =>
      color.toARGB32().toRadixString(16).substring(2).toUpperCase();

  void _select(Color? color) {
    appState.updateSettings(
      appState.settings.copyWith(
        colorSource: ThemeColorSource.custom,
        customColor: color,
        customMonochrome: color == null,
      ),
    );
  }

  Widget _swatch(BuildContext context, AppSettings settings, Color? color) {
    final mono = color == null;
    final selected = mono
        ? settings.customMonochrome
        : !settings.customMonochrome && settings.customColor == color;
    final label = mono ? '黑白灰' : '#${_hex(color)}';
    final scheme = Theme.of(context).colorScheme;
    final dot = AnimatedContainer(
      duration: const Duration(milliseconds: 160),
      width: 40,
      height: 40,
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(
          width: 2,
          color: selected ? scheme.onSurface : Colors.transparent,
        ),
      ),
      child: DecoratedBox(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: color,
          border: Border.all(color: scheme.onSurface.withValues(alpha: .12)),
          gradient: mono
              ? const LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    Colors.black,
                    Colors.black,
                    Color(0xff797979),
                    Color(0xff797979),
                    Colors.white,
                    Colors.white,
                  ],
                  stops: [0, .38, .38, .62, .62, 1],
                )
              : null,
        ),
      ),
    );
    return Tooltip(
      message: label,
      child: Semantics(
        selected: selected,
        button: true,
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: AppUi.isMiuix(context)
              ? mx.MiuixPressable(
                  onPressed: () => _select(color),
                  shape: const CircleBorder(),
                  child: dot,
                )
              : InkResponse(
                  onTap: () => _select(color),
                  radius: 24,
                  child: dot,
                ),
        ),
      ),
    );
  }

  Future<void> _edit(BuildContext context) async {
    var value = _hex(appState.settings.customColor);
    final result = await showUiDialog<Color>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) {
          final hex = value.replaceFirst(RegExp('^#'), '');
          final color = RegExp(r'^[0-9a-fA-F]{6}$').hasMatch(hex)
              ? Color(0xff000000 | int.parse(hex, radix: 16))
              : null;
          return UiDialog(
            title: const Text('自定义颜色'),
            content: AppUi.isMiuix(context)
                ? MiuixInput(
                    initialValue: value,
                    autofocus: true,
                    label: '六位十六进制色值',
                    trailing: Padding(
                      padding: const EdgeInsets.only(right: 12),
                      child: Icon(
                        Icons.circle,
                        color: color ?? Colors.transparent,
                      ),
                    ),
                    onChanged: (text) => update(() => value = text),
                    onSubmitted: (_) {
                      if (color != null) Navigator.pop(context, color);
                    },
                  )
                : TextFormField(
                    initialValue: value,
                    autofocus: true,
                    decoration: InputDecoration(
                      labelText: '六位十六进制色值',
                      hintText: '#3F51B5',
                      suffixIcon: Icon(
                        Icons.circle,
                        color: color ?? Colors.transparent,
                      ),
                    ),
                    inputFormatters: [
                      TextInputFormatter.withFunction(
                        (old, next) =>
                            RegExp(r'^#?[a-fA-F0-9]{0,6}$').hasMatch(next.text)
                            ? next
                            : old,
                      ),
                    ],
                    onChanged: (text) => update(() => value = text),
                    onFieldSubmitted: (_) {
                      if (color != null) Navigator.pop(context, color);
                    },
                  ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: color == null
                    ? null
                    : () => Navigator.pop(context, color),
                child: const Text('应用'),
              ).forUi(context, primary: true),
            ],
          );
        },
      ),
    );
    if (context.mounted && result != null) _select(result);
  }

  Widget _colorSource(
    BuildContext context,
    AppSettings settings,
    ThemeColorSource source,
  ) {
    final summary = switch (source) {
      ThemeColorSource.miuix => '白色界面和系统蓝，深色模式下自动适配',
      ThemeColorSource.platform => '当前为${appState.activePlatform.displayName}',
      ThemeColorSource.wallpaper => '使用 Android 12 及以上的系统动态配色，不可用时跟随音乐平台',
      ThemeColorSource.custom => '使用固定主题色，切换平台时保持不变',
    };
    if (AppUi.isMiuix(context)) {
      final defaults =
          mx.MiuixRadioButtonPreferenceDefaults.radioButtonPreferenceColors(
            context,
          );
      return mx.MiuixRadioButtonPreference(
        radioButtonLocation: mx.MiuixRadioButtonLocation.end,
        colors: mx.MiuixRadioButtonPreferenceColors(
          titleColor: defaults.titleColor,
          selectedTitleColor: mx.MiuixBasicComponentColors(
            color: Theme.of(context).colorScheme.onPrimaryContainer,
            disabledColor: defaults.titleColor.disabledColor,
          ),
          summaryColor: defaults.summaryColor,
          selectedSummaryColor: defaults.summaryColor,
        ),
        title: source.label,
        summary: summary,
        selected: settings.colorSource == source,
        onClick: () =>
            appState.updateSettings(settings.copyWith(colorSource: source)),
      );
    }
    return RadioListTile<ThemeColorSource>(
      value: source,
      title: Text(source.label),
      subtitle: Text(summary),
    );
  }

  Widget _selector(BuildContext context, Widget selector, {Widget? below}) {
    if (AppUi.isMiuix(context)) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          selector,
          if (below != null) ...[
            const SizedBox(height: 8),
            mx.MiuixCard(child: below),
          ],
        ],
      );
    }
    return Card(
      child: Column(
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(14, 14, 14, below == null ? 14 : 6),
            child: selector,
          ),
          ?below,
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('主题')).forUi(context),
      body: SafeArea(
        child: ListenableBuilder(
          listenable: appState,
          builder: (context, _) {
            final s = appState.settings;
            final width = MediaQuery.sizeOf(context).width;
            final showModeIcons = width >= 360;
            final side = AppUi.isMiuix(context) && width > 792
                ? (width - 760) / 2
                : 16.0;
            return ListView(
              padding: EdgeInsets.symmetric(horizontal: side, vertical: 16),
              children: [
                const UiSectionTitle('界面风格'),
                const SizedBox(height: 8),
                _selector(
                  context,
                  Md3PillSwitcher<UiStyle>(
                    expanded: true,
                    selected: s.uiStyle,
                    onChanged: (value) =>
                        appState.updateSettings(s.copyWith(uiStyle: value)),
                    compact: width < 400,
                    segments: [
                      for (final style in UiStyle.values)
                        Md3PillSegment(value: style, label: style.label),
                    ],
                  ),
                ),
                const SizedBox(height: 20),
                const UiSectionTitle('明暗模式'),
                const SizedBox(height: 8),
                _selector(
                  context,
                  Md3PillSwitcher<ThemeMode>(
                    expanded: true,
                    compact: true,
                    selected: s.themeMode,
                    onChanged: (v) =>
                        appState.updateSettings(s.copyWith(themeMode: v)),
                    segments: [
                      Md3PillSegment(
                        value: ThemeMode.system,
                        icon: showModeIcons
                            ? Icons.brightness_auto_rounded
                            : null,
                        label: '跟随系统',
                      ),
                      Md3PillSegment(
                        value: ThemeMode.light,
                        icon: showModeIcons ? Icons.light_mode_rounded : null,
                        label: '浅色',
                      ),
                      Md3PillSegment(
                        value: ThemeMode.dark,
                        icon: showModeIcons ? Icons.dark_mode_rounded : null,
                        label: '深色',
                      ),
                    ],
                  ),
                  below: SwitchListTile(
                    title: const Text('AMOLED 暗夜模式'),
                    subtitle: const Text('深色模式下使用纯黑背景'),
                    value: s.amoledDark,
                    onChanged: (enabled) => appState.updateSettings(
                      s.copyWith(amoledDark: enabled),
                    ),
                  ).forUi(context),
                ),
                const SizedBox(height: 20),
                const UiSectionTitle('主题色'),
                const SizedBox(height: 8),
                Card(
                  margin: AppUi.isMiuix(context) ? EdgeInsets.zero : null,
                  child: RadioGroup<ThemeColorSource>(
                    groupValue: s.colorSource,
                    onChanged: (source) {
                      if (source != null) {
                        appState.updateSettings(
                          s.copyWith(colorSource: source),
                        );
                      }
                    },
                    child: Column(
                      children: [
                        for (final source in ThemeColorSource.values)
                          if (source != ThemeColorSource.miuix ||
                              s.uiStyle == UiStyle.miuix)
                            _colorSource(context, s, source),
                        if (s.colorSource == ThemeColorSource.custom) ...[
                          Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 4,
                            ),
                            child: Wrap(
                              alignment: WrapAlignment.center,
                              children: [
                                _swatch(context, s, null),
                                for (final color in _colors)
                                  _swatch(context, s, color),
                              ],
                            ),
                          ),
                          ListTile(
                            leading: const Icon(Icons.edit_outlined),
                            title: Text(
                              s.customMonochrome
                                  ? '输入自定义色值'
                                  : '#${_hex(s.customColor)}',
                            ),
                            onTap: () => _edit(context),
                          ).asPreference(context),
                        ],
                      ],
                    ),
                  ),
                ).forUi(context),
              ],
            );
          },
        ),
      ),
    );
  }
}
