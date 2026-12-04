import XCTest
import Foundation
@testable import MeloXLocalLibrary

final class PersistenceAndMetadataTests: XCTestCase {
    func testSwiftDataPersistsTrackAndUserFieldsAcrossContexts() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "MeloX-SwiftDataTests-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try await LocalLibraryDatabase.open(at: root)
        let folder = LocalLibraryFolder(id: UUID(), fileURL: root, kind: .managed)
        try await store.register(folder)
        let metadata = LocalAudioMetadata(title: "FLAC", artist: "A", albumArtist: "AA", album: "Album", genre: "Jazz", year: 2004,
            trackNumber: 2, discNumber: 3, duration: 123.5, bitrate: 1_500_000, sampleRate: 96_000, bitDepth: 24,
            channels: 2, format: "FLAC", containerFormat: "FLAC", codec: "FLAC", isPlayable: true, embeddedLyrics: "[00:01.00]test")
        let track = LocalTrack(id: UUID(), playbackID: LocalLibraryStore.playbackIDs.lowerBound + 10,
            folderID: folder.id, relativePath: "song.flac", fileURL: root.appending(path: "song.flac"),
            fingerprint: LocalFileFingerprint(size: 1234, modifiedAt: Date(timeIntervalSince1970: 123), identity: "disk:123"),
            metadata: metadata, artworkHash: "cover", artworkURL: root.appending(path: "cover.jpg"),
            customArtworkURL: root.appending(path: "override.jpg"), playCount: 8, skipCount: 2, rating: 5,
            dateAdded: Date(timeIntervalSince1970: 100), lastPlayedAt: Date(timeIntervalSince1970: 200))
        try await store.apply([track], folderID: folder.id)
        let reopened = try await LocalLibraryDatabase.open(at: root)
        let actual = await reopened.snapshot()
        XCTAssertEqual(actual.tracks, [track])
        XCTAssertEqual(actual.folders, [folder])
        XCTAssertEqual(actual.revision, 2)
    }
    func testTagLibReadsActualFixtureFormatsAndOriginalArtwork() async throws {
        let path = try XCTUnwrap(ProcessInfo.processInfo.environment["MELOX_LOCAL_LIBRARY_FIXTURES"],
                                 "Run Tools/LocalLibrary/verify_phase1.sh to generate fixtures before swift test")
        let root = URL(fileURLWithPath: path)
        let reader = TagLibMetadataReader()
        for filename in ["embedded.mp3", "embedded.m4a", "embedded.flac", "embedded-alac.m4a"] {
            let source = root.appending(path: filename)
            let before = try LocalLibraryFiles.fingerprint(source)
            let result = try await reader.read(source)
            XCTAssertEqual(result.metadata.title, "Track Two")
            XCTAssertEqual(result.metadata.artist, "Solo Artist")
            XCTAssertEqual(result.metadata.albumArtist, "Various Artists")
            XCTAssertEqual(result.metadata.album, "Shared Album")
            XCTAssertEqual(result.metadata.trackNumber, 2)
            XCTAssertEqual(result.metadata.discNumber, 2)
            XCTAssertEqual(result.metadata.year, 2004)
            XCTAssertEqual(result.metadata.genre, "Jazz")
            XCTAssertGreaterThan(result.metadata.duration, 1)
            XCTAssertEqual(result.metadata.sampleRate, 44_100)
            XCTAssertEqual(result.metadata.embeddedLyrics, "[00:01.00]Fixture lyrics", filename)
            XCTAssertGreaterThan(result.metadata.bitrate ?? 0, 1_000)
            XCTAssertTrue(result.metadata.isPlayable)
            if filename == "embedded-alac.m4a" { XCTAssertEqual(result.metadata.format, "ALAC") }
            if filename == "embedded.m4a" { XCTAssertEqual(result.metadata.format, "AAC") }
            if filename == "embedded.flac" { XCTAssertEqual(result.metadata.bitDepth, 16) }
            XCTAssertNotNil(result.embeddedArtwork)
            XCTAssertEqual(try LocalLibraryFiles.fingerprint(source), before)
        }
    }
    func testArtworkCacheHashesOriginalBytesAndDeduplicates() throws {
        let path = try XCTUnwrap(ProcessInfo.processInfo.environment["MELOX_LOCAL_LIBRARY_FIXTURES"])
        let data = try Data(contentsOf: URL(fileURLWithPath: path).appending(path: "cover.jpg"))
        let root = FileManager.default.temporaryDirectory.appending(path: "MeloX-ArtTests-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = LocalLibraryArtworkCache(directory: root)
        let first = try cache.save(data)
        let second = try cache.save(data)
        XCTAssertEqual(first.hash, second.hash)
        XCTAssertEqual(try Data(contentsOf: first.originalURL), data)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.appending(path:"Originals").path).count, 1)
    }
}
