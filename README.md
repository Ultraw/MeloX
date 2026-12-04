# MeloX Desktop

[简体中文](README.md) · [English](README.en.md)

面向 macOS 的原生音乐播放器与本地无损曲库管理工具。在 [youshen2/MeloX](https://github.com/youshen2/MeloX) 的桌面端基础上，增加类似经典 iTunes 的仓库式浏览与管理，重点支持 FLAC。

本 fork 仅维护 macOS。网易云在线音乐、动态歌词、10 段均衡器与 AutoMix 继续使用原有播放体系。

## 新增特性

| 功能 | 说明 |
| --- | --- |
| 本地曲库索引 | 多文件夹授权、增量扫描、独立 SwiftData 持久化；读取专辑艺人、曲序、碟号、年份、音频规格和内嵌封面 |
| 三种浏览层级 | 歌手、专辑、歌曲默认照片墙，可切换列表；照片墙提供四档大小调节 |
| 多维筛选 | 年代 → 专辑艺人 → 专辑联动筛选；关键词搜索、表头排序、自定义歌曲列 |
| 首字母索引 | 按 `#、A–Z` 排列，支持中文拼音首字母；移到右侧滚动区域时显示浮动跳转索引 |
| 智能播放列表 | 按格式、年份、评分、播放次数、添加时间等条件动态筛选 |
| 分层右键管理 | 针对歌曲、专辑、歌手提供收藏、评分、加入已有歌单、新建歌单及批量操作 |
| 安全移除 | 区分仅从曲库移除与将文件移入废纸篓，提供确认预览与移除记录 |
| 本地歌词 | 优先匹配同目录歌词，再回退内嵌歌词；兼容文件名附加专辑名、Unicode 差异及重复时间行 |
| 下载文件命名 | 默认平铺保存 `歌手 - 歌曲名`；可按专辑建目录，用 `{作者}`、`{歌名}`、`{曲序}` 等占位符定制文件名并预览 |
| 桌面工具栏与侧栏 | 搜索默认收起，点击展开；歌词和队列侧栏可调整宽度，右键直达对应设置 |

浏览、排序和筛选本地曲库不会自动改写正在播放的队列。曲库中的收藏、评分和普通歌单独立保存。

## 界面

![本地专辑照片墙](docs/screenshots/local-library/albums-wall.png)

![歌曲列表与年代分栏](docs/screenshots/local-library/songs-column-browser.png)

[更多功能与验证说明](docs/LOCAL_LIBRARY.md) · [下载保存设置](docs/DOWNLOAD_FILES.md)

## 构建与运行

目标系统为 macOS 15.0+；当前开发验证使用 Xcode 27.2。仓库只保留 `MeloX Desktop` target 和 scheme。

```sh
open MeloX.xcodeproj
```

在 Xcode 中选择 `MeloX Desktop` 和 `My Mac`，设置自己的签名团队后运行。命令行编译：

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
xcodebuild -project MeloX.xcodeproj -scheme 'MeloX Desktop' \
  -configuration Release -destination 'platform=macOS' \
  -derivedDataPath build/DerivedData CODE_SIGNING_ALLOWED=NO build
```

运行 `bash build_macos_dmg.sh` 可构建 Apple Silicon 和 Intel 的独立 DMG。CI 产物使用临时签名；签名与公证流程见 [macOS 发布工具](Tools/MacRelease/README.md)。

[本 fork 的构建与发布](https://github.com/Ultraw/MeloX/actions) · [发版规则](.github/RELEASING.md)

## 代码结构

- `MeloXDesktop/`：macOS 界面、播放引擎、在线服务与设置。
- `MeloXShared/`：本地曲库、扫描、封面缓存、歌词及下载命名规则等公共模块。
- `MeloXLocalization/`：中文与英文资源。
- `Tests/`、`Tools/`：核心逻辑检查、真实音乐验证与 macOS 打包工具。
- `vendor/AudioStreaming/`：播放器使用的音频依赖。

## 后续计划

网易云收藏同步、安全元数据写回、带预览的物理文件整理及经典 Cover Flow 列入后续计划。详见[路线图](docs/LOCAL_LIBRARY_ROADMAP.md)。

## 来源与许可

本项目基于 [youshen2/MeloX](https://github.com/youshen2/MeloX)，保留原作者及贡献者的版权与致谢。主体代码遵循 [GPLv3](LICENSE)。

文字 PV 相关移植保留 [PV Tool](https://github.com/DanteAlighieri13210914/pv-tool) 的独立[非商业许可](MeloXDesktop/Resources/PVTool/PVTool-LICENSE.txt)、[版权声明](MeloXDesktop/Resources/PVTool/PVTool-NOTICE.txt)及[商业授权说明](MeloXDesktop/Resources/PVTool/PVTool-COMMERCIAL.md)。BeatNet 保留[模型归属与转换说明](MeloXDesktop/Resources/Models/BeatNet/BeatNet-NOTICE.md)；音频指纹和其他第三方资源继续遵循各自随附的许可。

这是非官方第三方客户端，与网易云音乐不存在隶属或授权关系。
