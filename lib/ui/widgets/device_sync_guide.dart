import 'package:flutter/material.dart';
import 'package:m3e_collection/m3e_collection.dart';

import '../../app/ui_style.dart';
import 'adaptive_controls.dart';
import 'device_dialog.dart';
import 'miuix_icons.dart';
import 'ui_dialog.dart';

Future<void> showDeviceSyncGuide(BuildContext context) {
  return showDeviceDialog<void>(
    context: context,
    builder: (dialog) => UiDialog(
      icon: const Icon(Icons.help_outline_rounded),
      title: const Text('随身听同步 · 使用说明'),
      scrollable: true,
      content: const SizedBox(
        width: 440,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _GuideSection(
              Icons.headphones_rounded,
              '随身听同步有什么用？',
              '把网易云、QQ、酷狗等平台的云端歌单同步到 MP3、车载 U 盘或手机目录。以后歌单加了新歌，插上设备检查一次，就可以只补缺少的歌。',
            ),
            _GuideSection(
              Icons.usb_rounded,
              '先打开设备',
              '用内置选择器选随身听。Android 可用 USB 直连或系统文件选择器授权目录，电脑可选盘符或挂载目录。已有同步歌单会直接显示。',
            ),
            _GuideSection(
              Icons.playlist_add_rounded,
              '添加歌单，选择格式',
              '点右下角「添加歌单」，选择设备内的文件夹并勾选歌单。老 MP3 或车机一般可用 MP3 192 kbps，支持无损的设备可以选择 FLAC 或原始音质。',
            ),
            _GuideSection(
              Icons.sync_rounded,
              '检查并同步',
              '点击文件夹卡片的同步图标，确认新增和已有曲目后开始传输。默认保留设备上的旧歌。开启自动清理后，也只会清理已确认从绑定歌单移出的同步歌曲。',
            ),
            _GuideSection(
              Icons.description_outlined,
              '请保留同步清单',
              '每个同步文件夹里的 .music-sync.json 保存歌单、格式和已传记录。换电脑或换手机时，重新打开设备就能读到。默认传完会清理本机临时文件，也可在设置里保留缓存。',
            ),
          ],
        ),
      ),
      actions: [
        ButtonM3E(
          onPressed: () => Navigator.pop(dialog),
          label: const Text('明白了'),
        ).forUi(context),
      ],
    ),
  );
}

class _GuideSection extends StatelessWidget {
  const _GuideSection(this.icon, this.title, this.body);

  final IconData icon;
  final String title;
  final String body;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (AppUi.isMiuix(context))
            miuixIcon(Icon(icon), size: 22, tint: theme.colorScheme.primary)
          else
            Icon(icon, size: 21, color: theme.colorScheme.primary),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: theme.textTheme.titleSmall),
                const SizedBox(height: 4),
                Text(body),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
