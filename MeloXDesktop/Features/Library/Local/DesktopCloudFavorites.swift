import Foundation

@MainActor final class DesktopCloudFavoriteRemote: LocalCloudFavoriteRemote {
    private let api: NeteaseAPI
    private let library: LibraryStore
    private let settings: AppSettings
    private var cookie = ""
    private var session = UUID()
    private var recentSearch: [Int: Song] = [:]
    init(api: NeteaseAPI, library: LibraryStore, settings: AppSettings) {
        self.api = api; self.library = library; self.settings = settings
    }
    @MainActor func account() async -> LocalCloudAccount? {
        let current = settings.cookie.trimmingCharacters(in: .whitespacesAndNewlines)
        if current != cookie { cookie = current; session = UUID(); recentSearch = [:] }
        guard let userID = library.cloudFavoriteAccountID else { return nil }
        return .init(userID: userID, session: session)
    }
    @MainActor func favorites(refresh: Bool) async throws -> LocalCloudFavoriteSnapshot {
        let startingCookie = settings.cookie
        let (userID, ids, favorites) = try await library.cloudSongFavorites(refresh: refresh)
        guard startingCookie == settings.cookie, let account = await account(), account.userID == userID else {
            throw LocalCloudFavoriteError.accountChanged
        }
        return .init(account: account, likedIDs: ids, songs: favorites)
    }
    @MainActor func search(_ query: String) async throws -> [LocalCloudSong] {
        guard let initial = await account() else { throw LocalCloudFavoriteError.loginRequired }
        let result = try await api.search(query, kind: .songs, limit: 40)
        guard await account() == initial else { throw LocalCloudFavoriteError.accountChanged }
        let found = (result.songs ?? []).filter { $0.id > 0 && !$0.isPodcastProgram }
        recentSearch = Dictionary(found.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        return found.map(LocalCloudSong.init(song:))
    }
    @MainActor func setFavorite(_ song: LocalCloudSong, enabled: Bool, account expected: LocalCloudAccount) async throws {
        guard await account() == expected else { throw LocalCloudFavoriteError.accountChanged }
        let target: Song
        if let cached = recentSearch[song.id] ?? library.favoriteSongs.first(where: { $0.id == song.id }) { target = cached }
        else {
            guard let found = try await api.songDetails(ids: [song.id]).first(where: { $0.id == song.id }) else {
                throw LocalCloudFavoriteError.invalidSong
            }
            target = found
        }
        guard await account() == expected else { throw LocalCloudFavoriteError.accountChanged }
        try await library.setCloudSongFavorite(target, enabled: enabled)
    }
}

extension LocalCloudSong {
    init(song: Song) {
        self.init(id: song.id, title: song.name, artists: song.artists.map(\.name),
                  album: song.album?.name, durationMS: song.durationMS)
    }
}
