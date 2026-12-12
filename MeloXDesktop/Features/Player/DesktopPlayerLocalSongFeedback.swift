import SwiftUI

/// Keeps a visible container while the library loads, so its task always starts.
struct DesktopPlayerLocalSongFeedback: View {
    @Environment(DesktopAppModel.self) private var appModel
    let song: Song
    var controlHeight: CGFloat? = nil
    @State private var local = DesktopLibraryModel()
    @AppStorage("desktop.neteaseSongRatings") private var savedCloudRatings = "{}"

    private var track: LocalTrack? {
        if let direct = local.snapshot.tracks.first(where: { Int($0.playbackID) == song.id }) { return direct }
        guard song.id > 0 else { return nil }
        return local.snapshot.track(linkedToCloudSong: song.id)
    }
    private var rating: Double {
        if let track { return local.snapshot.rating(for: track) }
        return LocalCloudSongRatings.decode(savedCloudRatings)[String(song.id)] ?? 0
    }
    private var isFavorite: Bool {
        if song.id > 0 { return appModel.library.contains(song: song) }
        guard let track else { return false }
        return local.snapshot.userContent.favorites.contains(.init(kind: .song, key: track.id.uuidString))
    }

    var body: some View {
        DesktopSongFeedback(
            title: song.name,
            rating: rating,
            isFavorite: isFavorite,
            favoriteHint: track.map { local.cloudFavorites?.hint(for: $0, state: local.snapshot) ?? "本地收藏" }
                ?? (song.id > 0 ? "网易云收藏；评分保存在本机" : "正在载入本地曲库"),
            isReadOnly: song.id <= 0 && (track == nil || local.busy || local.snapshot.readOnlyReason != nil),
            rate: setRating,
            toggleFavorite: toggleFavorite,
            playerControlHeight: controlHeight
        )
        .id(song.id)
        .task(id: song.id) {
            local.showFeedback(for: song.id)
            if local.loadState != .ready { await local.load() }
            local.configureCloudFavorites(api: appModel.api, library: appModel.library, settings: appModel.settings)
            await local.reload()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { break }
                await local.reload()
            }
        }
        .alert("操作未能保存", isPresented: Binding(
            get: { local.error != nil }, set: { if !$0 { local.error = nil } }
        )) {
            Button("好", role: .cancel) { local.error = nil }
        } message: { Text(local.error ?? "") }
    }

    private func setRating(_ value: Int) async {
        if let track { await local.rate(value, ids: [track.id]) }
        else if song.id > 0 {
            LocalCloudSongRatings.set(Double(value), songID: song.id)
        }
    }
    private func toggleFavorite() async {
        if song.id > 0 { appModel.library.toggle(song: song) }
        else if let track { await local.favorite(.init(scope: .songs, title: track.title, tracks: [track])) }
    }
}
