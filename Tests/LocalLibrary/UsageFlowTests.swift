import XCTest
import SwiftData
@testable import MeloXLocalLibrary

/// End-to-end user journey on the production store, without SwiftUI.
final class UsageFlowTests: XCTestCase {
    struct Reader: LocalMetadataReading {
        func read(_ url: URL) async throws -> LocalMetadataRead {
            let name = url.deletingPathExtension().lastPathComponent
            let parts = name.split(separator: " ")
            return .init(metadata: .init(title: String(parts.first ?? "Song"),
                                         artist: String(parts.dropFirst().first ?? "Artist"),
                                         album: "Album A", year: 2001, duration: 180,
                                         format: "FLAC", containerFormat: "FLAC", isPlayable: true))
        }
    }

    func testFullUserJourney() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "MeloX-Usage-" + UUID().uuidString)
        let audio = root.appending(path: "Music")
        try FileManager.default.createDirectory(at: audio, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for i in 0..<12 {
            try Data("audio-\(i)".utf8).write(to: audio.appending(path: "Song\(i) Artist\(i % 3).flac"))
        }

        let store = try await LocalLibraryDatabase.open(at: root.appending(path: ".library"))
        let scanner = LocalLibraryScanner(store: store, reader: Reader(),
                                          artworkDirectory: root.appending(path: ".library/Artwork"))

        // 1. 添加文件夹并扫描
        let folder = try await scanner.addFolder(audio, kind: .managed)
        let report = try await scanner.scan(folder.id)
        XCTAssertEqual(report.discovered, 12)
        XCTAssertEqual(report.updated, 12)
        var state = await store.snapshot()
        XCTAssertEqual(state.tracks.count, 12)

        // 2. 浏览：搜索 / 分面 / 排序
        let searched = LocalLibraryBrowse.search(state.tracks, query: "Artist1")
        XCTAssertEqual(searched.count, 4)
        let facets = LocalLibraryBrowse.facets(state.tracks, field: .albumArtist)
        XCTAssertEqual(facets.count, 3)
        XCTAssertEqual(facets.first { $0.label.contains("Artist0") }?.count, 4)

        // 3. 收藏 + 评分 + 播放统计
        let ids = Set(searched.prefix(2).map(\.id))
        let favorites = Set(ids.map { LocalLibraryFavorite(kind: .song, key: $0.uuidString) })
        try await store.setFavorite(favorites, enabled: true)
        try await store.setRating(5, tracks: ids)
        try await store.recordPlayback(searched[0].playbackID, played: true, skipped: false, at: Date())
        state = await store.snapshot()
        XCTAssertEqual(state.userContent.favorites.count, 2)
        XCTAssertEqual(state.tracks.first { $0.id == searched[0].id }?.rating, 5)
        XCTAssertEqual(state.tracks.first { $0.id == searched[0].id }?.playCount, 1)

        // 4. 手工歌单
        let playlist = LocalPlaylist(name: "通勤", trackIDs: Array(ids))
        try await store.saveManualPlaylist(playlist)
        let playlistCount = await store.snapshot().userContent.playlists.count
        XCTAssertEqual(playlistCount, 1)

        // 5. 智能歌单
        let rule = SmartPlaylistRule(field: .year, operation: .equals, number: 2001)
        var smart = LocalSmartPlaylist(rules: [rule])
        smart.name = "2001"
        if smart.isValid { try await store.savePlaylist(smart) }

        // 6. 移出曲库（保留原文件）+ 恢复
        let removedID = searched[3].id
        try await store.removeFromLibrary([removedID])
        state = await store.snapshot()
        XCTAssertEqual(state.tracks.count, 11)
        XCTAssertEqual(state.userContent.removals.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: searched[3].fileURL.path), "原文件必须保留")
        try await store.restoreRemoved([removedID])
        let restoredCount = await store.snapshot().tracks.count
        XCTAssertEqual(restoredCount, 12)

        // 7. 重开数据库：用户数据不丢
        let reopened = try await LocalLibraryDatabase.open(at: root.appending(path: ".library"))
        let final = await reopened.snapshot()
        XCTAssertEqual(final.tracks.count, 12)
        XCTAssertEqual(final.userContent.favorites.count, 2)
        XCTAssertEqual(final.userContent.playlists.first?.name, "通勤")
        XCTAssertEqual(final.tracks.first { $0.id == searched[0].id }?.playCount, 1)

        // 8. 删除文件后重扫 → 标记缺失
        let victim = searched[3]
        try FileManager.default.removeItem(at: victim.fileURL)
        let reopenedScanner = LocalLibraryScanner(store: reopened, reader: Reader(),
                                                   artworkDirectory: root.appending(path: ".library/Artwork"))
        _ = try await reopenedScanner.scan(folder.id)
        let afterDelete = await reopened.snapshot()
        XCTAssertEqual(afterDelete.tracks.first { $0.id == victim.id }?.availability, .missing)
    }
}
