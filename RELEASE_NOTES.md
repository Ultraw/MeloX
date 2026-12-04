# MeloX Release Notes / MeloX 更新日志

## macOS

### 简体中文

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
