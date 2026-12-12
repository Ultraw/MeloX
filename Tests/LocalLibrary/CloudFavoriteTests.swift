import XCTest
@testable import MeloXLocalLibrary

final class CloudFavoriteTests: XCTestCase {
    private actor Memory: LocalLibraryPersistence {
        var state: LocalLibraryState
        var fail = false
        init(_ state: LocalLibraryState) { self.state = state }
        func load() -> LocalLibraryState { state }
        func save(_ value: LocalLibraryState) throws {
            if fail { throw CocoaError(.fileWriteOutOfSpace) }
            state = value
        }
        func setFailure(_ value: Bool) { fail = value }
    }
    private actor Remote: LocalCloudFavoriteRemote {
        var identity: LocalCloudAccount? = .init(userID: 1, session: UUID())
        var songs: [LocalCloudSong]
        var liked: Set<Int>
        var writes = 0
        var failWrite = false
        var switchOnWrite = false
        var failLocalAfterWrite: Memory?
        var paused: CheckedContinuation<Void, Never>?
        var pauseSnapshot = false
        init(songs: [LocalCloudSong], liked: Set<Int>) { self.songs = songs; self.liked = liked }
        func account() -> LocalCloudAccount? { identity }
        func favorites(refresh: Bool) async throws -> LocalCloudFavoriteSnapshot {
            guard let identity else { throw LocalCloudFavoriteError.loginRequired }
            let snapshot = LocalCloudFavoriteSnapshot(account: identity, likedIDs: liked, songs: songs.filter { liked.contains($0.id) })
            if pauseSnapshot { await withCheckedContinuation { paused = $0 } }
            return snapshot
        }
        func search(_ query: String) -> [LocalCloudSong] { songs }
        func setFavorite(_ song: LocalCloudSong, enabled: Bool, account: LocalCloudAccount) async throws {
            writes += 1
            if failWrite { throw CocoaError(.fileReadUnknown) }
            if enabled { liked.insert(song.id) } else { liked.remove(song.id) }
            if let failLocalAfterWrite { await failLocalAfterWrite.setFailure(true) }
            if switchOnWrite { identity = .init(userID: 2, session: UUID()) }
        }
        func configure(fail: Bool = false, switchAccount: Bool = false, memory: Memory? = nil, pause: Bool = false) {
            failWrite = fail; switchOnWrite = switchAccount; failLocalAfterWrite = memory; pauseSnapshot = pause
        }
        func setLiked(_ value: Set<Int>) { liked = value }
        func resume() { pauseSnapshot = false; paused?.resume(); paused = nil }
        func isPaused() -> Bool { paused != nil }
    }
    private func fixture() -> (LocalLibraryState, LocalTrack, LocalCloudSong) {
        let root = URL(fileURLWithPath: "/tmp/MeloX-Cloud-Favorites-\(UUID())")
        let folder = LocalLibraryFolder(id: UUID(), fileURL: root, kind: .managed)
        var track = LocalTrack(id: UUID(), playbackID: LocalLibraryStore.playbackIDs.lowerBound + 1,
            folderID: folder.id, relativePath: "song.flac", fileURL: root.appending(path: "song.flac"),
            fingerprint: .init(size: 123, modifiedAt: .distantPast),
            metadata: .init(title: "晴天", artist: "周杰伦", album: "叶惠美", duration: 269,
                            format: "FLAC", containerFormat: "FLAC", isPlayable: true), dateAdded: .distantPast)
        track.rating = 3
        var state = LocalLibraryState(); state.folders = [folder]; state.tracks = [track]
        return (state, track, .init(id: 186016, title: "晴天", artists: ["周杰伦"], album: "叶惠美", durationMS: 269000))
    }
    private func heart(_ state: LocalLibraryState, track: LocalTrack) -> Bool {
        state.userContent.favorites.contains(.init(kind: .song, key: track.id.uuidString))
    }
    func testStrictMatchingKeepsVersionsAndAmbiguitySeparate() {
        let (_, track, song) = fixture()
        XCTAssertEqual(LocalCloudSongMatcher.uniqueMatch(track, candidates: [song, song]), song)
        var alternate = song; alternate.id += 1
        XCTAssertNil(LocalCloudSongMatcher.uniqueMatch(track, candidates: [song, alternate]))
        for change in 0..<2 {
            var other = song
            switch change {
            case 0: other.title += " (Live)"
            default: other.artists = ["翻唱歌手"]
            }
            XCTAssertNil(LocalCloudSongMatcher.uniqueMatch(track, candidates: [other]))
        }
        var unknown = track; unknown.metadata.artist = nil
        XCTAssertNil(LocalCloudSongMatcher.uniqueMatch(unknown, candidates: [song]))
    }
    func testMatchingUsesArtistAndTitleWithoutAlbumOrDurationRequirements() {
        let (_, track, song) = fixture()
        var other = song
        other.album = "另一张合辑"; other.durationMS += 5000
        XCTAssertEqual(LocalCloudSongMatcher.uniqueMatch(track, candidates: [other]), other)
        other.album = nil; other.durationMS = 0
        var unknownDuration = track; unknownDuration.metadata.duration = 0
        XCTAssertEqual(LocalCloudSongMatcher.uniqueMatch(unknownDuration, candidates: [other]), other)
    }
    func testAiJiuJianRenXinCloudFavoriteMatchesLocalCompilation() async throws {
        var (state, track, song) = fixture()
        track.metadata.title = "爱久见人心"; track.metadata.artist = "梁静茹"
        track.metadata.album = "中国音乐电视"; track.metadata.duration = 296.573
        song.title = track.title; song.artists = ["梁静茹"]
        song.album = "爱久见人心"; song.durationMS = 295000
        state.tracks = [track]
        let remote = Remote(songs: [song], liked: [song.id])
        let store = try await LocalLibraryStore.open(persistence: Memory(state))
        let bridge = LocalCloudFavoriteBridge(store: store, remote: remote)
        _ = try await bridge.refresh(force: true)
        let after = await store.snapshot()
        XCTAssertTrue(heart(after, track: track))
        XCTAssertEqual(after.userContent.cloudSongs[track.id]?.song.id, song.id)
        let writes = await remote.writes; XCTAssertEqual(writes, 0)
    }
    func testLegacyContentAndLinkSurviveDatabaseReopen() async throws {
        let (state, track, song) = fixture()
        let old = Data("{\"favorites\":[],\"playlists\":[],\"removals\":[],\"pendingTrash\":[]}".utf8)
        XCTAssertTrue(try JSONDecoder().decode(LocalLibraryUserContent.self, from: old).cloudSongs.isEmpty)
        XCTAssertTrue(try JSONDecoder().decode(LocalLibraryUserContent.self, from: old).localFavoriteChoices.isEmpty)
        let root = FileManager.default.temporaryDirectory.appending(path: "MeloX-Cloud-Link-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try await LocalLibraryDatabase.open(at: root)
        try await store.register(state.folders[0]); try await store.apply([track], folderID: track.folderID)
        try await store.linkCloudSong(song, track: track)
        try await store.setCloudFavorite(songID: song.id, enabled: true)
        let reopened = try await LocalLibraryDatabase.open(at: root)
        let after = await reopened.snapshot()
        XCTAssertEqual(after.userContent.cloudSongs[track.id]?.song, song)
        XCTAssertTrue(heart(after, track: track)); XCTAssertEqual(after.tracks[0].rating, 3)
    }
    func testUnmatchedLocalFavoritePersistsWithoutCloudAssociation() async throws {
        let (state, track, _) = fixture()
        let root = FileManager.default.temporaryDirectory.appending(path: "MeloX-Local-Heart-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try await LocalLibraryDatabase.open(at: root)
        try await store.register(state.folders[0]); try await store.apply([track], folderID: track.folderID)
        try await store.setLocalSongFavorites([track.id], enabled: true)
        let bridge = LocalCloudFavoriteBridge(store: store, remote: Remote(songs: [], liked: []))
        _ = try await bridge.refresh(force: true)
        let reopened = try await LocalLibraryDatabase.open(at: root)
        let after = await reopened.snapshot()
        XCTAssertTrue(heart(after, track: track))
        XCTAssertEqual(after.userContent.localFavoriteChoices[track.id], true)
        XCTAssertNil(after.userContent.cloudSongs[track.id])
    }
    func testCloudFailureAndLaterPullKeepExplicitLocalFavorite() async throws {
        let (state, track, song) = fixture()
        let store = try await LocalLibraryStore.open(persistence: Memory(state))
        let remote = Remote(songs: [song], liked: [])
        let bridge = LocalCloudFavoriteBridge(store: store, remote: remote)
        try await store.setLocalSongFavorites([track.id], enabled: true)
        await remote.configure(fail: true)
        let identity = await remote.account()
        let account = try XCTUnwrap(identity)
        do { try await bridge.set(song, for: track, enabled: true, account: account); XCTFail() } catch { }
        _ = try await bridge.refresh(force: true)
        let after = await store.snapshot()
        XCTAssertTrue(heart(after, track: track))
        XCTAssertEqual(after.userContent.localFavoriteChoices[track.id], true)
    }
    func testOlderAcknowledgementCannotUndoNewerLocalClick() async throws {
        let (state, track, song) = fixture()
        let store = try await LocalLibraryStore.open(persistence: Memory(state))
        try await store.linkCloudSong(song, track: track)
        try await store.setLocalSongFavorites([track.id], enabled: true)
        try await store.setLocalSongFavorites([track.id], enabled: false)
        try await store.setCloudFavorite(songID: song.id, enabled: true)
        var after = await store.snapshot()
        XCTAssertFalse(heart(after, track: track))
        XCTAssertEqual(after.userContent.localFavoriteChoices[track.id], false)
        try await store.setCloudFavorite(songID: song.id, enabled: false)
        after = await store.snapshot()
        XCTAssertFalse(heart(after, track: track))
        XCTAssertNil(after.userContent.localFavoriteChoices[track.id])
    }
    func testAutomaticMatchDoesNotOverrideExplicitLocalUnfavorite() async throws {
        let (state, track, song) = fixture()
        let store = try await LocalLibraryStore.open(persistence: Memory(state))
        try await store.setLocalSongFavorites([track.id], enabled: false)
        let bridge = LocalCloudFavoriteBridge(store: store, remote: Remote(songs: [song], liked: [song.id]))
        _ = try await bridge.refresh(force: true)
        let after = await store.snapshot()
        XCTAssertEqual(after.userContent.cloudSongs[track.id]?.song.id, song.id)
        XCTAssertFalse(heart(after, track: track))
    }
    func testPullAddsAndRemovesCloudHeartsWithoutUploadingLegacyFavorites() async throws {
        var (state, track, song) = fixture()
        var unrelated = track; unrelated.id = UUID(); unrelated.playbackID += 1
        unrelated.relativePath = "other.flac"; unrelated.fileURL = unrelated.fileURL.deletingLastPathComponent().appending(path: unrelated.relativePath)
        unrelated.metadata.title = "纯本地曲目"
        state.tracks.append(unrelated)
        state.userContent.favorites.insert(.init(kind: .song, key: unrelated.id.uuidString))
        let remote = Remote(songs: [song], liked: [song.id])
        let store = try await LocalLibraryStore.open(persistence: Memory(state))
        let bridge = LocalCloudFavoriteBridge(store: store, remote: remote)
        _ = try await bridge.refresh(force: true)
        var after = await store.snapshot()
        XCTAssertTrue(heart(after, track: track)); XCTAssertTrue(heart(after, track: unrelated))
        await remote.setLiked([]); _ = try await bridge.refresh(force: true)
        after = await store.snapshot()
        XCTAssertFalse(heart(after, track: track)); XCTAssertTrue(heart(after, track: unrelated))
        let writes = await remote.writes; XCTAssertEqual(writes, 0)
        XCTAssertEqual(after.tracks.map(\.rating), [3, 3])
    }
    func testNetworkFailureAndLocalPreflightFailureNeverInventSuccess() async throws {
        let (state, track, song) = fixture()
        let memory = Memory(state), remote = Remote(songs: [song], liked: [])
        let store = try await LocalLibraryStore.open(persistence: memory)
        let bridge = LocalCloudFavoriteBridge(store: store, remote: remote)
        let currentAccount = await remote.account()
        let account = try XCTUnwrap(currentAccount)
        await memory.setFailure(true)
        do { try await bridge.set(song, for: track, enabled: true, account: account); XCTFail() } catch { }
        var writes = await remote.writes; XCTAssertEqual(writes, 0)
        await memory.setFailure(false); await remote.configure(fail: true)
        do { try await bridge.set(song, for: track, enabled: true, account: account); XCTFail() } catch { }
        let after = await store.snapshot(); XCTAssertFalse(heart(after, track: track))
        writes = await remote.writes; XCTAssertEqual(writes, 1)
    }
    func testAccountSwitchAfterServerResponseCannotPublishToNewAccount() async throws {
        let (state, track, song) = fixture()
        let remote = Remote(songs: [song], liked: [])
        let store = try await LocalLibraryStore.open(persistence: Memory(state))
        let bridge = LocalCloudFavoriteBridge(store: store, remote: remote)
        let currentAccount = await remote.account()
        let account = try XCTUnwrap(currentAccount)
        await remote.configure(switchAccount: true)
        do { try await bridge.set(song, for: track, enabled: true, account: account); XCTFail() }
        catch LocalCloudFavoriteError.accountChanged { }
        let after = await store.snapshot(); XCTAssertFalse(heart(after, track: track))
    }
    func testServerSuccessLocalFailureReconcilesOnNextPull() async throws {
        let (state, track, song) = fixture()
        let memory = Memory(state), remote = Remote(songs: [song], liked: [])
        let store = try await LocalLibraryStore.open(persistence: memory)
        let bridge = LocalCloudFavoriteBridge(store: store, remote: remote)
        let currentAccount = await remote.account()
        let account = try XCTUnwrap(currentAccount)
        await remote.configure(memory: memory)
        do { try await bridge.set(song, for: track, enabled: true, account: account); XCTFail() }
        catch LocalCloudFavoriteError.localSaveFailed { }
        var after = await store.snapshot(); XCTAssertFalse(heart(after, track: track))
        await memory.setFailure(false); _ = try await bridge.refresh(force: true)
        after = await store.snapshot(); XCTAssertTrue(heart(after, track: track))
    }
    func testOlderPullCannotOverwriteANewerAcknowledgedClick() async throws {
        let (state, track, song) = fixture()
        let remote = Remote(songs: [song], liked: [])
        let store = try await LocalLibraryStore.open(persistence: Memory(state))
        try await store.linkCloudSong(song, track: track)
        let bridge = LocalCloudFavoriteBridge(store: store, remote: remote)
        let currentAccount = await remote.account()
        let account = try XCTUnwrap(currentAccount)
        await remote.configure(pause: true)
        let pull = Task { try await bridge.refresh(force: true) }
        while !(await remote.isPaused()) { await Task.yield() }
        let click = Task { try await bridge.set(song, for: track, enabled: true, account: account) }
        await remote.resume(); _ = try await pull.value; try await click.value
        let after = await store.snapshot(); XCTAssertTrue(heart(after, track: track))
    }
}
