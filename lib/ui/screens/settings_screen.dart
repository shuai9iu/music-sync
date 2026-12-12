import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../app/app_state.dart';
import '../../core/models/audio_quality.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, required this.appState});

  final AppState appState;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late TextEditingController _kugouUrlCtrl;
  late TextEditingController _templateCtrl;

  @override
  void initState() {
    super.initState();
    _kugouUrlCtrl = TextEditingController(
      text: widget.appState.settings.kugouApiBaseUrl.isEmpty
          ? 'http://127.0.0.1:3000'
          : widget.appState.settings.kugouApiBaseUrl,
    );
    _templateCtrl = TextEditingController(
      text: widget.appState.settings.filenameTemplate,
    );
  }

  @override
  void dispose() {
    _kugouUrlCtrl.dispose();
    _templateCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickDir({required bool isRepo}) async {
    final picked = await FilePicker.getDirectoryPath(
      dialogTitle: isRepo ? '选择本地母版同步仓库目录' : '选择默认音乐下载目录',
    );
    if (picked == null) return;
    final s = widget.appState.settings;
    await widget.appState.updateSettings(
      isRepo
          ? s.copyWith(repositoryDirectory: picked)
          : s.copyWith(downloadDirectory: picked),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.appState.settings;
    final scheme = Theme.of(context).colorScheme;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text('目录与存储', style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 8),
        Card(
          child: Column(
            children: [
              ListTile(
                leading: const Icon(Icons.folder_rounded),
                title: const Text('默认下载目录'),
                subtitle: Text(s.downloadDirectory),
                trailing: TextButton(
                  onPressed: () => _pickDir(isRepo: false),
                  child: const Text('更改'),
                ),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.inventory_2_rounded),
                title: const Text('随身听母版仓库目录'),
                subtitle: Text(s.repositoryDirectory),
                trailing: TextButton(
                  onPressed: () => _pickDir(isRepo: true),
                  child: const Text('更改'),
                ),
              ),
              const Divider(height: 1),
              SwitchListTile(
                title: const Text('按歌单自动创建子文件夹'),
                subtitle: const Text('下载歌单时自动以歌单名称分类存放'),
                value: s.autoCreatePlaylistSubfolder,
                onChanged: (v) => widget.appState.updateSettings(
                  s.copyWith(autoCreatePlaylistSubfolder: v),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 20),
        Text('音质与多线程下载', style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 8),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                DropdownButtonFormField<AudioQuality>(
                  initialValue: s.preferredQuality,
                  decoration: const InputDecoration(
                    labelText: '优先下载音质（不可用时自动逐级降级）',
                  ),
                  items: AudioQuality.values
                      .map((q) => DropdownMenuItem(
                            value: q,
                            child: Text('${q.label} — ${q.description}'),
                          ))
                      .toList(),
                  onChanged: (v) {
                    if (v != null) {
                      widget.appState.updateSettings(s.copyWith(preferredQuality: v));
                    }
                  },
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    const Text('并发下载线程数'),
                    const Spacer(),
                    Text(
                      '${s.maxConcurrentDownloads} 线程',
                      style: TextStyle(
                        color: scheme.primary,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
                Slider(
                  value: s.maxConcurrentDownloads.toDouble(),
                  min: 1,
                  max: 8,
                  divisions: 7,
                  label: '${s.maxConcurrentDownloads}',
                  onChanged: (v) {
                    widget.appState.updateSettings(
                      s.copyWith(maxConcurrentDownloads: v.round()),
                    );
                  },
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _templateCtrl,
                  decoration: const InputDecoration(
                    labelText: '文件命名模板',
                    helperText: '支持变量：{artist}、{title}、{id}、{platform}',
                  ),
                  onSubmitted: (v) {
                    if (v.trim().isNotEmpty) {
                      widget.appState.updateSettings(
                        s.copyWith(filenameTemplate: v.trim()),
                      );
                    }
                  },
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 20),
        Text('外观与平台高级配置', style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 8),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                DropdownButtonFormField<ThemeMode>(
                  initialValue: s.themeMode,
                  decoration: const InputDecoration(labelText: '主题模式 (Material 3)'),
                  items: const [
                    DropdownMenuItem(value: ThemeMode.system, child: Text('跟随系统')),
                    DropdownMenuItem(value: ThemeMode.light, child: Text('浅色模式')),
                    DropdownMenuItem(value: ThemeMode.dark, child: Text('深色模式')),
                  ],
                  onChanged: (v) {
                    if (v != null) {
                      widget.appState.updateSettings(s.copyWith(themeMode: v));
                    }
                  },
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _kugouUrlCtrl,
                        decoration: const InputDecoration(
                          labelText: '酷狗 KuGouMusicApi 服务地址',
                          hintText: 'http://127.0.0.1:3000',
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton.tonal(
                      onPressed: () {
                        widget.appState.updateSettings(
                          s.copyWith(kugouApiBaseUrl: _kugouUrlCtrl.text.trim()),
                        );
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('已保存酷狗 API 地址')),
                        );
                      },
                      child: const Text('保存'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
