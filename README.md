# Music Sync

基于 Flutter 与 Material Design 3 构建的跨平台（Linux 桌面 / Android）多平台音乐下载与随身听增量同步工具。

## 核心设计理念

1. **普通音乐下载模式**
   - 先登录对应音乐平台账号（支持二维码扫码或 Cookie/Token 登录），即可浏览并下载账号权益内的歌曲。
   - 支持**关键词搜索**、**我的歌单浏览**、**指定歌单 / 分享链接解析**与多选批量下载。
   - 支持多线程并发下载（1~8 线程）、下载目录自定义、按歌单自动分类、超清母带 / 沉浸环绕声 / Hi-Res / FLAC / 320k / 128k 音质选择与自动降级。
2. **随身听 / MP3 文件夹增量同步模式**
   - 延续“本地母版仓库 → 多设备差异同步”的设计：统一拉取高音质母版至 `masters/`，按设备配置（原始最高音质或 FFmpeg 转码 MP3 320/192/128/96k）缓存至 `converted/`。
   - 同步前比对设备目录与 `.music-sync.json` 及 SHA-256 哈希，仅传输新增或变化曲目，原子写入防损坏。

## 支持平台与可扩展架构

所有平台均实现统一的 [MusicPlatformAdapter](lib/core/platform/music_platform.dart) 抽象接口，并通过 [PlatformRegistry](lib/core/platform/platform_registry.dart) 注册，后续可无缝扩展更多平台：

- **网易云音乐**：纯 Dart 原生 `eapi` 协议实现，支持扫码/Cookie 登录、搜索、个人歌单、链接/短链解析、母带至标准音质自动降级。
- **汽水音乐**：纯 Dart 原生协议实现，支持扫码/`sessionid` 登录、我的歌单、分享页解析，内置 `spade_a` AES-128-CTR MP4/FLAC 原生解密。
- **酷狗音乐**：兼容 `KuGouMusicApi` 协议（可在设置中配置服务地址），支持扫码/Cookie 登录、搜索、歌单解析与 FLAC/320k/128k 下载。

## 开发与构建

```bash
flutter pub get
flutter test
flutter run -d linux
```
