import XCTest
import SwiftData
@testable import MeloXLocalLibrary

/// Scaled persistence benchmark. Opt-in because 10k SwiftData rows are slow in debug builds.
final class PerformanceTests: XCTestCase {
    func testIncrementalPersistenceAtScale() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "MeloX-Perf-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let folderID = UUID()
        let store = try await LocalLibraryDatabase.open(at: root.appending(path: "Library.store"))
        try await store.register(.init(id: folderID, fileURL: root, kind: .managed))
        let tracks = (0..<10_000).map { i in
            LocalTrack(id: UUID(), playbackID: LocalLibraryStore.playbackIDs.lowerBound + Int64(i), folderID: folderID,
                       relativePath: "\(i).flac", fileURL: root.appending(path: "\(i).flac"),
                       fingerprint: .init(size: 100, modifiedAt: .distantPast),
                       metadata: .init(title: "Song \(i)", artist: "Artist \(i % 100)", album: "Album \(i / 10)",
                                       year: 2000, duration: 180, format: "FLAC", containerFormat: "FLAC", isPlayable: true),
                       dateAdded: .distantPast)
        }
        let scanStart = Date()
        for chunk in stride(from: 0, to: tracks.count, by: 512) {
            let end = min(chunk + 512, tracks.count)
            try await store.apply(Array(tracks[chunk..<end]), folderID: folderID)
        }
        let scanTime = Date().timeIntervalSince(scanStart)
        print(String(format: "PERF 首次入库 10,000 首（512/批）: %.3fs", scanTime))

        let playStart = Date()
        for i in 0..<200 { try await store.recordPlayback(tracks[i].playbackID, played: true, skipped: false, at: Date()) }
        let playTime = Date().timeIntervalSince(playStart)
        print(String(format: "PERF 200 次播放提交: %.3fs (单次 %.1fms)", playTime, playTime / 200 * 1000))

        let reopenStart = Date()
        let reopened = try await LocalLibraryDatabase.open(at: root.appending(path: "Library.store"))
        let reopenTime = Date().timeIntervalSince(reopenStart)
        let state = await reopened.snapshot()
        XCTAssertEqual(state.tracks.map(\.playbackID), tracks.map(\.playbackID))
        print(String(format: "PERF 重开 + 读取 10,000 首: %.3fs", reopenTime))

        let ratingStart = Date()
        for i in 0..<100 { try await reopened.setRating(i % 6, tracks: [tracks[i].id]) }
        let ratingTime = Date().timeIntervalSince(ratingStart)
        print(String(format: "PERF 100 次评分提交: %.3fs (单次 %.1fms)", ratingTime, ratingTime / 100 * 1000))
    }
}
