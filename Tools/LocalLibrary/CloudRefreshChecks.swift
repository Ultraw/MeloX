import Foundation

@main struct CloudRefreshChecks {
    actor Memory: LocalLibraryPersistence {
        var state: LocalLibraryState
        init(_ state: LocalLibraryState) { self.state = state }
        func load() -> LocalLibraryState { state }
        func save(_ state: LocalLibraryState) { self.state = state }
    }
    actor Remote: LocalCloudFavoriteRemote {
        var identity: LocalCloudAccount? = .init(userID: 1, session: UUID())
        var liked: Set<Int> = []
        var songs: [LocalCloudSong] = []
        var reads = 0
        var pauseNext = true
        var paused: CheckedContinuation<Void, Never>?
        func account() -> LocalCloudAccount? { identity }
        func favorites(refresh: Bool) async throws -> LocalCloudFavoriteSnapshot {
            guard let identity else { throw LocalCloudFavoriteError.loginRequired }
            reads += 1
            let snapshot = LocalCloudFavoriteSnapshot(account: identity, likedIDs: liked, songs: songs)
            if pauseNext { pauseNext = false; await withCheckedContinuation { paused = $0 } }
            return snapshot
        }
        func search(_ query: String) -> [LocalCloudSong] { songs }
        func setFavorite(_ song: LocalCloudSong, enabled: Bool, account: LocalCloudAccount) {
            preconditionFailure("Refreshing must never write cloud favorites")
        }
        func isPaused() -> Bool { paused != nil }
        func publish(_ song: LocalCloudSong) { songs = [song]; liked = [song.id] }
        func resume() { paused?.resume(); paused = nil }
        func logOut() { identity = nil }
    }
    @MainActor static func main() async throws {
        let folder = LocalLibraryFolder(id: UUID(), fileURL: URL(fileURLWithPath: "/tmp/refresh-check"), kind: .managed)
        var initial = LocalLibraryState(); initial.folders = [folder]
        let store = try await LocalLibraryStore.open(persistence: Memory(initial))
        let remote = Remote()
        let controller = DesktopCloudFavoriteController(store: store, remote: remote, changed: {})
        let background = Task { await controller.sync(force: true) }
        while !(await remote.isPaused()) { await Task.yield() }
        // A scanner discovers this track after the older cloud request has begun.
        let track = LocalTrack(id: UUID(), playbackID: LocalLibraryStore.playbackIDs.lowerBound + 1,
            folderID: folder.id, relativePath: "new.flac", fileURL: folder.fileURL.appending(path: "new.flac"),
            fingerprint: .init(size: 100, modifiedAt: .distantPast),
            metadata: .init(title: "刷新样本", artist: "样本歌手", album: "样本专辑", duration: 180,
                            format: "FLAC", containerFormat: "FLAC", isPlayable: true), dateAdded: .distantPast)
        try await store.apply([track], folderID: folder.id)
        await remote.publish(.init(id: 123, title: track.title, artists: [track.artist!], album: track.album, durationMS: 180000))
        Task { await Task.yield(); await remote.resume() }
        let forced = await controller.sync(force: true)
        _ = await background.value
        precondition(forced, "An explicit refresh must wait for active work, not be dropped")
        let state = await store.snapshot()
        precondition(state.userContent.favorites.contains(.init(kind: .song, key: track.id.uuidString)), "Freshly scanned tracks must be matched")
        var reads = await remote.reads
        precondition(reads == 2, "Explicit refresh must fetch the new remote snapshot")
        _ = await controller.sync()
        reads = await remote.reads
        precondition(reads == 2, "Background polling still uses its throttle")
        _ = await controller.sync(force: true)
        reads = await remote.reads
        precondition(reads == 3, "Manual refresh must bypass the 60-second throttle")
        await remote.logOut()
        let loggedOut = await controller.sync(force: true)
        precondition(!loggedOut)
        let preserved = await store.snapshot()
        precondition(preserved.userContent.favorites == state.userContent.favorites, "Failed refresh must preserve existing hearts")
        print("PASS: queued explicit refresh, fresh-track matching, polling throttle, forced server read, logged-out preservation")
    }
}
