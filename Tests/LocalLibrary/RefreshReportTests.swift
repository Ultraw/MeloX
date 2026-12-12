import XCTest
@testable import MeloXLocalLibrary

final class RefreshReportTests: XCTestCase {
    private func track(_ number: Int, folder: UUID = UUID()) -> LocalTrack {
        LocalTrack(id: UUID(), playbackID: LocalLibraryStore.playbackIDs.lowerBound + Int64(number), folderID: folder,
            relativePath: "\(number).flac", fileURL: URL(fileURLWithPath: "/tmp/refresh-report/\(number).flac"),
            fingerprint: .init(size: 100, modifiedAt: Date(timeIntervalSince1970: 100)),
            metadata: .init(title: "歌曲 \(number)", artist: "歌手", duration: 60, format: "FLAC", containerFormat: "FLAC", isPlayable: true), dateAdded: Date())
    }
    func testScanSeparatesNewFilesFromUpdatedFilesAndKeepsFailurePaths() {
        let old = track(1), new = track(2)
        var before = LocalLibraryState(); before.tracks = [old]
        var after = before; after.tracks.append(new)
        let issue = LocalLibraryIssue(path: "/tmp/refresh-report/bad.flac", message: "标签损坏")
        let reports = [LocalLibraryScanReport(discovered: 7, updated: 3, unchanged: 3, issues: [issue]), LocalLibraryScanReport(cancelled: true)]
        let result = LocalLibraryRefreshReport.summarize(reports, before: before, after: after)
        XCTAssertEqual(result.added, 1)
        XCTAssertEqual(result.updated, 2)
        XCTAssertEqual(result.discovered, 7)
        XCTAssertEqual(result.unchanged, 3)
        XCTAssertTrue(result.cancelled)
        XCTAssertEqual(result.issues, [issue])
    }
    func testCloudReportCountsNewLinksAndFavoriteChangesWithoutTreatingUnmatchedAsFailures() {
        let tracks = [track(1), track(2), track(3)]
        let songs = [LocalCloudSong(id: 11, title: "歌曲 1", artists: ["歌手"], durationMS: 60_000), LocalCloudSong(id: 12, title: "歌曲 2", artists: ["歌手"], durationMS: 60_000)]
        var before = LocalLibraryState(); before.tracks = tracks
        before.userContent.cloudSongs[tracks[0].id] = .init(song: songs[0], track: tracks[0])
        before.userContent.favorites = [.init(kind: .song, key: tracks[0].id.uuidString)]
        var after = before
        after.userContent.cloudSongs[tracks[1].id] = .init(song: songs[1], track: tracks[1])
        after.userContent.favorites = [.init(kind: .song, key: tracks[1].id.uuidString)]
        let remote = LocalCloudFavoriteSnapshot(account: .init(userID: 1, session: UUID()), likedIDs: [12], songs: songs)
        let result = LocalLibraryRefreshReport.cloudSummary(remote, before: .init(before), after: .init(after))
        XCTAssertEqual(result.favorites, 1)
        XCTAssertEqual(result.matched, 2)
        XCTAssertEqual(result.newlyMatched, 1)
        XCTAssertEqual(result.added, 1)
        XCTAssertEqual(result.removed, 1)
        XCTAssertEqual(result.localOnly, 1)
        XCTAssertTrue(result.issues.isEmpty)
    }
    func testProblemsRetainSongNamesReasonsAndPathsAndDeduplicateScanIssues() {
        var missing = track(1); missing.availability = .missing
        var unsupported = track(2); unsupported.metadata.isPlayable = false
        var state = LocalLibraryState(); state.tracks = [missing, unsupported]
        let issue = LocalLibraryIssue(path: unsupported.fileURL.path, message: "音频损坏")
        state.issues = [issue]
        var report = LocalLibraryRefreshReport(scan: .init(issues: [issue]), cloud: .init(completed: false, issues: [.init(path: "歌曲 3 · 歌手", message: "网络失败")]))
        report.playback = [.init(trackID: missing.id, title: missing.title, path: missing.fileURL.path, message: "读取失败")]
        let problems = report.problems(in: state, statisticsIssue: "磁盘满")
        XCTAssertEqual(problems.filter { $0.kind == .scan }.count, 1)
        XCTAssertTrue(problems.contains { $0.kind == .playback && $0.title == missing.title && $0.path == missing.fileURL.path && $0.detail.contains("找不到") })
        XCTAssertTrue(problems.contains { $0.kind == .cloud && $0.title == "歌曲 3 · 歌手" && $0.detail == "网络失败" })
        XCTAssertTrue(problems.contains { $0.kind == .statistics })
        XCTAssertEqual(Set(problems.map(\.id)).count, problems.count)
    }
    func testBatchRemovalDeduplicatesFileProblemsKeepsHealthySongsAndExcludesGlobalFailures() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "MeloX-BatchReportRemoval-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let folder = LocalLibraryFolder(id: UUID(), fileURL: directory, kind: .managed)
        var songs = [track(1, folder: folder.id), track(2, folder: folder.id), track(3, folder: folder.id)]
        for index in songs.indices {
            songs[index].fileURL = directory.appending(path: songs[index].relativePath)
            try Data("keep audio \(index)".utf8).write(to: songs[index].fileURL)
            songs[index].fingerprint = try LocalLibraryFiles.fingerprint(songs[index].fileURL)
        }
        songs[0].metadata.isPlayable = false
        songs[1].availability = .missing
        let store = try await LocalLibraryDatabase.open(at: directory.appending(path: "db"))
        try await store.register(folder)
        try await store.apply(songs, folderID: folder.id)
        try await store.saveScanReport(.init(issues: [.init(path: songs[0].fileURL.path, message: "读取失败")]))
        try await store.saveCloudReport(.init(completed: false, issues: [.init(path: "网易云收藏", message: "网络失败")]))
        var state = await store.snapshot()
        let problems = state.userContent.refreshReport.problems(in: state)
        let removable = LocalLibraryRefreshReport.removableTracks(for: problems, in: state)
        XCTAssertEqual(Set(removable.map(\.id)), Set(songs.prefix(2).map(\.id)))
        XCTAssertEqual(removable.count, 2) // Multiple errors for one file select it once.
        try await store.removeFromLibrary(Set(removable.map(\.id)))
        try await store.apply(songs, folderID: folder.id) // A rescan cannot silently reimport removed entries.
        state = await store.snapshot()
        XCTAssertEqual(state.tracks.map(\.id), [songs[2].id])
        let remaining = state.userContent.refreshReport.problems(in: state)
        XCTAssertEqual(remaining.map(\.kind), [.cloud])
        XCTAssertTrue(LocalLibraryRefreshReport.removableTracks(for: remaining, in: state).isEmpty)
        for index in songs.indices { XCTAssertEqual(try String(contentsOf: songs[index].fileURL, encoding: .utf8), "keep audio \(index)") }
        try await store.restoreRemoved(Set(removable.map(\.id)))
        state = await store.snapshot()
        XCTAssertEqual(Set(state.tracks.map(\.id)), Set(songs.map(\.id)))
    }
    func testRemovingReportedTrackHidesItsProblemsAndRestoringBringsThemBack() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "MeloX-ReportRemoval-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let folder = LocalLibraryFolder(id: UUID(), fileURL: directory, kind: .managed)
        var song = track(1, folder: folder.id)
        song.fileURL = directory.appending(path: song.relativePath)
        song.metadata.isPlayable = false
        try Data("original audio bytes".utf8).write(to: song.fileURL)
        song.fingerprint = try LocalLibraryFiles.fingerprint(song.fileURL)
        let store = try await LocalLibraryDatabase.open(at: directory.appending(path: "db"))
        try await store.register(folder)
        try await store.apply([song], folderID: folder.id)
        let issue = LocalLibraryIssue(path: song.fileURL.path, message: "损坏标签")
        try await store.saveScanReport(.init(issues: [issue]))
        try await store.recordPlaybackFailure(song, message: "解码失败")
        var state = await store.snapshot()
        XCTAssertEqual(state.userContent.refreshReport.problems(in: state).count, 3)
        try await store.removeFromLibrary([song.id])
        state = await store.snapshot()
        XCTAssertTrue(state.tracks.isEmpty)
        XCTAssertTrue(state.userContent.refreshReport.problems(in: state).isEmpty)
        XCTAssertEqual(try String(contentsOf: song.fileURL, encoding: .utf8), "original audio bytes")
        let reopened = try await LocalLibraryDatabase.open(at: directory.appending(path: "db"))
        try await reopened.restoreRemoved([song.id])
        state = await reopened.snapshot()
        XCTAssertEqual(state.tracks.map(\.id), [song.id])
        XCTAssertEqual(state.userContent.refreshReport.problems(in: state).count, 3)
    }
    func testReportsSurviveDatabaseReopenAndSuccessfulPlaybackClearsOnlyItsFailure() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "MeloX-RefreshReport-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try await LocalLibraryDatabase.open(at: directory)
        let folder = LocalLibraryFolder(id: UUID(), fileURL: URL(fileURLWithPath: "/tmp/refresh-report"), kind: .managed)
        try await store.register(folder)
        let tracks = [track(1, folder: folder.id), track(2, folder: folder.id)]
        try await store.apply(tracks, folderID: folder.id)
        let scan = LocalLibraryRefreshReport.Scan(discovered: 2, added: 2)
        let cloud = LocalLibraryRefreshReport.Cloud(completed: false, issues: [.init(path: "网易云收藏", message: "请求失败")])
        async let local: Void = store.saveScanReport(scan)
        async let remote: Void = store.saveCloudReport(cloud)
        _ = try await (local, remote)
        try await store.recordPlaybackFailure(tracks[0], message: "读取失败")
        try await store.recordPlaybackFailure(tracks[1], message: "解码失败")
        let reopened = try await LocalLibraryDatabase.open(at: directory)
        var state = await reopened.snapshot()
        XCTAssertEqual(state.userContent.refreshReport.scan, scan)
        XCTAssertEqual(state.userContent.refreshReport.cloud, cloud)
        XCTAssertEqual(state.userContent.refreshReport.playback.count, 2)
        // A delayed success callback must not erase a newer failure.
        try await reopened.recordPlaybackFailure(tracks[0], message: nil, at: .distantPast)
        state = await reopened.snapshot()
        XCTAssertEqual(state.userContent.refreshReport.playback.count, 2)
        try await reopened.recordPlaybackFailure(tracks[0], message: nil)
        state = await reopened.snapshot()
        XCTAssertEqual(state.userContent.refreshReport.playback.map(\.trackID), [tracks[1].id])
        XCTAssertEqual(state.userContent.refreshReport.cloud, cloud)
        let scanner = LocalLibraryScanner(store: reopened, reader: TagLibMetadataReader(), artworkDirectory: directory.appending(path: "art"))
        let runtime = LocalLibraryRuntime(root: directory, opening: { (reopened, scanner) })
        let date = Date()
        await runtime.recordPlaybackFailure(Int(tracks[0].playbackID), message: nil, at: date)
        await runtime.recordPlaybackFailure(Int(tracks[0].playbackID), message: "过时错误", at: date.addingTimeInterval(-1))
        state = await reopened.snapshot()
        XCTAssertEqual(state.userContent.refreshReport.playback.map(\.trackID), [tracks[1].id])
        XCTAssertTrue(try JSONDecoder().decode(LocalLibraryUserContent.self, from: Data("{}".utf8)).refreshReport.playback.isEmpty)
    }
}
