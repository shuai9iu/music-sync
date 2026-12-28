import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/app_state.dart';
import '../../core/models/platform_account.dart';
import 'adaptive_controls.dart';
import 'ui_dialog.dart';

Future<void> showExportSessionTokenDialog(
  BuildContext context, {
  required String platformName,
  required String token,
}) {
  return showUiDialog<void>(
    context: context,
    builder: (dialogContext) => UiDialog(
      scrollable: true,
      icon: const Icon(Icons.key_rounded),
      title: Text('$platformName 完整登录身份'),
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '令牌包含完整登录会话、设备标识、Cookie 域与路径以及游客身份。导入其他 Music Sync 后会先向平台验证，验证通过才会替换当前账号。',
              style: TextStyle(
                color: Theme.of(dialogContext).colorScheme.onSurfaceVariant,
                fontSize: 12.5,
              ),
            ),
            const SizedBox(height: 12),
            Container(
              constraints: const BoxConstraints(maxHeight: 180),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Theme.of(dialogContext)
                    .colorScheme
                    .surfaceContainerHighest
                    .withValues(alpha: 0.6),
                borderRadius: BorderRadius.circular(12),
              ),
              child: SingleChildScrollView(
                child: SelectableText(
                  token,
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 11.5,
                    height: 1.35,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 10),
            Text(
              '请只把身份令牌交给自己信任的设备。拿到令牌的人可以使用这个账号会话。',
              style: TextStyle(
                color: Theme.of(dialogContext).colorScheme.error,
                fontSize: 12,
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(),
          child: const Text('关闭'),
        ),
        FilledButton.icon(
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: token));
            if (dialogContext.mounted) Navigator.of(dialogContext).pop();
          },
          icon: const Icon(Icons.copy_rounded, size: 18),
          label: const Text('复制令牌'),
        ).forUi(context, primary: true),
      ],
    ),
  );
}

Future<PlatformAccount?> showImportSessionTokenDialog(
  BuildContext context, {
  required AppState appState,
}) {
  return showUiDialog<PlatformAccount>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _ImportSessionTokenDialog(appState: appState),
  );
}

class _ImportSessionTokenDialog extends StatefulWidget {
  const _ImportSessionTokenDialog({required this.appState});

  final AppState appState;

  @override
  State<_ImportSessionTokenDialog> createState() =>
      _ImportSessionTokenDialogState();
}

class _ImportSessionTokenDialogState extends State<_ImportSessionTokenDialog> {
  final TextEditingController _controller = TextEditingController();
  bool _importing = false;
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim() ?? '';
    if (text.isEmpty || !mounted) return;
    _controller.text = text;
    setState(() => _error = null);
  }

  Future<void> _import() async {
    final token = _controller.text.trim();
    if (token.isEmpty) {
      setState(() => _error = '请粘贴 Music Sync 导出的登录令牌');
      return;
    }
    setState(() {
      _importing = true;
      _error = null;
    });
    try {
      final account = await widget.appState.importPortableSessionToken(token);
      if (mounted) Navigator.of(context).pop(account);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _importing = false;
        _error = error.toString();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return UiDialog(
      scrollable: true,
      icon: const Icon(Icons.key_rounded),
      title: const Text('导入完整登录身份'),
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '导入后会自动识别平台并向服务器验证会话。完整 Cookie、设备标识、匿名身份和协议密钥会原样恢复。',
              style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12.5),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _controller,
              enabled: !_importing,
              minLines: 4,
              maxLines: 7,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(
                hintText: '粘贴 MS-SESSION-2... 身份令牌（兼容 MS-SESSION-1）',
                suffixIcon: IconButton(
                  tooltip: '从剪贴板粘贴',
                  onPressed: _importing ? null : _paste,
                  icon: const Icon(Icons.content_paste_rounded),
                ),
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 10),
              Text(
                _error!,
                style: TextStyle(color: scheme.error, fontSize: 12.5),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _importing ? null : () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton.icon(
          onPressed: _importing ? null : _import,
          icon: _importing
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.verified_user_rounded, size: 18),
          label: const Text('验证并导入'),
        ).forUi(context, primary: true),
      ],
    );
  }
}
