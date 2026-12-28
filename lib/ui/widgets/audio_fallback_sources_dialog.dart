import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart' as mx;
import 'package:m3e_collection/m3e_collection.dart';

import '../../app/ui_style.dart';
import 'adaptive_controls.dart';
import 'ui_dialog.dart';

typedef AudioFallbackSelection = ({List<String>? sourceIds});

class AudioFallbackSourcesDialog extends StatefulWidget {
  const AudioFallbackSourcesDialog({
    super.key,
    required this.platforms,
    required this.sourceIds,
  });

  final Map<String, String> platforms;
  final List<String>? sourceIds;

  @override
  State<AudioFallbackSourcesDialog> createState() =>
      _AudioFallbackSourcesDialogState();
}

class _AudioFallbackSourcesDialogState
    extends State<AudioFallbackSourcesDialog> {
  late bool _useDefaults = widget.sourceIds == null;
  late final List<String> _enabled = (widget.sourceIds ?? widget.platforms.keys)
      .where(widget.platforms.containsKey)
      .toSet()
      .toList();

  void _toggle(String id) {
    setState(() {
      _useDefaults = false;
      if (!_enabled.remove(id)) _enabled.add(id);
    });
  }

  void _move(int from, int to) {
    setState(() {
      _useDefaults = false;
      _enabled.insert(to, _enabled.removeAt(from));
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final order = [
      ..._enabled,
      ...widget.platforms.keys.where((id) => !_enabled.contains(id)),
    ];
    final miuix = AppUi.isMiuix(context);
    void restore() => setState(() {
      _useDefaults = true;
      _enabled
        ..clear()
        ..addAll(widget.platforms.keys);
    });
    return UiDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
      icon: const Icon(Icons.low_priority_rounded),
      title: const Text('自定义备用音源'),
      scrollable: true,
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              _useDefaults
                  ? '默认启用所有可用平台。可以勾选平台并调整顺序。'
                  : '从上到下尝试。当前平台找不到可用的完整音源时，再试下一个。',
            ),
            const SizedBox(height: 12),
            for (final id in order)
              _platformRow(id, widget.platforms[id]!, _enabled.indexOf(id)),
            if (miuix)
              Align(
                alignment: Alignment.centerLeft,
                child: mx.MiuixPressable(
                  onPressed: _useDefaults ? null : restore,
                  borderRadius: BorderRadius.circular(10),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      vertical: 10,
                      horizontal: 4,
                    ),
                    child: mx.MiuixText(
                      '恢复默认',
                      fontSize: 14,
                      color: _useDefaults
                          ? theme.colorScheme.onSurfaceVariant
                          : theme.colorScheme.onPrimaryContainer,
                    ),
                  ),
                ),
              ),
            if (_enabled.isEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  '未选择备用平台',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
          ],
        ),
      ),
      actions: [
        if (!miuix)
          TextButton(
            onPressed: _useDefaults ? null : restore,
            child: const Text('恢复默认'),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        ButtonM3E(
          onPressed: () => Navigator.pop<AudioFallbackSelection>(context, (
            sourceIds: _useDefaults ? null : List.unmodifiable(_enabled),
          )),
          label: const Text('保存'),
        ).forUi(context),
      ],
    );
  }

  Widget _platformRow(String id, String label, int index) {
    final enabled = index >= 0;
    if (AppUi.isMiuix(context)) {
      final colors = mx.MiuixTheme.of(context).colors;
      Widget moveButton(bool up) {
        final to = up ? index - 1 : index + 1;
        final canMove = to >= 0 && to < _enabled.length;
        return Tooltip(
          message: '${up ? "上移" : "下移"}$label',
          child: mx.MiuixIconButton(
            onPressed: canMove ? () => _move(index, to) : null,
            child: RotatedBox(
              quarterTurns: up ? 3 : 1,
              child: mx.MiuixIcon(
                vector: mx.MiuixIcons.os4.chevronForward,
                size: 18,
                tint: canMove ? colors.onSurface : colors.disabledOnSurface,
              ),
            ),
          ),
        );
      }

      return Row(
        key: ValueKey(id),
        children: [
          Expanded(
            child: mx.MiuixCheckboxPreference(
              title: label,
              value: enabled,
              onChanged: (_) => _toggle(id),
              insideMargin: const EdgeInsets.symmetric(
                horizontal: 4,
                vertical: 8,
              ),
            ),
          ),
          if (enabled) ...[moveButton(true), moveButton(false)],
        ],
      );
    }
    return Row(
      key: ValueKey(id),
      children: [
        Checkbox(
          value: enabled,
          semanticLabel: label,
          onChanged: (_) => _toggle(id),
        ).forUi(context),
        Expanded(
          child: InkWell(
            onTap: () => _toggle(id),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text(
                enabled && !_useDefaults ? '${index + 1}. $label' : label,
              ),
            ),
          ),
        ),
        if (enabled) ...[
          IconButton(
            tooltip: '上移$label',
            onPressed: index > 0 ? () => _move(index, index - 1) : null,
            icon: const Icon(Icons.arrow_upward_rounded, size: 20),
          ),
          IconButton(
            tooltip: '下移$label',
            onPressed: index < _enabled.length - 1
                ? () => _move(index, index + 1)
                : null,
            icon: const Icon(Icons.arrow_downward_rounded, size: 20),
          ),
        ],
      ],
    );
  }
}
