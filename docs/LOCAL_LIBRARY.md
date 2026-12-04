# macOS 本地音乐仓库

MeloX Desktop 的「本地音乐」以独立 SwiftData 索引管理本地音频，按歌手、专辑和歌曲浏览，复用原有播放器与队列。此功能位于 `codex/local-library-wall` 分支，尚未合并上游。

## 浏览与筛选

- 歌手、专辑、歌曲默认使用照片墙，各自记住墙／列表模式；浮动滑块提供四档封面大小。
- 工具栏按文件操作、智能列表／来源、视图三个组排列，靠右与搜索框对齐，使用统一图标。
- 三个分类分别保存名称升降序；列表支持表头排序和列显示设置。「格式/码率」显示实际 kbps，采样率、位深等完整信息在简介中查看。
- 可开关的多栏浏览器：年代 → 专辑艺术家 → 专辑，支持多选和联动过滤。没有年份的曲目归入「未知年代」，不猜测标签。
- 关键词即时搜索；右侧滚动条附近悬停显示首字母浮动索引，中文按拼音首字母跳转，索引始终按 `# A–Z` 排列。
- 浏览、排序、筛选及切换歌单不会替换正在播放的队列；明确执行播放或入队才修改队列。

![专辑墙与搜索](screenshots/local-library/albums-wall.png)
![歌手墙与首字母索引](screenshots/local-library/artists-index.png)
![歌曲列表与分栏浏览器](screenshots/local-library/songs-column-browser.png)

## 右键管理

| 层级 | 收藏与评分 | 播放、歌单与管理 |
| --- | --- | --- |
| 歌曲／多选歌曲 | 收藏歌曲、0–5 星评分 | 播放、下一首、追加队列、添加已有本地歌单、新建歌单、简介、Finder 定位、单曲导入歌词、移出曲库 |
| 专辑 | 独立收藏专辑、为所示曲目批量评分 | 按碟号／曲序播放或入队、批量添加歌单、简介、Finder 定位、批量移出曲库 |
| 歌手 | 独立收藏歌手 | 播放／随机播放所示曲目、入队、批量添加歌单、查看专辑／歌曲、简介、批量移出曲库 |

菜单中的「所示」指当前来源及筛选范围内的曲目，数量会显示在操作名中。歌手不提供星级评分。三类收藏互相独立，可通过来源菜单的「仅显示收藏」查看；这里的本地收藏和歌单不上传网易云。

普通歌单保存曲目顺序，重复添加会去重；从当前歌单移除只改歌单成员。智能播放列表支持「全部条件／任一条件」，可组合流派、年份范围、格式、评分、播放次数、添加时间、最近播放时间，随曲库变化刷新。

![歌曲右键菜单](screenshots/local-library/song-context-menu.png)
![智能播放列表规则](screenshots/local-library/smart-playlist-editor.png)

## 扫描、存储与文件保护

- 通过系统目录选择器授权多个音乐文件夹，以持久书签恢复访问。扫描比较文件大小、修改时间及文件身份，新增／修改文件才重读标签；离线目录和不完整扫描不会被直接当作文件已删除。
- TagLibSwift 读取 FLAC、MP3、M4A 等文件的标题、艺人、专辑艺人、曲序、碟号、流派、年份、内嵌歌词和封面。可索引不代表系统播放器支持所有编码，暂不可播放的曲目会标记。
- 封面优先内嵌图片，随后同目录封面，最后占位；内容哈希去重缓存，界面后台解码并限制内存。已有自定义封面在重扫时保留。
- 独立 SwiftData V3 数据库包含文件指纹、可用性、音频规格、评分和播放统计。旧 `track.json` 数据经过备份迁移，保留原 ID、添加时间及用户信息；收藏和普通歌单有独立持久化实体。
- 「从曲库移除」先预览数量和路径，可选择保留原文件或移到系统废纸篓。保留文件时记录排除项，重扫不会重新加入，可在工具菜单「已移除曲目…」恢复。
- 移到废纸篓需要写授权，失败不会退化为永久删除；使用操作日志、失败回滚与恢复流程。不会连带删除同目录歌词或共享封面。
- 扫描、收藏、评分和歌单操作不改写音频标签。当前简介为只读，标签写回及目录自动整理见[后续计划](LOCAL_LIBRARY_ROADMAP.md)。

本地播放使用原 `PlayerStore`、EQ 和队列路径；本地歌词优先使用同名 LRC／TTML／文本，也识别「音频文件名 - 专辑名」的歌词文件（专辑名须与歌曲标签一致）；支持 Unicode／大小写差异、内嵌歌词及导入覆盖，包含 LRC offset 处理。同时间戳且同文字的重复行在本地入口去重，保留同一时间的双语行，避免动画身份冲突。在线服务与本地索引分开。

## 代码入口

| 路径 | 职责 |
| --- | --- |
| `MeloXShared/LocalLibrary/Domain` | 数据模型、串行存储事务、浏览、规则、收藏／歌单、移除和统计 |
| `MeloXShared/LocalLibrary/Persistence` | SwiftData V1 → V3、差量持久化、迁移与只读恢复 |
| `MeloXShared/LocalLibrary/Scanning`、`Metadata`、`Artwork` | 有界并发增量扫描、TagLib 读取和封面缓存 |
| `MeloXShared/LocalMusic` | 旧曲库兼容、显示模型、本地播放／歌词桥接 |
| `MeloXDesktop/Features/Library/Local` | 仓库页面、后台浏览投影、索引、智能列表和管理对话框 |
| `Tests/LocalLibrary`、`Tests/LocalMusic`、`Tools/LocalLibrary` | 核心／集成验证和独立验收工具 |

## 构建与验证

使用完整 Xcode 构建原工程；本轮验证环境为 Xcode 27.2。共享核心另有 SwiftPM 测试入口，夹具生成需要 ffmpeg。

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
MELOX_TEST_BOOKMARKS=1 Tools/LocalLibrary/verify_phase1.sh
```

只读真实收藏回归需显式指定路径，输出必须位于音乐目录之外：

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
MELOX_REAL_MUSIC_ROOT="$HOME/Music" \
MELOX_REAL_MUSIC_OUTPUT="$PWD/build/real-music-check" \
swift test -j 4 --scratch-path build/SwiftPM --filter RealMusicTests
```

2026-12-04 验证结果：macOS Debug／Release、iOS Simulator Debug 编译通过；基线 SwiftPM 共 40 项测试，3 项需要额外隔离夹具的测试条件跳过，零失败。真实音乐目录持久化并重开 1,974 首，重复扫描 0 条更新，源文件 stat 与各格式样本摘要保持一致。样本中 3 首 APE 暂不可播放、1 个损坏音频报告扫描问题。桌面端已验证本地 FLAC 播放、LRC 回退、空队列入队及浏览不替换队列；完整 AutoMix 听感回归仍需后续验收。

本页截图来自本地 Release 和真实曲库。独立 `build_preview.sh` 是保留的早期旧后端验收工具，不是桌面主入口。

## 后续

[Phase 3 与 Phase 4 计划](LOCAL_LIBRARY_ROADMAP.md)：安全标签写回、文件整理，以及经典 iTunes Cover Flow。尚未实现自动目录监听、内容级音频去重、CUE 分轨与 NAS 自动重连。
