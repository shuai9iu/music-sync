# Music Sync

基于 **Flutter** 与 **Material Design 3** 构建的跨平台（Linux 桌面 / Android / Windows）多平台音乐下载、试听与随身听增量同步工具。

> [!NOTE]
> 本项目仅供个人学习与个人歌单离线备份使用，请勿用于商业用途。请尊重音乐版权，仅在个人账号权限范围内使用。

---

## 支持的平台

| 平台 | 登录方式 | 搜歌 | 我的歌单 | 链接解析/收藏 | 听歌/歌词翻译 | 下载/同步 |
| :--- | :--- | :---: | :---: | :---: | :---: | :---: |
| **网易云音乐** | 扫码 / 密码 / 验证码 / Cookie | ✅ | ✅ | ✅ | ✅（有翻译） | ✅ |
| **QQ 音乐** | 扫码 / 网页登录 | ✅ | ✅ | ✅ | ✅（有翻译） | ✅ |
| **酷狗音乐** | 扫码 / 验证码 / Cookie | ✅ | ✅ | ✅ | ✅（有翻译） | ✅ |
| **酷我音乐** | 扫码 / 验证码 / Cookie | ✅ | ✅ | ✅ | ✅（有翻译） | ✅ |
| **波点音乐** | 网页登录 / Cookie | ✅ | — | ✅ | ✅ | ✅ |
| **汽水音乐** | 扫码 / `sessionid` / 签名服务 | ✅ | ✅ | ✅ | ✅（有翻译） | ✅ |

---

## 怎么用？

其实就三步，打开软件跟着点就行：

### 1. 先登录账号
去 **「设置 → 平台账号」**（或者直接在 **「发现下载」** 页面顶部选平台），点 **登录**。  
用手机扫码，或者用验证码/网页登录都行。你有哪个平台的会员，登录后就能按账号权限听和下哪个平台的高音质。

### 2. 搜歌、听歌、下歌
在 **「发现下载」** 里切到你想用的平台：
- **搜歌 / 看歌单**：点一首歌就能直接听。进歌单后**长按任意一首歌**可以多选批量下载，下完会自动补上歌名、歌手和封面。
- **用链接解析**：把分享出来的歌单链接或分享文案直接粘进去就能看；觉得不错可以顺手点 **「解析并收藏」**（或者进歌单点右上角书签），收藏后随时能听，也能拿去同步到随身听。

### 3. 同步到 MP3 / 车载 U 盘
如果你平时用 MP3 播放器、车载 U 盘或者老式随身听听歌，不用每次手动找新歌拷贝：
1. 在 **「随身听同步」** 里点 **「添加同步文件夹」**，选好 U 盘或设备里的文件夹（可以建多个文件夹，分别绑不同的歌单）。
2. 格式按设备选就行：老 MP3 / 车机一般选 **MP3**（默认 192k 就够用，音质和体积比较均衡），支持无损的设备可以选 **FLAC** 或 **原始音质**。
3. 绑好歌单后，以后插上设备点一下 **「检查差异并同步」** 就行：软件只会把新加的歌拷进去，已经有的不会重复拷；如果开了“自动删除已移除的歌”，也只会清理歌单里删掉的歌，**你手动拖进去的本地歌不会动**。

---

## 几个小说明

- **会占很多电脑硬盘吗？**  
  不会。同步默认是“省空间直写模式”，下完拷进 U 盘就把电脑上的临时文件删了。如果你有好几台设备想共用一份本地曲库，可以在设置里打开“保留本地歌曲缓存”。
- **安卓手机连了 U 盘/内存卡选不到目录怎么办？**  
  选路径时点输入框右边那个**存储卡图标**，通过系统弹窗授权一下外接文件夹就能写了。
- **部分歌提示需要 VIP 怎么办？**  
  软件只按你当前登录账号的权限来，没开对应平台会员的 VIP 歌是听不了的。

---

## 技术栈与构建

- 基于 **Flutter** + **Material Design 3**（Dart）开发，跨平台支持 Linux 桌面、Windows 和 Android。
- 音频封面写入与格式转换依赖 **FFmpeg**（Linux 端需系统已安装 `ffmpeg`）。
- 本地运行与测试：
  ```bash
  flutter pub get
  flutter test --timeout 15s
  flutter run -d linux
  ```

---

## 关于汽水音乐签名的特别说明

- **为什么需要签名？** 汽水音乐的完整整曲与高音质/无损音源需要接口签名才能获取，没有签名时部分歌曲可能只能试听片段（约 1 分钟）。
- **开箱即用**：软件已在 **「设置 → 汽水音乐完整音源」** 中默认填入了一个社区共享的公共签名服务，正常情况下无需任何配置即可直接听和下载完整歌曲。
- **如果以后失效了怎么办？** 公共签名服务由第三方维护，随时可能限流、维护或失效。若遇到汽水音乐突然提示签名失败或无法获取完整音源，可以在 **「设置 → 汽水音乐完整音源」** 中更换为你自己搭建的签名服务地址和访问令牌（Token）。
- **合理使用**：请勿对默认公共签名服务进行高频并发刷接口或用于任何商业用途。

---

## 致谢

本项目在开发与多平台适配过程中参考了以下开源项目（按字母序）：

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
