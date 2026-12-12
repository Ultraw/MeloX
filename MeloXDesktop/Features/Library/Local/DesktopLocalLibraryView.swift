import SwiftUI
import UniformTypeIdentifiers

/// Dialog bridges can outlive the page's native navigation host. Keep their
/// cached actions from owning the library page and all its row closures.
private struct DesktopLibraryErrorAlert: ViewModifier {
    let model: DesktopLibraryModel

    func body(content: Content) -> some View {
        let owner = model
        content.alert("操作未完成", isPresented: Binding(
            get: { [weak owner] in owner?.error != nil },
            set: { [weak owner] in if !$0 { owner?.error = nil } }
        )) { [weak owner] in
            Button("好") { [weak owner] in owner?.error = nil }
        } message: { [weak owner] in
            Text(owner?.error ?? "")
        }
    }
}

struct DesktopLocalLibraryView: View {
    private enum Mode: String, CaseIterable { case artists = "歌手", albums = "专辑", songs = "歌曲" }
    private enum Layout: String { case wall, list }
    private typealias Column = DesktopLibraryColumn
    @Environment(DesktopAppModel.self) private var appModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.desktopWindowContentVisible) private var windowContentVisible
    @LocalMusicViewState private var model: DesktopLibraryModel
    @AppStorage("localLibrary.v2.mode") private var mode = Mode.artists.rawValue
    @AppStorage("localLibrary.v2.artists.layout") private var artistLayout = Layout.wall.rawValue
    @AppStorage("localLibrary.v2.albums.layout") private var albumLayout = Layout.wall.rawValue
    @AppStorage("localLibrary.v2.songs.layout") private var songLayout = Layout.wall.rawValue
    @AppStorage("localLibrary.v2.artists.ascending") private var artistsAscending = true
    @AppStorage("localLibrary.v2.albums.ascending") private var albumsAscending = true
    @AppStorage("localLibrary.v2.songs.ascending") private var songsAscending = true
    @AppStorage("localLibrary.v2.wallSize") private var savedWallSize = 2
    @AppStorage("localLibrary.v2.columnBrowser") private var showBrowser = true
    @AppStorage("localLibrary.v2.columns") private var savedColumns = "track,title,artist,album,duration,quality,rating,plays"
    @LocalMusicViewState private var query = ""
    @LocalMusicViewState private var columns = LocalLibraryColumnSelection()
    @LocalMusicViewState private var selectedRows = Set<UUID>()
    @AppStorage("localLibrary.v3.source") private var librarySource = "all"
    @LocalMusicViewState private var editingPlaylist: LocalSmartPlaylist?
    @State private var showingSmartPlaylistManager = false
    @State private var showingWallSize = false
    @State private var showingRefreshReport = false
    @State private var showingRefreshSummary = true
    @State private var refreshSummaryID = UUID()
    @LocalMusicViewState private var playlistDraft: DesktopPlaylistDraft?
    @LocalMusicViewState private var infoSelection: DesktopLibrarySelection?
    @LocalMusicViewState private var removalSelection: DesktopLibrarySelection?
    @LocalMusicViewState private var showingRemoved = false
    @LocalMusicViewState private var artistSongs = false
    @LocalMusicViewState private var usePlaylistOrder = true
    @LocalMusicViewState private var songSorting = Column.title
    @LocalMusicViewState private var detailSorting = Column.track
    @LocalMusicViewState private var detailAscending = true
    @LocalMusicViewState private var importingFolder = false
    @LocalMusicViewState private var importingLyrics = false
    @LocalMusicViewState private var lyricsID: Int?
    @LocalMusicViewState private var albumID: Int?
    @LocalMusicViewState private var artistID: Int?
    var nowPlayingID: Int?
    var initialAlbumID: Int?
    var initialArtistID: Int?
    let onImportLyrics: (URL, Int) async throws -> Void
    let onPlay: ([LocalMusicTrack], Int?) -> Void

    /// State belongs to the scene, independently of its native navigation host.
    final class Session {
        let model = DesktopLibraryModel()
        var browse: BrowseState?
    }
    struct BrowseState {
        var query: String
        var columns: LocalLibraryColumnSelection
        var selectedRows: Set<UUID>
        var albumID: Int?
        var artistID: Int?
        var artistSongs: Bool
        var usePlaylistOrder: Bool
        var songSorting: DesktopLibraryColumn
        var detailSorting: DesktopLibraryColumn
        var detailAscending: Bool
    }
    private let session: Session

    init(session: Session, nowPlayingID: Int?, initialAlbumID: Int?, initialArtistID: Int?,
         onImportLyrics: @escaping (URL, Int) async throws -> Void,
         onPlay: @escaping ([LocalMusicTrack], Int?) -> Void) {
        self.session = session
        self.nowPlayingID = nowPlayingID
        self.initialAlbumID = initialAlbumID
        self.initialArtistID = initialArtistID
        self.onImportLyrics = onImportLyrics
        self.onPlay = onPlay
        _model = State(initialValue: session.model)
        let saved = session.browse
        _query = State(initialValue: saved?.query ?? "")
        _columns = State(initialValue: saved?.columns ?? LocalLibraryColumnSelection())
        _selectedRows = State(initialValue: saved?.selectedRows ?? [])
        _albumID = State(initialValue: saved?.albumID ?? initialAlbumID)
        _artistID = State(initialValue: saved?.artistID ?? initialArtistID)
        _artistSongs = State(initialValue: saved?.artistSongs ?? false)
        _usePlaylistOrder = State(initialValue: saved?.usePlaylistOrder ?? true)
        _songSorting = State(initialValue: saved?.songSorting ?? .title)
        _detailSorting = State(initialValue: saved?.detailSorting ?? .track)
        _detailAscending = State(initialValue: saved?.detailAscending ?? true)
    }

    private var playlistID: UUID? { librarySource.split(separator: ":").last.flatMap { UUID(uuidString: String($0)) } }
    private var currentPlaylist: LocalSmartPlaylist? {
        librarySource.hasPrefix("smart:") ? model.snapshot.smartPlaylists.first { $0.id == playlistID } : nil
    }
    private var manualPlaylist: LocalPlaylist? {
        librarySource.hasPrefix("manual:") ? model.snapshot.userContent.playlists.first { $0.id == playlistID } : nil
    }
    private var sourceName: String {
        currentPlaylist?.name ?? manualPlaylist?.name ?? (librarySource == "favorites" ? "仅显示收藏" : "所有音乐")
    }
    @State private var songTableJump = DesktopSongTableJump()
    @State private var projectionStorage = DesktopLibraryProjectionStorage()
    private var projection: DesktopLibraryProjection { projectionStorage.value }
    @LocalMusicViewState private var projectedQuery = ""
    private var rows: [LocalTrack] { projection.rows }
    private var orderedArtists: [LocalMusicArtist] { projection.artists }
    private var orderedAlbums: [LocalMusicAlbum] { projection.albums }
    private var projectionKey: DesktopLibraryProjection.Key {
        .init(revision: model.generation, now: model.now, source: librarySource, mode: mode, query: query,
              columns: columns, albumID: albumID, artistID: artistID, sorting: sorting, ascending: ascending,
              artistsAscending: artistsAscending, albumsAscending: albumsAscending, playlistOrder: usePlaylistOrder,
              songsOnly: collection == .songs, showBrowser: showBrowser)
    }
    private var sorting: Column {
        get { albumID == nil ? songSorting : detailSorting }
        nonmutating set {
            if albumID == nil { songSorting = newValue } else { detailSorting = newValue }
        }
    }
    private var ascending: Bool {
        get { albumID == nil ? songsAscending : detailAscending }
        nonmutating set {
            if albumID == nil { songsAscending = newValue } else { detailAscending = newValue }
        }
    }
    private var visibleColumns: [Column] { Column.allCases.filter { $0 == .title || savedColumns.split(separator: ",").contains(Substring($0.rawValue)) } }
    private var collection: Mode {
        if albumID != nil || artistSongs || mode == Mode.songs.rawValue { return .songs }
        return mode == Mode.artists.rawValue && artistID == nil ? .artists : .albums
    }
    private var indexItems: [LocalLibraryAlphabetIndex.Item] {
        switch collection {
        case .artists: projection.artistIndex
        case .albums: projection.albumIndex
        case .songs: projection.songIndex
        }
    }
    private var layout: Binding<String> {
        switch collection {
        case .artists: $artistLayout
        case .albums: $albumLayout
        case .songs: $songLayout
        }
    }
    private var showsList: Bool { layout.wrappedValue == Layout.list.rawValue }
    private var wallSize: Int { LocalLibraryWallScale.clamped(savedWallSize) }
    private var wallSizeSelection: Binding<Double> {
        Binding(get: { Double(wallSize) }, set: {
            let updated = LocalLibraryWallScale.clamped(Int($0.rounded()))
            if updated != savedWallSize, !DesktopLibraryWallZoomSurface.requestLevel(updated) { savedWallSize = updated }
        })
    }

    @ViewBuilder private var content: some View {
        if windowContentVisible { indexedContent } else { Color.clear }
    }

    private var indexedContent: some View {
        DesktopLibraryIndexedContent(items: indexItems, scrollToTrack: songTableJump.scroll(to:)) {
            if showsList, model.loadState == .ready, !rows.isEmpty {
                if collection == .songs { trackList } else { collectionList }
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        scrollingHeader
                        wallOrEmpty
                    }.frame(maxWidth: .infinity).padding(.bottom, 24)
                }
            }
        }
    }
    private var scrollingHeader: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let reason = model.snapshot.readOnlyReason {
                HStack {
                    Label("只读恢复模式", systemImage: "exclamationmark.triangle")
                    Text("部分记录需要修复，原始数据库已保留。")
                    Spacer()
                    Button("查看详情") { model.error = reason }
                }.font(.callout).padding(.horizontal, 34).padding(.vertical, 10)
                Divider()
            }
            if showBrowser {
                HSplitView {
                    facet("年代", values: projection.decades, selection: $columns.decades)
                    facet("专辑艺术家", values: projection.albumArtists, selection: $columns.artists)
                    facet("专辑", values: projection.albumFacets, selection: $columns.albums)
                }.frame(height: 180)
                Divider()
            }
            if albumID != nil || artistID != nil {
                HStack {
                    Button { albumID = nil; artistID = nil; artistSongs = false } label: { Label("返回曲库", systemImage: "chevron.left") }
                    Text(rows.first.map(\.displayTrack).map { albumID != nil ? $0.albumName : $0.artistName } ?? "收藏").font(.headline)
                    Spacer()
                    Button("播放", systemImage: "play.fill") { play(rows) }
                }.padding(.horizontal, 34).padding(.vertical, 16)
            }
        }
    }
    @ViewBuilder private var wallOrEmpty: some View {
            if model.loadState == .loading {
                ProgressView("正在打开本地音乐库…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.loadState == .failed {
                ContentUnavailableView {
                    Label("音乐库未能打开", systemImage: "exclamationmark.triangle")
                } description: { Text(model.loadFailure ?? "请重试。") }
                actions: {
                    Button("重试") { Task { await model.load() } }
                    Button("重新授权音乐文件夹") { importingFolder = true }
                }
            } else if model.snapshot.tracks.isEmpty && !model.busy {
                ContentUnavailableView {
                    Label("建立你的音乐仓库", systemImage: "square.grid.2x2")
                } description: { Text("添加音乐文件夹，按专辑、歌手和标签浏览收藏。") }
                actions: { Button("添加音乐文件夹") { importingFolder = true } }
            } else if rows.isEmpty {
                ContentUnavailableView.search(text: query)
            } else { wall }
    }
    var body: some View {
        content.background(.background).navigationTitle("本地音乐")
        .modifier(DesktopToolbarSearch(text: $query, prompt: "歌曲、专辑、艺人、流派或格式",
                                      isEnabled: !appModel.ui.isNowPlayingPresented))
        .toolbar {
            if !appModel.ui.isNowPlayingPresented {
                if #available(macOS 26.0, *) {
                    ToolbarSpacer(.flexible)
                    ToolbarItem { refreshStatus }
                        .sharedBackgroundVisibility(.hidden)
                    ToolbarItemGroup { libraryImportActions }
                    ToolbarSpacer(.fixed)
                    ToolbarItem {
                        HStack(spacing: 12) { libraryPlaylistControls }
                            .padding(.horizontal, 8).font(.system(size: 17))
                            .buttonStyle(.borderless).menuStyle(.borderlessButton).fixedSize()
                    }
                    ToolbarSpacer(.fixed)
                    ToolbarItem {
                        HStack(spacing: 12) { libraryDisplayControls }
                            .padding(.horizontal, 8).font(.system(size: 17))
                            .buttonStyle(.borderless).menuStyle(.borderlessButton).fixedSize()
                    }
                } else {
                    ToolbarItemGroup {
                        Spacer()
                        refreshStatus
                        libraryImportActions
                        libraryPlaylistControls
                        libraryDisplayControls
                    }
                }
            }
        }
        .background {
            DesktopLocalLibraryToolbarAlignment(isEnabled: !appModel.ui.isNowPlayingPresented)
                .frame(width: 0, height: 0).allowsHitTesting(false)
        }
        .task {
            if model.loadState != .ready { await model.load() }
            else { await model.reload() }
            model.configureCloudFavorites(api: appModel.api, library: appModel.library, settings: appModel.settings)
            await model.cloudFavorites?.sync()
        }
        .onDisappear {
            session.browse = BrowseState(query: query, columns: columns, selectedRows: selectedRows,
                albumID: albumID, artistID: artistID, artistSongs: artistSongs,
                usePlaylistOrder: usePlaylistOrder, songSorting: songSorting,
                detailSorting: detailSorting, detailAscending: detailAscending)
            projectionStorage.value = DesktopLibraryProjection()
        }
        .task(id: windowContentVisible) {
            guard windowContentVisible else { return }
            await model.reload()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { break }
                if windowContentVisible {
                    await model.reload()
                    if scenePhase == .active { await model.cloudFavorites?.sync() }
                }
            }
        }
        .task(id: appModel.library.songFavoritesRevision) {
            await model.cloudFavorites?.sync(remoteChanged: true)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await model.cloudFavorites?.sync() } }
        }
        .task(id: ProjectionRequest(key: projectionKey, isVisible: windowContentVisible)) {
            guard windowContentVisible else {
                projectionStorage.value = DesktopLibraryProjection()
                return
            }
            guard model.generation > 0 else { return }
            let key = projectionKey
            if key.query != projectedQuery {
                do { try await Task.sleep(for: .milliseconds(280)) } catch { return }
            }
            let snapshot = model.snapshot
            let worker = Task.detached(priority: .userInitiated) { DesktopLibraryProjection.make(snapshot: snapshot, key: key) }
            let value = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled else { return }
            projectionStorage.value = value; projectedQuery = key.query
            columns = value.columns
            selectedRows.formIntersection(Set(value.rows.map(\.id)))
        }
        .onChange(of: librarySource) {
            albumID = nil; artistID = nil; artistSongs = false; usePlaylistOrder = true
            if manualPlaylist != nil { mode = Mode.songs.rawValue }
        }
        .onChange(of: showsList) { showingWallSize = false }
        .fileImporter(isPresented: $importingFolder, allowedContentTypes: [.folder], allowsMultipleSelection: false) { result in
            Task {
                do { if let url = try result.get().first { await model.addFolder(url) } }
                catch { model.error = error.localizedDescription }
            }
        }
        .fileImporter(isPresented: $importingLyrics, allowedContentTypes: LocalLyricsDocument.contentTypes, allowsMultipleSelection: false) { result in
            Task {
                do { if let id = lyricsID, let url = try result.get().first { try await onImportLyrics(url, id) } }
                catch { model.error = error.localizedDescription }
            }
        }
        .sheet(item: $editingPlaylist) { playlist in
            SmartPlaylistEditor(draft: playlist) { updated in Task { if await model.save(updated) { librarySource = "smart:\(updated.id)" } } }
        }
        .sheet(isPresented: $showingRefreshReport) { DesktopLibraryRefreshReportSheet(model: model) }
        .onChange(of: model.refreshCompletionID) { revealRefreshSummary() }
        .onChange(of: model.notice) { if model.notice != nil { revealRefreshSummary() } }
        .task(id: refreshSummaryID) {
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            showingRefreshSummary = false
        }
        .sheet(isPresented: $showingSmartPlaylistManager) { DesktopSmartPlaylistManager(model: model) }
        .onChange(of: model.snapshot.smartPlaylists.map(\.id)) { _, ids in
            if librarySource.hasPrefix("smart:"), let playlistID, !ids.contains(playlistID) { librarySource = "all" }
        }
        .sheet(item: $playlistDraft) { draft in
            DesktopLocalPlaylistEditor(playlist: draft.playlist) { await model.saveManual($0) }
        }
        .sheet(item: $infoSelection) { DesktopLibraryInfoSheet(selection: $0) }
        .sheet(item: $removalSelection) { selection in
            DesktopLibraryRemovalSheet(selection: selection, protectedPlaybackID: appModel.player.currentSong?.id) { trash in
                if trash, selection.tracks.contains(where: { Int($0.playbackID) == appModel.player.currentSong?.id }) {
                    model.error = "选中包含当前播放文件，请先切换曲目，或仅从曲库移除。"; return false
                }
                return await model.remove(selection, trash: trash)
            }
        }
        .sheet(isPresented: $showingRemoved) {
            DesktopRemovedTracksSheet(removals: model.snapshot.userContent.removals) { await model.restore($0) }
        }
        .task(id: model.notice) {
            guard model.notice != nil else { return }
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            model.notice = nil
        }
        .modifier(DesktopLibraryErrorAlert(model: model))
    }

    private struct ProjectionRequest: Equatable {
        let key: DesktopLibraryProjection.Key
        let isVisible: Bool
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .bottom, spacing: 24) {
                Text("本地音乐库").font(.system(size: 32, weight: .bold))
                Spacer(minLength: 0)
                DesktopLibrarySortPicker(selection: $mode, titles: Mode.allCases.map(\.rawValue),
                                         ascending: [artistsAscending, albumsAscending, songsAscending]) { value in
                    albumID = nil; artistID = nil; artistSongs = false
                    switch Mode(rawValue: value) {
                    case .artists: artistsAscending.toggle()
                    case .albums: albumsAscending.toggle()
                    case .songs: songsAscending.toggle()
                    case nil: break
                    }
                }.frame(width: 180, height: 24)
                    .onChange(of: mode) { albumID = nil; artistID = nil; artistSongs = false }
            }
            if columns != LocalLibraryColumnSelection() {
                HStack {
                    Text("筛选：\(columns.decades.count) 项年代 · \(columns.artists.count) 项专辑艺术家 · \(columns.albums.count) 项专辑")
                    Spacer()
                    Button("清除筛选") { columns = LocalLibraryColumnSelection() }
                }.font(.caption).foregroundStyle(.secondary)
            }
        }.padding(.horizontal, 34).padding(.top, 28).padding(.bottom, 20)
    }
    private func revealRefreshSummary() {
        showingRefreshSummary = true
        refreshSummaryID = UUID()
    }
    private var refreshSummary: String {
        var parts = ["\(model.snapshot.tracks.count) 首 · \(model.albumCount) 张专辑"]
        if let scan = model.refreshReport.scan {
            parts.append(scan.cancelled ? "刷新已取消" : "新增 \(scan.added) · 更新 \(scan.updated)")
        }
        if let sync = model.cloudFavorites { parts.append(sync.status) }
        if !model.refreshProblems.isEmpty { parts.append("\(model.refreshProblems.count) 项问题") }
        if let notice = model.notice { parts.append(notice) }
        return parts.joined(separator: " · ")
    }
    @ViewBuilder private var refreshStatus: some View {
        if model.busy || showingRefreshSummary || !model.refreshProblems.isEmpty {
            HStack(spacing: 6) {
                if model.busy { ProgressView().controlSize(.small) }
                Button {
                    showingRefreshReport = true
                } label: {
                    Text(model.busy ? model.activity : showingRefreshSummary ? refreshSummary : "\(model.refreshProblems.count) 项问题 · 查看报告")
                        .lineLimit(1).truncationMode(.middle)
                }.buttonStyle(.plain)
                    .help(model.busy ? "查看刷新进度与报告" : refreshSummary)
                    .accessibilityLabel("曲库刷新报告")
                if model.isScanning { Button("取消") { model.cancelScan() }.buttonStyle(.plain) }
            }.font(.caption).foregroundStyle(model.refreshProblems.isEmpty ? Color.secondary : Color.orange)
                .frame(maxWidth: 360)
        }
    }
    private var libraryImportActions: some View {
        Group {
            Button("刷新曲库", systemImage: "arrow.clockwise") { model.scan() }
                .contextMenu { Button("查看最近刷新报告") { showingRefreshReport = true } }
                .help(appModel.library.isLoggedIn ? "扫描本地音乐并重新匹配网易云收藏" : "增量扫描音乐文件夹").disabled(model.busy)
            Button("添加文件夹", systemImage: "folder.badge.plus") { importingFolder = true }
                .help("添加音乐文件夹").disabled(model.busy)
        }.labelStyle(.iconOnly).foregroundStyle(.primary).tint(.primary)
    }
    private var libraryPlaylistControls: some View {
        Group {
            playlistMenu.tint(.primary)
            Menu {
                Picker("播放列表", selection: $librarySource) {
                    Text("所有音乐").tag("all")
                    Text("仅显示收藏").tag("favorites")
                    if !model.snapshot.userContent.playlists.isEmpty {
                        Section("本地歌单") {
                            ForEach(model.snapshot.userContent.playlists) { Text($0.name).tag("manual:\($0.id)") }
                        }
                    }
                    if !model.snapshot.smartPlaylists.isEmpty {
                        Section("智能歌单") {
                            ForEach(model.snapshot.smartPlaylists) { Text($0.name).tag("smart:\($0.id)") }
                        }
                    }
                }.pickerStyle(.inline)
            } label: {
                Label("切换播放列表", systemImage: "music.note.list")
                    .foregroundStyle(currentPlaylist != nil ? Color.accentColor : Color.primary)
            }
                .tint(currentPlaylist != nil ? Color.accentColor : Color.primary)
                .id(currentPlaylist != nil)
                .help(currentPlaylist != nil ? "正在使用智能歌单：\(sourceName)" : "切换播放列表：\(sourceName)")
                .accessibilityValue(currentPlaylist != nil ? "智能歌单：\(sourceName)" : sourceName)
        }.labelStyle(.iconOnly).foregroundStyle(.primary)
    }
    private var libraryDisplayControls: some View {
        Group {
            Toggle(isOn: $showBrowser) {
                Label("多栏浏览器", systemImage: "rectangle.split.3x1")
            }.toggleStyle(.button).help("显示或隐藏多栏浏览器").accessibilityLabel("多栏浏览器")
            Button {
                layout.wrappedValue = showsList ? Layout.wall.rawValue : Layout.list.rawValue
            } label: {
                Label {
                    Text("切换显示方式")
                } icon: {
                    if showsList {
                        FourLineIcon().stroke(style: StrokeStyle(lineWidth: 1.3, lineCap: .round))
                            .frame(width: 16, height: 13)
                    } else {
                        Image(systemName: "square.grid.2x2")
                    }
                }
            }.accessibilityValue(showsList ? "列表" : "照片墙")
                .help(showsList ? "当前为列表，点击切换为照片墙" : "当前为照片墙，点击切换为列表")
            if showsList {
                columnsMenu.disabled(collection != .songs)
            } else {
                Button {
                    showingWallSize.toggle()
                } label: {
                    Label("照片墙大小", systemImage: "slider.horizontal.3")
                }
                .help("照片墙大小：第 \(wallSize) 档，共 4 档；双指捏合或 ⌘+/⌘− 调整")
                .accessibilityLabel("照片墙大小")
                .accessibilityValue("\(wallSize)/4")
                .popover(isPresented: $showingWallSize, arrowEdge: .top) {
                    wallSizeControl.padding(4)
                }
            }
        }.labelStyle(.iconOnly).foregroundStyle(.primary).tint(.primary)
    }
    private var playlistMenu: some View {
        Menu {
            Button("新建本地歌单…") { playlistDraft = .init(playlist: LocalPlaylist(name: "新建歌单")) }
            Button("新建智能播放列表…") { editingPlaylist = LocalSmartPlaylist() }
            Button("智能歌单管理…", systemImage: "slider.horizontal.3") { showingSmartPlaylistManager = true }
            if let manualPlaylist {
                Divider()
                Button("重命名本地歌单…") { playlistDraft = .init(playlist: manualPlaylist) }
                Button("删除本地歌单", role: .destructive) {
                    Task { await model.deleteManual(manualPlaylist.id); librarySource = "all" }
                }
            }
            if let currentPlaylist {
                Button("编辑智能播放列表…") { editingPlaylist = currentPlaylist }
                Button("删除智能播放列表", role: .destructive) {
                    Task { if await model.deletePlaylist(currentPlaylist.id) { librarySource = "all" } }
                }
            }
            Divider()
            Button("已移除曲目…") { showingRemoved = true }
        } label: { Label("歌单管理", systemImage: "sparkles") }
            .help("新建歌单与管理智能歌单")
    }
    private var columnsMenu: some View {
        Menu {
            ForEach(Column.allCases.filter { $0 != .title }, id: \.self) { column in
                Toggle(column.label, isOn: Binding(get: { visibleColumns.contains(column) }, set: { visible in
                    var saved = Set(savedColumns.split(separator: ",").map(String.init))
                    if visible { saved.insert(column.rawValue) } else { saved.remove(column.rawValue) }
                    savedColumns = saved.sorted().joined(separator: ",")
                }))
            }
        } label: { Label("自定义歌曲列", systemImage: "list.bullet.rectangle") }.help("自定义歌曲列")
    }
    private func facet(_ title: String, values: [LocalLibraryFacet], selection: Binding<Set<String>>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.caption.weight(.semibold))
                Spacer()
                Button("全部") { selection.wrappedValue = [] }.buttonStyle(.plain).foregroundStyle(.tint)
            }.padding(.horizontal, 12).padding(.top, 8)
            List(values, selection: selection) { value in
                HStack { Text(value.label).lineLimit(1); Spacer(); Text(String(value.count)).foregroundStyle(.tertiary) }
                    .font(.caption).tag(value.id)
            }.listStyle(.plain)
        }.frame(minWidth: 150)
    }
    private var wall: some View {
            DesktopLibraryWallLayout(isEnabled: !appModel.ui.isNowPlayingPresented,
                itemCount: collection == .artists ? orderedArtists.count : collection == .albums ? orderedAlbums.count : rows.count) { tileWidth in
                if collection == .artists {
                    ForEach(orderedArtists) { artist in
                        VStack(alignment: .leading, spacing: 8) {
                            Button { artistID = artist.id } label: {
                                LocalMusicArtworkView(url: artist.albums.first?.artworkURL, circular: true, pointSize: tileWidth)
                            }.buttonStyle(.plain)
                            Text(artist.name).font(.headline).lineLimit(1)
                            Text("\(artist.albums.count) 张专辑 · \(artist.tracks.count) 首").font(.caption).foregroundStyle(.secondary)
                        }.contextMenu { itemActions(artistSelection(artist)) }

                    }
                } else if collection == .albums {
                    ForEach(orderedAlbums) { album in
                        VStack(alignment: .leading, spacing: 7) {
                            Button { albumID = album.id; sorting = .track; ascending = true } label: { LocalMusicArtworkView(url: album.artworkURL, pointSize: tileWidth) }.buttonStyle(.plain)
                            Text(album.title).font(.headline).lineLimit(1)
                            Text(album.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            Text("\(album.tracks.count) 首").font(.caption2).foregroundStyle(.tertiary)
                        }.contextMenu { itemActions(albumSelection(album)) }

                    }
                } else {
                    ForEach(rows) { track in songCard(track, tileWidth: tileWidth) }
                }
            }
    }
    private var wallSizeControl: some View {
        HStack(spacing: 10) {
            Image(systemName: "square.grid.3x3").font(.system(size: 11)).foregroundStyle(.secondary).accessibilityHidden(true)
            Slider(value: wallSizeSelection, in: 1...4, step: 1) {
                Text("照片墙大小")
            }.labelsHidden().controlSize(.small).frame(width: 116)
                .accessibilityValue("第 \(wallSize) 档，共 4 档")
                .help("分四档调节照片墙大小；也可双指捏合或按 ⌘+/⌘−")
            Image(systemName: "square.grid.2x2").font(.system(size: 14)).foregroundStyle(.secondary).accessibilityHidden(true)
            Text("\(wallSize)/4").font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 24)
        }.padding(.horizontal, 14).padding(.vertical, 10)
    }
    private var collectionList: some View {
        List {
            scrollingHeader.listRowInsets(EdgeInsets()).listRowSeparator(.hidden).listRowBackground(Color.clear)
            if collection == .artists {
                ForEach(orderedArtists) { artist in
                    Button { artistID = artist.id } label: {
                        HStack(spacing: 14) {
                            LocalMusicArtworkView(url: artist.albums.first?.artworkURL, circular: true, pointSize: 52).frame(width: 52, height: 52)
                            Text(artist.name).font(.headline).lineLimit(1)
                            Spacer()
                            Text("\(artist.albums.count) 张专辑 · \(artist.tracks.count) 首").foregroundStyle(.secondary)
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                        }.padding(.vertical, 5).contentShape(.rect)
                    }.buttonStyle(.plain)
                        .contextMenu { itemActions(artistSelection(artist)) }

                }
            } else {
                ForEach(orderedAlbums) { album in
                    Button { albumID = album.id; sorting = .track; ascending = true } label: {
                        HStack(spacing: 14) {
                            LocalMusicArtworkView(url: album.artworkURL, pointSize: 52).frame(width: 52, height: 52)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(album.title).font(.headline).lineLimit(1)
                                Text(album.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            Text([album.year.map(String.init), "\(album.tracks.count) 首"].compactMap { $0 }.joined(separator: " · "))
                                .foregroundStyle(.secondary)
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                        }.padding(.vertical, 5).contentShape(.rect)
                    }.buttonStyle(.plain)
                        .contextMenu { itemActions(albumSelection(album)) }

                }
            }
        }.listStyle(.inset(alternatesRowBackgrounds: true))
    }
    private func songCard(_ track: LocalTrack, tileWidth: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            LocalMusicArtworkView(url: track.displayTrack.artworkURL, pointSize: tileWidth)
                .overlay(alignment: .bottomTrailing) {
                    Button { play(rows, start: track.id) } label: {
                        Image(systemName: "play.fill").font(.body).padding(10).background(.regularMaterial, in: .circle)
                    }.buttonStyle(.plain).padding(8).help("播放 \(track.title)").accessibilityLabel("播放 \(track.title)")
                }
            Text(track.title).font(.headline).lineLimit(1)
                .foregroundStyle(nowPlayingID == Int(track.playbackID) ? Color.accentColor : .primary)
            HStack(spacing: 4) {
                Text(track.artist ?? "未知艺术家").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 0)
                songFeedback(track)
            }
            HStack {
                Text(track.album ?? "未知专辑").lineLimit(1)
                Spacer(minLength: 4)
                Text(track.displayTrack.durationText).monospacedDigit()
            }.font(.caption2).foregroundStyle(.tertiary)
        }.contentShape(.rect)
            .opacity(track.availability == .available && track.metadata.isPlayable ? 1 : 0.5)
            .onTapGesture(count: 2) { play(rows, start: track.id) }
            .contextMenu { itemActions(.init(scope: .songs, title: track.title, tracks: [track])) }
            .accessibilityElement(children: .contain)
    }
    private func songFeedback(_ track: LocalTrack) -> some View {
        DesktopSongFeedback(
            title: track.title, rating: model.snapshot.rating(for: track),
            isFavorite: model.snapshot.userContent.favorites.contains(.init(kind: .song, key: track.id.uuidString)),
            favoriteHint: model.cloudFavorites?.hint(for: track, state: model.snapshot) ?? "网易云收藏待同步",
            isReadOnly: model.busy || model.snapshot.readOnlyReason != nil,
            rate: { await model.rate($0, ids: [track.id]) },
            toggleFavorite: { await model.favorite(.init(scope: .songs, title: track.title, tracks: [track])) }
        )
    }
    private var trackList: some View {
        let columns = visibleColumns
        let headings =
            HStack(spacing: 12) {
                ForEach(columns, id: \.self) { column in
                    Button {
                        usePlaylistOrder = false
                        if sorting == column { ascending.toggle() } else { sorting = column; ascending = true }
                    } label: {
                        HStack(spacing: 4) { Text(column.label); if sorting == column && !(manualPlaylist != nil && usePlaylistOrder) { Image(systemName: ascending ? "chevron.up" : "chevron.down").font(.caption2) } }
                            .frame(width: column.width, alignment: .leading)
                    }.buttonStyle(.plain)
                }
                Spacer(minLength: 0)
            }.font(.caption.weight(.medium)).foregroundStyle(.secondary).padding(.horizontal, 16).padding(.vertical, 10)
        return GeometryReader { geometry in
            DesktopNativeSongTable(
                tracks: projection.songListRows,
                lookup: { projectionStorage.value.song(at: $0) },
                width: columns.reduce(CGFloat(32)) { $0 + $1.width + 12 },
                columns: columns,
                isCurrent: { nowPlayingID == Int($0.playbackID) },
                selection: Binding(get: { selectedRows }, set: { if windowContentVisible { selectedRows = $0 } }),
                jump: songTableJump,
                header: AnyView(scrollingHeader.frame(width: geometry.size.width, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)),
                headings: AnyView(headings),
                feedback: { track in AnyView(
                    DesktopSongFeedback(
                        title: track.title, rating: model.snapshot.rating(for: track),
                        isFavorite: model.snapshot.userContent.favorites.contains(.init(kind: .song, key: track.id.uuidString)),
                        favoriteHint: model.cloudFavorites?.hint(for: track, state: model.snapshot) ?? "本地收藏",
                        isReadOnly: model.busy || model.snapshot.readOnlyReason != nil,
                        rate: { await model.rate($0, ids: [track.id]) },
                        toggleFavorite: { await model.favorite(.init(scope: .songs, title: track.title, tracks: [track])) }
                    ).frame(width: Column.rating.width, alignment: .trailing)
                ) },
                menu: { AnyView(trackActions($0)) },
                activate: { ids in
                    if let track = rows.first(where: { ids.contains($0.id) }) { play(rows, start: track.id) }
                }
            )
        }
    }
    private func trackActions(_ ids: Set<UUID>) -> some View {
        let tracks = rows.filter { ids.contains($0.id) }
        return itemActions(.init(scope: .songs, title: tracks.count == 1 ? tracks[0].title : "所选 \(tracks.count) 首歌曲", tracks: tracks))
    }
    private func albumSelection(_ album: LocalMusicAlbum) -> DesktopLibrarySelection {
        let tracks = album.tracks.compactMap { projection.track(playbackID: $0.id) }
            .sorted { LocalMusicTrack.albumOrder($0.displayTrack, $1.displayTrack) }
        return .init(scope: .album, title: album.title, tracks: tracks)
    }
    private func artistSelection(_ artist: LocalMusicArtist) -> DesktopLibrarySelection {
        let tracks = artist.albums.flatMap(\.tracks).compactMap { projection.track(playbackID: $0.id) }
        return .init(scope: .artist, title: artist.name, tracks: tracks)
    }
    private func itemActions(_ selection: DesktopLibrarySelection) -> some View {
        Group {
            if !selection.tracks.isEmpty {
                Button("播放所示 \(selection.tracks.count) 首", systemImage: "play.fill") { play(selection.tracks) }
                if selection.scope == .artist {
                    Button("随机播放所示曲目", systemImage: "shuffle") { play(selection.tracks.shuffled()) }
                }
                Button("下一首播放（\(selection.tracks.count) 首）", systemImage: "text.line.first.and.arrowtriangle.forward") { enqueue(selection, next: true) }
                Button("加入播放队列（\(selection.tracks.count) 首）", systemImage: "text.append") { enqueue(selection, next: false) }
                Divider()
                let favorite = selection.favoriteKeys.isSubset(of: model.snapshot.userContent.favorites)
                Button("\(favorite ? "取消收藏" : "收藏")\(selection.objectName)", systemImage: favorite ? "heart.fill" : "heart") {
                    Task { await model.favorite(selection) }
                }.disabled(model.busy)
                if selection.scope != .artist {
                    Menu(selection.scope == .album ? "为所示 \(selection.tracks.count) 首评分" : "评分") {
                        ForEach(0...5, id: \.self) { rating in
                            let matches = selection.tracks.allSatisfy { model.snapshot.rating(for: $0) == Double(rating) }
                            Button { Task { await model.rate(rating, ids: selection.ids) } } label: {
                                if matches { Label(rating == 0 ? "未评分" : String(repeating: "★", count: rating), systemImage: "checkmark") }
                                else { Text(rating == 0 ? "清除评分" : String(repeating: "★", count: rating)) }
                            }
                        }
                    }.disabled(model.busy)
                }
                Menu("添加到歌单（\(selection.tracks.count) 首）") {
                    Button("新建歌单…", systemImage: "plus") {
                        playlistDraft = .init(playlist: LocalPlaylist(name: selection.scope == .songs ? "新建歌单" : selection.title,
                                                                   trackIDs: selection.tracks.map(\.id)))
                    }
                    if !model.snapshot.userContent.playlists.isEmpty {
                        Divider()
                        ForEach(model.snapshot.userContent.playlists) { playlist in
                            Button(playlist.name) { Task { await model.add(selection.tracks, to: playlist) } }
                        }
                    }
                }.disabled(model.busy)
                Divider()
                if selection.scope == .artist, let first = selection.tracks.first {
                    Button("查看所示专辑", systemImage: "square.stack") {
                        artistID = first.displayTrack.artistID; albumID = nil; artistSongs = false
                    }
                    Button("查看所示歌曲", systemImage: "music.note.list") {
                        artistID = first.displayTrack.artistID; albumID = nil; artistSongs = true
                    }
                }
                Button("显示简介…", systemImage: "info.circle") { infoSelection = selection }
                if selection.scope != .artist {
                    Button("在 Finder 中显示", systemImage: "folder") { model.reveal(selection) }
                }
                if selection.scope == .songs, selection.tracks.count == 1, let track = selection.tracks.first {
                    Button("导入歌词…", systemImage: "text.badge.plus") { lyricsID = Int(track.playbackID); importingLyrics = true }
                }
                Divider()
                if let manualPlaylist {
                    Button("从当前歌单移除（\(selection.tracks.count) 首）", systemImage: "minus.circle", role: .destructive) {
                        Task { await model.removeFromManual(selection.ids, playlist: manualPlaylist) }
                    }.disabled(model.busy)
                }
                Button("从曲库移除（\(selection.tracks.count) 首）…", systemImage: "trash", role: .destructive) {
                    removalSelection = selection
                }.disabled(model.busy)
            }
        }
    }
    private func enqueue(_ selection: DesktopLibrarySelection, next: Bool) {
        let songs = selection.tracks.filter { $0.availability == .available && $0.metadata.isPlayable }.map { $0.displayTrack.song }
        guard !songs.isEmpty else { model.error = "所选歌曲当前无法播放。"; return }
        Task { await appModel.player.addLocalSongsToQueue(songs, playNext: next) }
    }
    private func play(_ tracks: [LocalTrack], start: UUID? = nil) {
        if let start, let track = tracks.first(where: { $0.id == start }), !track.metadata.isPlayable || track.availability != .available {
            model.error = "该文件当前无法播放，请检查格式、挂载和授权。"; return
        }
        let playable = tracks.filter { $0.metadata.isPlayable && $0.availability == .available }
        guard !playable.isEmpty else { return }
        onPlay(playable.map(\.displayTrack), start.flatMap { id in playable.first { $0.id == id }.map { Int($0.playbackID) } })
    }

    private struct FourLineIcon: Shape {
        func path(in rect: CGRect) -> Path {
            let bounds = rect.insetBy(dx: 0.7, dy: 0.7)
            var path = Path()
            for row in 0..<4 {
                let y = bounds.minY + bounds.height * CGFloat(row) / 3
                path.move(to: CGPoint(x: bounds.minX, y: y))
                path.addLine(to: CGPoint(x: bounds.maxX, y: y))
            }
            return path
        }
    }
}
