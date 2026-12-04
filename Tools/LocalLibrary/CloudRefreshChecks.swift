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
        var writes = 0
        var pauseNext = true
        var paused: CheckedContinuation<Void, Never>?
        func account() -> LocalCloudAccount? { identity }
        func favorites(refresh: Bool) async throws -> LocalCloudFavoriteSnapshot {
            guard let identity else { throw LocalCloudFavoriteError.loginRequired }
            reads += 1
            let snapshot = LocalCloudFavoriteSnapshot(account: identity, likedIDs: liked, songs: songs.filter { liked.contains($0.id) })
            if pauseNext { pauseNext = false; await withCheckedContinuation { paused = $0 } }
            return snapshot
        }
        func search(_ query: String) -> [LocalCloudSong] { songs }
        func setFavorite(_ song: LocalCloudSong, enabled: Bool, account: LocalCloudAccount) {
            writes += 1
            if enabled { liked.insert(song.id) } else { liked.remove(song.id) }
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
        let initialWrites = await remote.writes
        precondition(initialWrites == 0, "Refreshing must never write cloud favorites")
        var unmatched = track
        unmatched.id = UUID(); unmatched.playbackID += 1
        unmatched.relativePath = "noise.flac"; unmatched.fileURL = folder.fileURL.appending(path: unmatched.relativePath)
        unmatched.metadata.title = "两小时白噪音"; unmatched.metadata.artist = nil
        try await store.apply([unmatched], folderID: folder.id)
        try await store.setLocalSongFavorites([unmatched.id], enabled: true)
        await controller.syncLocalChoices([unmatched], enabled: true)
        _ = await controller.sync(force: true)
        let localOnly = await store.snapshot()
        precondition(localOnly.userContent.favorites.contains(.init(kind: .song, key: unmatched.id.uuidString)))
        precondition(localOnly.userContent.cloudSongs[unmatched.id] == nil)
        let skippedWrites = await remote.writes
        precondition(skippedWrites == 0, "No match must remain local without a cloud write")
        try await store.setLocalSongFavorites([track.id], enabled: false)
        await controller.syncLocalChoices([track], enabled: false)
        let linked = await store.snapshot()
        precondition(!linked.userContent.favorites.contains(.init(kind: .song, key: track.id.uuidString)))
        precondition(linked.userContent.localFavoriteChoices[track.id] == nil)
        let linkedWrites = await remote.writes
        precondition(linkedWrites == 1, "Confirmed associations still synchronize")
        await remote.logOut()
        let loggedOut = await controller.sync(force: true)
        precondition(!loggedOut)
        let preserved = await store.snapshot()
        precondition(preserved.userContent.favorites == linked.userContent.favorites, "Failed refresh must preserve existing hearts")
        try await store.setLocalSongFavorites([unmatched.id], enabled: false)
        await controller.syncLocalChoices([unmatched], enabled: false)
        let offline = await store.snapshot()
        precondition(!offline.userContent.favorites.contains(.init(kind: .song, key: unmatched.id.uuidString)))
        print("PASS: queued refresh, fresh-track matching, throttle, local-only favorite, optional association, logged-out local changes")
    }
}
