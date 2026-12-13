# Music Sync

基于 **Flutter** 与 **Material Design 3** 构建的跨平台（Linux 桌面 / Android / Windows）多平台音乐下载、在线试听与随身听增量同步工具。

> [!NOTE]
> 本项目仅用于个人学习、歌单管理与离线备份研究。请尊重音乐平台与创作者版权，仅在个人账号合法权益范围内使用。

---

## 核心特性

### 1. 多平台聚合发现与下载
支持 **6 大音乐平台**统一管理，登录对应平台账号后即可按账号权益浏览、试听与下载：

| 平台 | 登录方式 | 核心支持能力 |
| :--- | :--- | :--- |
| **网易云音乐** | 扫码 / 账号密码 / 短信验证码 / Cookie | 搜索、我的歌单、链接/短链解析、Hi-Res 及以下音质降级、翻译歌词 |
| **QQ 音乐** | 扫码 / 网页登录抓 Cookie | 搜索、我的歌单、链接解析、VIP 标识与权限提示、翻译歌词 |
| **酷狗音乐** | 扫码 / 短信验证码 / Cookie | 搜索、我的歌单、链接解析、KRC 逐字歌词与翻译解析 |
| **酷我音乐** | 扫码 / 短信验证码 / Cookie | 搜索、我的歌单、链接解析、翻译歌词 |
| **波点音乐** | 网页登录 / Cookie | 链接解析、搜索、试听与下载 |
| **汽水音乐** | 扫码 / `sessionid` / 签名服务 | 搜索、我的歌单、链接解析、内置 `spade_a` AES-128-CTR 原生解密、翻译歌词 |

- **高效下载管理**：支持 1~8 线程并发下载、自定义下载目录、按歌单自动建子目录、Hi-Res / FLAC / 320k / 128k 音质选择与自动降级。
- **自动内嵌元数据**：下载完成后自动写入歌曲标题、歌手、专辑与封面信息，并支持文件完整性校验（拦截 HTML 错误页与损坏音频头）与断点续传。
- **收藏指定链接歌单**：在「链接解析」或任意歌单详情页可一键收藏歌单，收藏后无需重复粘贴链接，可直接用于在线收听或绑定到随身听同步。

### 2. 内置 Material Design 3 播放器
- **流式试听与切歌**：支持队列播放、顺序 / 单曲循环 / 随机播放、进度拖拽与常驻迷你播放条。
- **封面与双语歌词**：支持封面缓存、逐行高亮滚动歌词、原词与中文翻译双语显示（点击任意歌词行可直接跳转进度）。
- **断点记忆**：重启应用后自动恢复上次的播放队列、当前曲目、循环模式与播放进度。

### 3. 随身听 / 文件夹增量同步
专为 **MP3 随身听、车载 U 盘、无损播放器（DAP）与手机外接存储卡** 设计的增量同步模式：

- **一设备多文件夹、跨平台混绑**：同一个随身听/存储卡下可配置多个目标文件夹（如「华语精选」「跑步歌单」），每个文件夹可同时绑定来自网易云、酷狗、汽水或已收藏链接的多个歌单。
- **目录清单增量比对**：在目标文件夹内维护轻量同步清单，只传输新增曲目、跳过已存在曲目；可选「自动删除歌单里已移除的歌」（不会误删你手动放进去的本地歌曲）。
- **省空间直写 / 缓存复用双模式**：
  - **省空间直写模式（默认）**：下载并写入随身听后自动清理电脑临时文件，适合磁盘空间有限的设备；
  - **本地缓存复用模式**：保留本地母版仓库，适合同时同步多台随身听设备时复用已下载歌曲。
- **自适应采样率格式转换（基于 FFmpeg）**：
  - **原始音质（不转码）**：原样保留平台下发的最高音质与原始采样率；
  - **FLAC 无损**：保留原曲采样率与位深输出 `.flac`；
  - **MP3 320 / 192 / 128 / 96 kbps**：随原曲采样率自动适配（MP3 最高 48 kHz，更高采样率自动适配以兼容老式设备）并压缩体积。
- **跨平台存储权限适配**：支持 Linux / Windows 本地目录选择，以及 Android 完整文件权限与 **SAF（Storage Access Framework）** 外接 U 盘/内存卡授权写入。

---

## 架构概览

```text
lib/
├── app/                     # 全局状态管理 (AppState) 与配置协调
├── core/
│   ├── models/              # Track, PlaylistSummary, SyncTarget, AudioQuality 等数据模型
│   ├── platform/            # MusicPlatformAdapter 统一抽象与 PlatformRegistry 注册表
│   ├── services/            # 播放器、下载调度、随身听增量同步、配置持久化、存储权限
│   └── utils/               # 音频完整性校验、元数据写入、文件工具
├── platforms/               # 各音乐平台独立适配器实现 (netease, qq, kugou, kuwo, bodian, soda)
└── ui/                      # Material Design 3 界面、播放器页、歌单详情与自定义组件
```

所有平台均实现统一的 [MusicPlatformAdapter](lib/core/platform/music_platform.dart) 接口并通过 [PlatformRegistry](lib/core/platform/platform_registry.dart) 注册，便于后续继续扩展更多音乐平台。

---

## 环境依赖与本地开发

### 前置条件
- **Flutter SDK**（Stable `3.50+` / Dart `^3.14.3`）
- **FFmpeg**（用于下载后内嵌元数据封面，以及随身听同步时的 FLAC / MP3 转码；Linux 端直接安装系统 `ffmpeg` 即可）
- **Linux 桌面端构建依赖**（Ubuntu / Debian）：
  ```bash
  sudo apt-get install -y \
    clang cmake ninja-build pkg-config \
    libgtk-3-dev liblzma-dev libblkid-dev \
    libgstreamer1.0-dev libgstreamer-plugins-base1.0-dev \
    libwebkit2gtk-4.1-dev ffmpeg
  ```

### 运行与测试
```bash
# 安装依赖
flutter pub get

# 运行单元测试
flutter test --timeout 15s

# 启动 Linux 桌面端
flutter run -d linux

# 构建 Release 产物
flutter build linux --release
flutter build apk --release
```

---

## 致谢

本项目在各平台协议探索与解密实现中参考了以下开源项目（按字母序）：

- [CharlesPikachu/musicdl](https://github.com/CharlesPikachu/musicdl)
- [Cyrillya/kugou-downloader](https://github.com/Cyrillya/kugou-downloader)
- [Guang233/CirrusMusic](https://github.com/Guang233/CirrusMusic)
- [guowenye/qishui-api](https://github.com/guowenye/qishui-api)
- [noexcs/SodaMusic-downloader](https://github.com/noexcs/SodaMusic-downloader)
- [SaKongA/PopDownloader](https://github.com/SaKongA/PopDownloader)
- [sky-tool/qq_music_download](https://github.com/sky-tool/qq_music_download)
- [sodahub-org/sodam](https://github.com/sodahub-org/sodam)
- [XDflight/NeteaseMusicDownloader](https://github.com/XDflight/NeteaseMusicDownloader)
- [zzyoxml/md3Music](https://github.com/zzyoxml/md3Music)
