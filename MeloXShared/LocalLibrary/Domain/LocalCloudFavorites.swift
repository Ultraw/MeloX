import Foundation

nonisolated struct LocalCloudSong: Codable, Hashable, Identifiable, Sendable {
    var id: Int
    var title: String
    var artists: [String]
    var album: String?
    var durationMS: Int
}

nonisolated struct LocalCloudSongLink: Codable, Equatable, Sendable {
    var song: LocalCloudSong
    var fingerprint: LocalFileFingerprint
    var title: String
    var artist: String?
    var album: String?
    var duration: Double

    init(song: LocalCloudSong, track: LocalTrack) {
        self.song = song; fingerprint = track.fingerprint
        title = track.title; artist = track.artist; album = track.album; duration = track.duration
    }
    func matches(_ track: LocalTrack) -> Bool {
        fingerprint == track.fingerprint && title == track.title && artist == track.artist
            && album == track.album && duration == track.duration
    }
}

nonisolated enum LocalCloudSongMatcher {
    static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
    }
    static func uniqueMatch(_ track: LocalTrack, candidates: [LocalCloudSong]) -> LocalCloudSong? {
        let title = normalized(track.title), artist = normalized(track.artist ?? "")
        guard !title.isEmpty, !artist.isEmpty, track.duration > 0 else { return nil }
        let album = normalized(track.album ?? "")
        let matches = candidates.filter { song in
            song.id > 0 && normalized(song.title) == title
                && normalized(song.artists.joined()) == artist
                && song.durationMS > 0 && abs(Double(song.durationMS) / 1000 - track.duration) <= 2
                && (album.isEmpty || song.album.map(normalized) == album)
        }
        let unique = Dictionary(matches.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return unique.count == 1 ? unique.values.first : nil
    }
}

nonisolated struct LocalCloudAccount: Equatable, Sendable {
    var userID: Int
    var session: UUID
}
nonisolated struct LocalCloudFavoriteSnapshot: Sendable {
    var account: LocalCloudAccount
    var likedIDs: Set<Int>
    var songs: [LocalCloudSong]
}
nonisolated protocol LocalCloudFavoriteRemote: Sendable {
    func account() async -> LocalCloudAccount?
    func favorites(refresh: Bool) async throws -> LocalCloudFavoriteSnapshot
    func search(_ query: String) async throws -> [LocalCloudSong]
    func setFavorite(_ song: LocalCloudSong, enabled: Bool, account: LocalCloudAccount) async throws
}
nonisolated enum LocalCloudFavoriteError: LocalizedError {
    case loginRequired, accountChanged, invalidSong, localSaveFailed(String), operationFailed(String)
    var errorDescription: String? {
        switch self {
        case .loginRequired: "请先登录网易云音乐，再同步歌曲收藏。"
        case .accountChanged: "账号已切换，请重新操作。"
        case .invalidSong: "未能确认网易云对应曲目，请重新选择版本。"
        case .localSaveFailed(let reason): "网易云收藏已更新，本地状态待重试保存：" + reason
        case .operationFailed(let reason): reason
        }
    }
}

/// Cloud acknowledgements release matching local choice overrides. Refresh only
/// pulls; existing local favorites are never automatically uploaded to an account.
actor LocalCloudFavoriteBridge {
    let store: LocalLibraryStore
    let remote: any LocalCloudFavoriteRemote
    private var working = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    init(store: LocalLibraryStore, remote: any LocalCloudFavoriteRemote) {
        self.store = store; self.remote = remote
    }
    func refresh(force: Bool) async throws -> LocalCloudFavoriteSnapshot {
        await begin(); defer { end() }
        let snapshot = try await remote.favorites(refresh: force)
        try Task.checkCancellation()
        guard await remote.account() == snapshot.account else { throw LocalCloudFavoriteError.accountChanged }
        let local = await store.snapshot()
        let byTitle = Dictionary(grouping: snapshot.songs) { LocalCloudSongMatcher.normalized($0.title) }
        var links: [UUID: LocalCloudSongLink] = [:]
        for track in local.tracks {
            if let link = local.userContent.cloudSongs[track.id], link.matches(track) { continue }
            if let song = LocalCloudSongMatcher.uniqueMatch(track, candidates: byTitle[LocalCloudSongMatcher.normalized(track.title)] ?? []) {
                links[track.id] = .init(song: song, track: track)
            }
        }
        try await store.applyCloudFavorites(links: links, likedIDs: snapshot.likedIDs)
        return snapshot
    }
    func candidates(for track: LocalTrack) async throws -> [LocalCloudSong] {
        guard await remote.account() != nil else { throw LocalCloudFavoriteError.loginRequired }
        let state = await store.snapshot()
        if let link = state.userContent.cloudSongs[track.id], link.matches(track) { return [link.song] }
        let query = [track.title, track.artist].compactMap { $0 }.joined(separator: " ")
        return try await remote.search(query)
    }
    func set(_ song: LocalCloudSong, for track: LocalTrack, enabled: Bool,
             account: LocalCloudAccount) async throws {
        await begin(); defer { end() }
        guard song.id > 0 else { throw LocalCloudFavoriteError.invalidSong }
        guard await remote.account() == account else { throw LocalCloudFavoriteError.accountChanged }
        try Task.checkCancellation()
        // Persist the association first: a failed local preflight must not mutate the account.
        try await store.linkCloudSong(song, track: track)
        guard await remote.account() == account else { throw LocalCloudFavoriteError.accountChanged }
        try await remote.setFavorite(song, enabled: enabled, account: account)
        guard await remote.account() == account else { throw LocalCloudFavoriteError.accountChanged }
        do { try await store.setCloudFavorite(songID: song.id, enabled: enabled) }
        catch { throw LocalCloudFavoriteError.localSaveFailed(error.localizedDescription) }
    }
    private func begin() async {
        if working { await withCheckedContinuation { waiters.append($0) } }
        else { working = true }
    }
    private func end() {
        if waiters.isEmpty { working = false }
        else { waiters.removeFirst().resume() }
    }
}
