import XCTest
@testable import MeloXLocalLibrary

final class AutomaticRatingTests: XCTestCase {
    private actor Memory: LocalLibraryPersistence {
        var state = LocalLibraryState()
        var failing = false
        func load() -> LocalLibraryState { state }
        func save(_ state: LocalLibraryState) throws {
            if failing { throw CocoaError(.fileWriteOutOfSpace) }
            self.state = state
        }
        func fail(_ value: Bool) { failing = value }
    }
    private struct Reader: LocalMetadataReading {
        func read(_ url: URL) async throws -> LocalMetadataRead { throw CocoaError(.fileReadUnknown) }
    }
    private let localID = LocalLibraryStore.playbackIDs.lowerBound + 401
    private let start = Date(timeIntervalSince1970: 20_000)

    private func listen(_ tracker: inout LocalPlaybackStatistics, from: Int = 0, through end: Int = 60, clockOffset: Double = 0) -> [LocalPlaybackEvent] {
        var events: [LocalPlaybackEvent] = []
        for second in from...end {
            events += tracker.sample(position: Double(second), rate: 1,
                at: start.addingTimeInterval(Double(second) + clockOffset), discontinuity: false)
        }
        return events
    }
    func testNaturalCompletionPauseRepeatAndDuplicateEnd() {
        var tracker = LocalPlaybackStatistics()
        tracker.begin(localID, duration: 60, position: 0, at: start)
        XCTAssertEqual(listen(&tracker, through: 30).filter { $0.kind == .played }.count, 1)
        _ = tracker.sample(position: 30, rate: 0, at: start.addingTimeInterval(30), discontinuity: false)
        _ = tracker.sample(position: 30, rate: 1, at: start.addingTimeInterval(130), discontinuity: false)
        _ = listen(&tracker, from: 31, clockOffset: 100)
        let completed = tracker.finish(manuallySkipped: false, at: start.addingTimeInterval(160))
        XCTAssertEqual(completed.map(\.kind), [.completed])
        XCTAssertTrue(tracker.finish(manuallySkipped: false, at: start).isEmpty)
        tracker.begin(localID, duration: 60, position: 0, at: start)
        _ = listen(&tracker)
        let repeated = tracker.finish(manuallySkipped: false, at: start.addingTimeInterval(60))
        XCTAssertEqual(repeated.map(\.kind), [.completed])
        XCTAssertNotEqual(completed.first?.sessionID, repeated.first?.sessionID)
    }
    func testManualSkipSeekResumeAndAutoMixNeverAwardCompletion() {
        var tracker = LocalPlaybackStatistics()
        tracker.begin(localID, duration: 60, position: 0, at: start)
        _ = listen(&tracker)
        XCTAssertTrue(tracker.finish(manuallySkipped: true, at: start.addingTimeInterval(60)).isEmpty)
        tracker.begin(localID, duration: 60, position: 0, at: start)
        _ = listen(&tracker, through: 20)
        tracker.resetClock(position: 50, at: start.addingTimeInterval(20), seeking: true)
        _ = listen(&tracker, from: 50, clockOffset: -30)
        XCTAssertTrue(tracker.finish(manuallySkipped: false, at: start.addingTimeInterval(30)).isEmpty)
        // Even replaying enough time after a seek cannot turn it into a full traversal.
        tracker.begin(localID, duration: 60, position: 0, at: start)
        _ = listen(&tracker)
        tracker.resetClock(position: 59, at: start.addingTimeInterval(60), seeking: true)
        _ = tracker.sample(position: 60, rate: 1, at: start.addingTimeInterval(61), discontinuity: false)
        XCTAssertTrue(tracker.finish(manuallySkipped: false, at: start.addingTimeInterval(61)).isEmpty)
        tracker.begin(localID, duration: 60, position: 10, at: start)
        _ = listen(&tracker, from: 10)
        XCTAssertTrue(tracker.finish(manuallySkipped: false, at: start.addingTimeInterval(60)).isEmpty)
        tracker.begin(localID, duration: 60, position: 0, at: start)
        _ = listen(&tracker)
        XCTAssertTrue(tracker.finish(manuallySkipped: false, naturallyEnded: false, at: start.addingTimeInterval(60)).isEmpty)
    }
    func testRestartFromBeginningRequiresAnEntireNewTraversal() {
        var tracker = LocalPlaybackStatistics()
        tracker.begin(localID, duration: 60, position: 0, at: start)
        _ = listen(&tracker, through: 40)
        tracker.resetClock(position: 0, at: start.addingTimeInterval(40), seeking: true)
        _ = listen(&tracker, through: 30, clockOffset: 40)
        XCTAssertTrue(tracker.finish(manuallySkipped: false, at: start.addingTimeInterval(70)).isEmpty)
        tracker.begin(localID, duration: 60, position: 20, at: start)
        tracker.resetClock(position: 0, at: start, seeking: true)
        _ = listen(&tracker)
        XCTAssertEqual(tracker.finish(manuallySkipped: false, at: start.addingTimeInterval(60)).map(\.kind), [.completed])
    }
    func testActualDurationAndOnlineCompletion() {
        var tracker = LocalPlaybackStatistics()
        tracker.begin(123, duration: 240, position: 0, at: start)
        tracker.updateDuration(60)
        XCTAssertTrue(listen(&tracker).isEmpty) // Online plays do not alter local play counts.
        XCTAssertEqual(tracker.finish(manuallySkipped: false, at: start.addingTimeInterval(60)).map(\.kind), [.completed])
    }
    private func fixture(_ persistence: any LocalLibraryPersistence) async throws -> (LocalLibraryStore, LocalTrack, LocalLibraryFolder) {
        let store = try await LocalLibraryStore.open(persistence: persistence)
        let folder = LocalLibraryFolder(id: UUID(), fileURL: URL(fileURLWithPath: "/tmp/automatic-rating"))
        try await store.register(folder)
        let track = LocalTrack(id: UUID(), playbackID: localID, folderID: folder.id,
            relativePath: "song.flac", fileURL: folder.fileURL.appending(path: "song.flac"),
            fingerprint: .init(size: 100, modifiedAt: start),
            metadata: .init(title: "Song", duration: 60, format: "FLAC", containerFormat: "FLAC", isPlayable: true), dateAdded: start)
        try await store.apply([track], folderID: folder.id)
        return (store, track, folder)
    }
    func testHalfPointsCapManualResetRescanAndBackwardDecoding() async throws {
        let memory = Memory(), (store, track, folder) = try await fixture(memory)
        for completion in 1...12 {
            try await store.recordPlayback(localID, played: false, skipped: false, completed: true, at: start)
            let state = await store.snapshot()
            XCTAssertEqual(state.rating(for: state.tracks[0]), min(5, Double(completion) / 2))
            XCTAssertEqual(SongRating.filledDots(for: state.rating(for: state.tracks[0])), min(5, completion / 2))
            XCTAssertEqual(state.tracks[0].playCount, 0)
            XCTAssertTrue(state.userContent.favorites.isEmpty)
        }
        try await store.setRating(2, tracks: [track.id])
        try await store.recordPlayback(localID, played: false, skipped: false, completed: true, at: start)
        var state = await store.snapshot()
        XCTAssertEqual(state.rating(for: state.tracks[0]), 2.5)
        try await store.apply(state.tracks, folderID: folder.id)
        let reopened = try await LocalLibraryStore.open(persistence: memory)
        state = await reopened.snapshot()
        XCTAssertEqual(state.rating(for: state.tracks[0]), 2.5)
        let encoded = try JSONEncoder().encode(state)
        let decoded = try JSONDecoder().decode(LocalLibraryState.self, from: encoded)
        XCTAssertEqual(decoded.rating(for: decoded.tracks[0]), 2.5)
        XCTAssertTrue(try JSONDecoder().decode(LocalLibraryUserContent.self, from: Data("{}".utf8)).halfRatedSongs.isEmpty)
        XCTAssertFalse(SmartPlaylistRule(field: .rating, operation: .atMost, number: 2).matches(state.tracks[0], now: start, rating: state.rating(for: state.tracks[0])))
        try await store.setRating(2, tracks: [track.id])
        state = await store.snapshot()
        XCTAssertEqual(state.rating(for: state.tracks[0]), 2)
        XCTAssertTrue(state.userContent.halfRatedSongs.isEmpty)
    }
    func testCompletionRetryIsAtomicAndDeduplicated() async throws {
        let memory = Memory(), (store, track, _) = try await fixture(memory)
        let scanner = LocalLibraryScanner(store: store, reader: Reader(), artworkDirectory: URL(fileURLWithPath: "/tmp/rating-art"))
        let runtime = LocalLibraryRuntime(opening: { (store, scanner) })
        let event = LocalPlaybackEvent(sessionID: UUID(), playbackID: localID, kind: .completed, date: start)
        await memory.fail(true)
        await runtime.record([event])
        var state = await store.snapshot()
        XCTAssertEqual(state.rating(for: track), 0)
        await memory.fail(false)
        await runtime.retryStatistics()
        await runtime.record([event, event])
        state = await store.snapshot()
        XCTAssertEqual(state.rating(for: state.tracks[0]), 0.5)
        try await store.removeFromLibrary([track.id])
        await runtime.record([.init(sessionID: UUID(), playbackID: localID, kind: .completed, date: start)])
        try await store.restoreRemoved([track.id])
        state = await store.snapshot()
        XCTAssertEqual(state.rating(for: state.tracks[0]), 1)
    }
    func testHalfPointSurvivesSwiftDataReopenAndLinkedOnlinePlayback() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "MeloX-Rating-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let (_, track, folder) = try await fixture(Memory())
        let store = try await LocalLibraryDatabase.open(at: root)
        try await store.register(folder)
        try await store.apply([track], folderID: folder.id)
        try await store.recordPlayback(localID, played: false, skipped: false, completed: true, at: start)
        let reopened = try await LocalLibraryDatabase.open(at: root)
        var state = await reopened.snapshot()
        XCTAssertNil(state.readOnlyReason)
        XCTAssertEqual(state.rating(for: state.tracks[0]), 0.5)
        try await reopened.linkCloudSong(.init(id: 123, title: track.title, artists: [], durationMS: 60_000), track: track)
        let scanner = LocalLibraryScanner(store: reopened, reader: Reader(), artworkDirectory: root.appending(path: "art"))
        let runtime = LocalLibraryRuntime(root: root, opening: { (reopened, scanner) })
        let event = LocalPlaybackEvent(sessionID: UUID(), playbackID: 123, kind: .completed, date: start)
        await runtime.record([event, event])
        state = await reopened.snapshot()
        XCTAssertEqual(state.rating(for: state.tracks[0]), 1)
        let final = try await LocalLibraryDatabase.open(at: root).snapshot()
        XCTAssertEqual(final.rating(for: final.tracks[0]), 1)
    }
    @MainActor func testOnlineIntegerCompatibilityHalfPointsAndCap() throws {
        let suite = "MeloX-AutomaticRating-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("{\"123\":4}", forKey: LocalCloudSongRatings.key)
        for expected in [4.5, 5, 5] {
            LocalCloudSongRatings.complete(songID: 123, defaults: defaults)
            let value = LocalCloudSongRatings.decode(defaults.string(forKey: LocalCloudSongRatings.key) ?? "{}")
            XCTAssertEqual(value["123"], expected)
        }
        LocalCloudSongRatings.set(2, songID: 123, defaults: defaults)
        XCTAssertEqual(LocalCloudSongRatings.decode(defaults.string(forKey: LocalCloudSongRatings.key) ?? "{}")["123"], 2)
    }
}
