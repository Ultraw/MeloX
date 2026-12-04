import SwiftUI
import UniformTypeIdentifiers

struct DesktopLocalMusicView: View {
    enum Mode: String, CaseIterable { case albums = "专辑", artists = "歌手", songs = "歌曲", recent = "最近添加" }
    private enum ImportKind { case folder, audio, artwork, lyrics }

    @LocalMusicViewState private var store: DesktopLocalMusicStore
    @AppStorage("localLibrary.browseMode") private var savedMode = Mode.albums.rawValue
    @LocalMusicViewState private var filter = LocalMusicFilter()
    @State private var isSearchPresented = false
    @LocalMusicViewState private var sort = LocalMusicSort.title
    @LocalMusicViewState private var selectedAlbumID: Int?
    @LocalMusicViewState private var selectedArtistID: Int?
    @LocalMusicViewState private var selection: Set<Int> = []
    @LocalMusicViewState private var importKind = ImportKind.folder
    @LocalMusicViewState private var importing = false
    @LocalMusicViewState private var lyricsTrackID: Int?
    @LocalMusicViewState private var artworkIDs: Set<Int> = []
    @LocalMusicViewState private var removing: Set<Int> = []
    private let onImportLyrics: ((URL, Int) async throws -> Void)?
    private let onPlay: ([LocalMusicTrack], Int?) -> Void
    var nowPlayingID: Int?

    init(library: LocalMusicLibrary = .shared, nowPlayingID: Int? = nil,
         albumID: Int? = nil, artistID: Int? = nil,
         onImportLyrics: ((URL, Int) async throws -> Void)? = nil,
         onPlay: @escaping ([LocalMusicTrack], Int?) -> Void) {
        _store = State(initialValue: DesktopLocalMusicStore(library: library))
        _selectedAlbumID = State(initialValue: albumID)
        _selectedArtistID = State(initialValue: artistID)
        self.nowPlayingID = nowPlayingID
        self.onImportLyrics = onImportLyrics
        self.onPlay = onPlay
    }

    private var mode: Mode { Mode(rawValue: savedMode) ?? .albums }
    private var tracks: [LocalMusicTrack] {
        LocalMusicCatalog.tracks(store.tracks, filter: filter, sort: mode == .recent ? .added : sort)
    }
    private var albums: [LocalMusicAlbum] { LocalMusicCatalog.albums(tracks, sort: mode == .recent ? .added : sort) }
    private var artists: [LocalMusicArtist] { LocalMusicCatalog.artists(tracks) }
    private var selectedArtist: LocalMusicArtist? { artists.first { $0.id == (store.tracks.first { $0.id == selectedArtistID }?.artistID ?? selectedArtistID) } }
    private var selectedAlbum: LocalMusicAlbum? { albums.first { $0.id == (store.tracks.first { $0.id == selectedAlbumID }?.albumID ?? selectedAlbumID) } }
    private var columns: [GridItem] { [GridItem(.adaptive(minimum: 150, maximum: 210), spacing: 24)] }
    private var contentTypes: [UTType] {
        switch importKind { case .folder: [.folder]; case .audio: [.audio]; case .artwork: [.image]
        case .lyrics: [.plainText, .xml, UTType(filenameExtension: "lrc") ?? .plainText, UTType(filenameExtension: "ttml") ?? .xml] }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            Group {
                if store.tracks.isEmpty && !store.isBusy { emptyLibrary }
                else if tracks.isEmpty { emptySearch }
                else if let album = selectedAlbum { albumDetail(album) }
                else if let artist = selectedArtist { artistDetail(artist) }
                else if mode == .songs { songTable(tracks) }
                else { collectionWall }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            statusBar
        }
        .background(.background)
        .navigationTitle("本地音乐")
        .searchable(text: $filter.query, isPresented: $isSearchPresented, placement: .toolbar, prompt: "搜索歌曲、歌手或专辑")
        .background {
            DesktopCollapsibleSearch(isPresented: isSearchPresented, hasQuery: !filter.query.isEmpty)
                .frame(width: 0, height: 0).allowsHitTesting(false)
        }
        .task { await store.load() }
        .fileImporter(isPresented: $importing, allowedContentTypes: contentTypes,
                      allowsMultipleSelection: importKind == .audio) { result in
            let kind = importKind
            Task {
                do {
                    let urls = try result.get()
                    if kind == .artwork, let url = urls.first { await store.setArtwork(url, ids: artworkIDs) }
                    else if kind == .lyrics, let url = urls.first, let id = lyricsTrackID, let onImportLyrics {
                        await store.importLyrics(url, id: id, handler: onImportLyrics)
                    }
                    else { await store.importFiles(urls, folder: kind == .folder) }
                } catch { store.errorMessage = error.localizedDescription }
            }
        }
        .alert("操作未完成", isPresented: Binding(get: { store.errorMessage != nil }, set: { if !$0 { store.errorMessage = nil } })) {
            Button("好") { store.errorMessage = nil }
        } message: { Text(store.errorMessage ?? "") }
        .confirmationDialog("将 \(removing.count) 首歌曲移出音乐库？", isPresented: Binding(get: { !removing.isEmpty }, set: { if !$0 { removing = [] } })) {
            Button("移出音乐库", role: .destructive) {
                let ids = removing
                removing = []
                Task { await store.remove(ids); selection = [] }
            }
            Button("取消", role: .cancel) { removing = [] }
        } message: { Text("原位置文件保留；导入的副本移至音乐库恢复目录。") }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 17) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("本地音乐").font(.largeTitle.bold())
                    Text("你的收藏，按专辑与歌手展开。")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Button { Task { await store.refresh() } } label: { Image(systemName: "arrow.clockwise") }
                    .help("重新扫描已添加文件夹，并更新标签与封面")
                    .disabled(store.isBusy || store.tracks.isEmpty)
                Menu {
                    Button("添加文件夹 · 原位置播放", systemImage: "folder.badge.plus") { beginImport(.folder) }
                    Button("导入音频 · 复制入库", systemImage: "music.note") { beginImport(.audio) }
                } label: { Label("添加音乐", systemImage: "plus") }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .disabled(store.isBusy)
            }
            HStack(spacing: 16) {
                Picker("浏览方式", selection: $savedMode) {
                    ForEach(Mode.allCases, id: \.rawValue) { Text($0.rawValue).tag($0.rawValue) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 360)
                .onChange(of: savedMode) { selectedAlbumID = nil; selectedArtistID = nil; selection = [] }
                Spacer(minLength: 12)
                filtersMenu
                Picker("排序", selection: $sort) {
                    ForEach(LocalMusicSort.allCases, id: \.rawValue) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden()
                .frame(width: 118)
                .disabled(mode == .recent || mode == .artists || selectedAlbum != nil)
            }
            if filter.isActive {
                HStack(spacing: 8) {
                    Image(systemName: "line.3.horizontal.decrease")
                    Text(filterDescription).lineLimit(1)
                    Spacer()
                    Button("清除筛选") { filter = LocalMusicFilter(); selectedAlbumID = nil; selectedArtistID = nil }
                        .buttonStyle(.plain).foregroundStyle(.tint)
                }
                .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 28).padding(.vertical, 22)
    }

    private var filtersMenu: some View {
        Menu {
            Picker("歌手", selection: $filter.artistID) {
                Text("全部歌手").tag(Optional<Int>.none)
                ForEach(LocalMusicCatalog.artists(store.tracks)) { Text($0.name).tag(Optional($0.id)) }
            }
            Picker("年份", selection: $filter.year) {
                Text("全部年份").tag(Optional<Int>.none)
                ForEach(Array(Set(store.tracks.compactMap(\.year))).sorted(by: >), id: \.self) { Text(String($0)).tag(Optional($0)) }
            }
            Picker("流派", selection: $filter.genre) {
                Text("全部流派").tag(Optional<String>.none)
                ForEach(Array(Set(store.tracks.compactMap(\.genre))).sorted(), id: \.self) { Text($0).tag(Optional($0)) }
            }
            Picker("来源", selection: $filter.referenced) {
                Text("全部来源").tag(Optional<Bool>.none)
                Text("原位置文件").tag(Optional(true))
                Text("导入副本").tag(Optional(false))
            }
        } label: { Label("筛选", systemImage: filter.isActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle") }
        .menuStyle(.borderlessButton).fixedSize()
    }

    private var filterDescription: String {
        [filter.query.isEmpty ? nil : "“\(filter.query)”",
         filter.artistID.flatMap { id in LocalMusicCatalog.artists(store.tracks).first { $0.id == id }?.name },
         filter.year.map(String.init), filter.genre,
         filter.referenced.map { $0 ? "原位置文件" : "导入副本" }].compactMap { $0 }.joined(separator: " · ")
    }

    private var collectionWall: some View {
        ScrollView {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 28) {
                if mode == .artists {
                    ForEach(artists) { artist in artistCard(artist) }
                } else {
                    ForEach(albums) { album in albumCard(album) }
                }
            }
            .padding(28)
        }
    }

    private func albumCard(_ album: LocalMusicAlbum) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Button { selectedAlbumID = album.id } label: { LocalMusicArtworkView(url: album.artworkURL) }
                .buttonStyle(.plain).help("打开 \(album.title)")
            Text(album.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
            Text(album.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Text([album.year.map(String.init), "\(album.tracks.count) 首"].compactMap { $0 }.joined(separator: " · "))
                .font(.caption2).foregroundStyle(.tertiary)
        }
        .contextMenu {
            Button("播放专辑", systemImage: "play.fill") { onPlay(album.tracks, nil) }
            Button("随机播放", systemImage: "shuffle") { onPlay(album.tracks.shuffled(), nil) }
            Button("设置封面…", systemImage: "photo") { chooseArtwork(album.tracks) }.disabled(store.isBusy)
        }
        .accessibilityElement(children: .contain)
    }

    private func artistCard(_ artist: LocalMusicArtist) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Button { selectedArtistID = artist.id } label: {
                // A four-cover collage represents the local collection; it does not invent a portrait.
                let covers = Array(artist.albums.prefix(4))
                GeometryReader { proxy in
                    if covers.count > 1 {
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 2), GridItem(.flexible(), spacing: 2)], spacing: 2) {
                            ForEach(0..<4) { offset in
                                LocalMusicArtworkView(url: covers[offset % covers.count].artworkURL)
                                    .frame(width: (proxy.size.width - 2) / 2, height: (proxy.size.width - 2) / 2)
                            }
                        }
                        .clipShape(.circle)
                    } else { LocalMusicArtworkView(url: covers.first?.artworkURL, circular: true) }
                }
                .aspectRatio(1, contentMode: .fit)
            }
            .buttonStyle(.plain).help("打开 \(artist.name)")
            Text(artist.name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
            Text("\(artist.albums.count) 张专辑 · \(artist.tracks.count) 首")
                .font(.caption).foregroundStyle(.secondary)
        }
        .contextMenu {
            Button("播放歌手歌曲", systemImage: "play.fill") { onPlay(artist.tracks, nil) }
        }
    }

    private func albumDetail(_ album: LocalMusicAlbum) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 24) {
                LocalMusicArtworkView(url: album.artworkURL).frame(width: 152, height: 152)
                VStack(alignment: .leading, spacing: 10) {
                    Button { selectedAlbumID = nil } label: { Label("返回", systemImage: "chevron.left") }.buttonStyle(.plain)
                    Text(album.title).font(.title.bold()).lineLimit(2)
                    Text(album.artist).foregroundStyle(.secondary)
                    Text([album.year.map(String.init), "\(album.tracks.count) 首歌曲"].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Button { onPlay(album.tracks, nil) } label: { Label("播放", systemImage: "play.fill") }.buttonStyle(.borderedProminent)
                        Button { onPlay(album.tracks.shuffled(), nil) } label: { Label("随机播放", systemImage: "shuffle") }
                        Button("设置封面…") { chooseArtwork(album.tracks) }.disabled(store.isBusy)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(28)
            songTable(album.tracks)
        }
    }

    private func artistDetail(_ artist: LocalMusicArtist) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Button { selectedArtistID = nil } label: { Label("所有歌手", systemImage: "chevron.left") }.buttonStyle(.plain)
                HStack {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(artist.name).font(.largeTitle.bold())
                        Text("\(artist.albums.count) 张专辑 · \(artist.tracks.count) 首歌曲").foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button { onPlay(artist.tracks, nil) } label: { Label("全部播放", systemImage: "play.fill") }.buttonStyle(.borderedProminent)
                }
                LazyVGrid(columns: columns, alignment: .leading, spacing: 28) {
                    ForEach(artist.albums) { album in albumCard(album) }
                }
            }
            .padding(28)
        }
    }

    private func songTable(_ rows: [LocalMusicTrack]) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("歌曲").frame(maxWidth: .infinity, alignment: .leading)
                Text("歌手").frame(width: 130, alignment: .leading)
                Text("专辑").frame(width: 160, alignment: .leading)
                Text("曲序").frame(width: 50)
                Text("年份").frame(width: 48)
                Text("时长").frame(width: 48, alignment: .trailing)
            }
            .font(.caption.weight(.medium)).foregroundStyle(.secondary)
            .padding(.horizontal, 20).padding(.vertical, 10)
            Divider()
            List(selection: $selection) {
                ForEach(rows) { track in
                    HStack(spacing: 12) {
                        HStack(spacing: 8) {
                            Image(systemName: nowPlayingID == track.id ? "speaker.wave.2.fill" : "music.note")
                                .frame(width: 16)
                                .foregroundStyle(nowPlayingID == track.id ? Color.accentColor : .secondary)
                            Text(track.title).lineLimit(1)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        Text(track.artistName).foregroundStyle(.secondary).lineLimit(1).frame(width: 130, alignment: .leading)
                        Text(track.albumName).foregroundStyle(.secondary).lineLimit(1).frame(width: 160, alignment: .leading)
                        Text(track.trackNumber.map { "\(track.discNumber ?? 1)-\($0)" } ?? "—").frame(width: 50)
                        Text(track.year.map(String.init) ?? "—").frame(width: 48)
                        Text(track.durationText).frame(width: 48, alignment: .trailing)
                    }
                    .monospacedDigit()
                    .padding(.vertical, 4)
                    .contentShape(.rect)
                    .tag(track.id)
                }
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))

            .contextMenu(forSelectionType: Int.self) { ids in
                Button("播放", systemImage: "play.fill") { onPlay(rows, rows.first { ids.contains($0.id) }?.id) }.disabled(ids.isEmpty)
                Button("设置封面…", systemImage: "photo") { artworkIDs = ids; beginImport(.artwork) }.disabled(ids.isEmpty || store.isBusy)
                if onImportLyrics != nil {
                    Button("导入歌词…", systemImage: "text.bubble") {
                        lyricsTrackID = ids.first; beginImport(.lyrics)
                    }.disabled(ids.count != 1 || store.isBusy)
                }
                Button("移出音乐库…", systemImage: "minus.circle", role: .destructive) { removing = ids }.disabled(ids.isEmpty || store.isBusy)
            } primaryAction: { ids in
                if let first = rows.first(where: { ids.contains($0.id) }) { onPlay(rows, first.id) }
            }
        }
    }

    private var emptyLibrary: some View {
        ContentUnavailableView {
            Label("让音乐成为你的收藏", systemImage: "square.grid.2x2")
        } description: {
            Text("添加音乐文件夹，即可按专辑和歌手浏览。\n音乐保留在原位置，也可以选择复制入库。")
        } actions: {
            Button("添加音乐文件夹") { beginImport(.folder) }.buttonStyle(.borderedProminent)
                .disabled(store.isBusy)
        }
    }
    private var emptySearch: some View {
        ContentUnavailableView {
            Label("没有符合条件的音乐", systemImage: "magnifyingglass")
        } description: { Text("试试其他关键词，或清除筛选条件。") }
        actions: { Button("清除筛选") { filter = LocalMusicFilter() } }
    }
    private var statusBar: some View {
        HStack(spacing: 10) {
            if store.isBusy { ProgressView().controlSize(.small); Text(store.activity) }
            else {
                Text("\(LocalMusicCatalog.albums(tracks).count) 张专辑 · \(artists.count) 位歌手 · \(tracks.count) 首歌曲")
                if !store.scanIssues.isEmpty {
                    Button("\(store.scanIssues.count) 项未入库") {
                        store.errorMessage = store.scanIssues.map { "\(URL(fileURLWithPath: $0.path).lastPathComponent)：\($0.message)" }.joined(separator: "\n")
                    }.buttonStyle(.plain).foregroundStyle(.tint)
                }
                Spacer()
                if filter.isActive { Text("曲库共 \(store.tracks.count) 首") }
                Text("双击歌曲播放").foregroundStyle(.tertiary)
            }
        }
        .font(.caption).foregroundStyle(.secondary)
        .padding(.horizontal, 28).padding(.vertical, 10)
        .frame(height: 38)
    }
    private func beginImport(_ kind: ImportKind) { importKind = kind; importing = true }
    private func chooseArtwork(_ tracks: [LocalMusicTrack]) {
        artworkIDs = Set(tracks.map(\.id)); beginImport(.artwork)
    }
}
