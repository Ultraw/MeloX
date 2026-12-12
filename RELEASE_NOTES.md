# MeloX Release Notes / MeloX 更新日志

## macOS

### 简体中文

- 合并上游 0.6.1 更新，保留本地收藏同步、半星评分、封面缩放及已验证的后台内存释放实现。
- 增加了 AirPods 系统空间音频支持，可在 macOS 中选择固定或头部跟踪模式（感谢 @zeyugao）
- 增加了本地音乐库，可按歌手、专辑或歌曲浏览封面墙和列表，扫描 FLAC 等音乐文件，管理收藏、评分、普通歌单和智能歌单，并读取内嵌歌词与同名歌词文件（感谢 @Ultraw）
- 增加了歌曲和专辑的 🅴 标志，方便在搜索、曲目列表和播放页区分露骨内容版本
- 修复了切换栏目时标题栏的侧边栏按钮短暂闪烁的问题（感谢 @zeyugao）
- 修复了网易云音乐登录二维码失效的问题
- 修复了歌曲播放结束或切歌后，听歌时长未正确上报到网易云音乐的问题
- 修复了自上传且未匹配网易云曲库的网盘歌曲无法显示内嵌歌词的问题
- 修复了大歌单随机播放容易重复开场的问题。网易云歌曲按云端顺序播放，起点会避开最近听过的歌曲，收藏歌曲页也可直接随机播放
- 更新了 MelismaKit 歌词渲染库，与 iOS 共用同一版本（感谢 @kmgcc）
- 默认开启 MelismaKit 歌词渲染，保留已保存的开关设置
- 优化了隐藏或最小化主窗口后的内存占用，释放曲库列表和封面缓存，后台继续播放并保存播放统计（感谢 @Ultraw）
- 新增曲目卡片五点评分和红色收藏爱心，最小封面档保持同排。
- 本地收藏直接保存数据库；有确定的网易云匹配时自动关联并同步，无匹配或离线时仍可收藏，刷新不清除本地选择。
- 新增智能歌单管理，支持新增、删除、修改名称与筛选条件，并预览当前匹配数量。
- 将本 fork 整理为 macOS 桌面版，移除移动端独立目标及其构建发布流程，保留桌面依赖与原有版权声明。
- 新增独立持久化的本地曲库、多文件夹增量扫描、音频标签读取和封面缓存。
- 新增歌手、专辑、歌曲照片墙与列表，四档封面大小、年代分栏筛选、排序和浮动首字母索引。
- 新增智能播放列表、收藏、评分、普通歌单及歌曲、专辑、歌手分层右键管理。
- 区分仅移除曲库记录与将文件移入废纸篓，操作前提供确认预览，并保存移除记录。
- 修复同目录附带专辑名的歌词文件识别，兼容 Unicode 差异和重复时间行。
- 新增下载目录与文件名设置，默认平铺保存“歌手 - 歌曲名”，支持按专辑分目录和占位符预览。
- 优化桌面搜索与右侧栏：搜索点击展开，主控件避开侧栏，侧栏可调整宽度并从右键菜单进入对应设置。

### English

- Merge upstream 0.6.1 while preserving local favorite sync, half-star ratings, artwork zoom and verified background memory management.
- Added support for Spatial Audio on AirPods, with Fixed and Head Tracked modes available in macOS (thanks to @zeyugao)
- Added a local library with artist, album and song grids and lists, FLAC scanning, favorites, ratings, regular and smart playlists, and support for embedded and sidecar lyrics (thanks to @Ultraw)
- Added an 🅴 badge to distinguish explicit songs and albums in search results, track lists and the player
- Fixed the sidebar button briefly flashing in the title bar when switching sections (thanks to @zeyugao)
- Fixed invalid QR codes when signing in to NetEase Cloud Music
- Fixed listening time reporting to NetEase Cloud Music when a track finishes or is skipped
- Fixed missing embedded lyrics for Cloud Drive uploads without a matching NetEase catalog track
- Fixed repetitive openings when shuffling large playlists. NetEase tracks follow the cloud order, starting past recently played songs. Shuffle is also available in Liked Songs
- Updated the MelismaKit lyrics renderer to the version shared with iOS (thanks to @kmgcc)
- MelismaKit is now enabled by default. Your saved preference is preserved
- Reduced memory use when the main window is hidden or minimized by releasing library views and artwork caches while playback and listening statistics continue (thanks to @Ultraw)
- Added compact five-dot track ratings and red favorite hearts that stay on one line at the smallest artwork size.
- Save local favorites immediately; automatically link and sync confirmed NetEase matches, while unmatched or offline favorites remain available and survive refreshes.
- Added a smart playlist manager for creating, deleting and editing names and rules, with a live matching-track count.
- Made this fork macOS-only, removing independent mobile targets and their build/release flows while retaining desktop dependencies and original notices.
- Added a persistent local library, incremental scanning across multiple folders, audio-tag reading and artwork caching.
- Added artist, album and song walls and lists, four artwork sizes, decade columns, sorting and a floating alphabet index.
- Added smart playlists, favorites, ratings, local playlists and context menus tailored to tracks, albums and artists.
- Separated library-only removal from Move to Trash, with confirmation previews and removal records.
- Fixed album-suffixed lyric sidecar matching, Unicode differences and duplicate timestamp handling.
- Added download folder and filename preferences: flat Artist - Title names by default, optional album folders and placeholder previews.
- Updated desktop search and inspectors: expandable search, toolbar clearance, adjustable sidebar widths and context-menu settings shortcuts.
