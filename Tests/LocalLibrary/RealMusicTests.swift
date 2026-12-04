import XCTest
import Foundation
import CryptoKit
@testable import MeloXLocalLibrary

/// Opt-in read-only integration check. All database, backup and artwork output goes outside Music.
final class RealMusicTests: XCTestCase {
    func testRealMusicMigrationIncrementalScanAndDatabaseReopen() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let musicPath = env["MELOX_REAL_MUSIC_ROOT"], let outputPath = env["MELOX_REAL_MUSIC_OUTPUT"] else {
            throw XCTSkip("Set MELOX_REAL_MUSIC_ROOT and MELOX_REAL_MUSIC_OUTPUT for the real collection check")
        }
        let music = URL(fileURLWithPath: musicPath).resolvingSymlinksInPath().standardizedFileURL
        let output = URL(fileURLWithPath: outputPath).resolvingSymlinksInPath().standardizedFileURL
        guard output.path != music.path, !output.path.hasPrefix(music.path + "/") else {
            XCTFail("Test output must be outside the source music directory")
            return
        }
        let before = try fingerprints(under: music)
        let candidates = try LocalLibraryFiles.enumerate(music).candidates
        XCTAssertFalse(candidates.isEmpty)
        // Full byte digests supplement stat checks for one real file of each container type.
        let samples = Dictionary(grouping: candidates, by: { $0.url.pathExtension.lowercased() }).compactMap { $0.value.first?.url }
        let digests = try Dictionary(uniqueKeysWithValues: samples.map { ($0.path, try digest($0)) })
        let store = try await LocalLibraryDatabase.open(at: output)
        let scanner = LocalLibraryScanner(store: store, reader: TagLibMetadataReader(), artworkDirectory: output.appending(path: "Artwork"))
        var imported = 0
        var legacy: [LocalTrack] = []
        if let path = env["MELOX_REAL_LEGACY_ROOT"] {
            let source = URL(fileURLWithPath: path)
            var authorizations: [UUID: LocalLibraryFolder] = [:]
            let bookmark = try LocalLibraryFolderAccess.bookmark(music)
            for file in try FileManager.default.contentsOfDirectory(at: source.appending(path: ".folders"), includingPropertiesForKeys: nil) {
                if let id = UUID(uuidString: file.lastPathComponent) {
                    authorizations[id] = LocalLibraryFolder(id: id, fileURL: music, bookmarkData: bookmark)
                }
            }
            // This test is explicitly granted the same Music root; original app-scoped bookmarks stay unchanged.
            imported = try await LocalLibraryLegacyMigration.migrate(from: source, into: store,
                backupDirectory: output.appending(path: "MigrationBackups"), authorizedFolders: authorizations)
            legacy = await store.snapshot().tracks
            let repeatCount = try await LocalLibraryLegacyMigration.migrate(from: source, into: store,
                backupDirectory: output.appending(path: "MigrationBackups"), authorizedFolders: authorizations)
            XCTAssertEqual(repeatCount, 0)
        }
        let folder = try await scanner.addFolder(music)
        let started = Date()
        let first = try await scanner.scan(folder.id)
        let scanSeconds = Date().timeIntervalSince(started)
        XCTAssertFalse(first.offline)
        XCTAssertFalse(first.cancelled)
        XCTAssertEqual(first.discovered, candidates.count)
        let scanned = await store.snapshot()
        let byID = Dictionary(uniqueKeysWithValues: scanned.tracks.map { ($0.id, $0) })
        for previous in legacy {
            let actual = try XCTUnwrap(byID[previous.id])
            XCTAssertEqual(actual.playbackID, previous.playbackID)
            XCTAssertEqual(actual.dateAdded, previous.dateAdded)
            XCTAssertEqual(actual.customArtworkURL, previous.customArtworkURL)
            XCTAssertEqual(actual.rating, previous.rating)
        }
        XCTAssertEqual(scanned.tracks.count + first.issues.count, first.discovered)
        let reopened = try await LocalLibraryDatabase.open(at: output)
        let restored = await reopened.snapshot()
        XCTAssertEqual(Set(restored.tracks.map(\.id)), Set(scanned.tracks.map(\.id)))
        for track in restored.tracks { XCTAssertEqual(track, byID[track.id]) }
        let secondScanner = LocalLibraryScanner(store: reopened, reader: TagLibMetadataReader(), artworkDirectory: output.appending(path: "Artwork"))
        let incrementalStart = Date()
        let second = try await secondScanner.scan(folder.id)
        let incrementalSeconds = Date().timeIntervalSince(incrementalStart)
        XCTAssertEqual(second.updated, 0)
        XCTAssertEqual(second.unchanged, restored.tracks.count)
        XCTAssertEqual(Set(second.issues.map(\.path)), Set(first.issues.map(\.path)))
        XCTAssertEqual(try fingerprints(under: music), before)
        for url in samples { XCTAssertEqual(try digest(url), digests[url.path]) }
        let summary: [String: Any] = [
            "driver": "production SwiftData + TagLibSwift", "migrated": imported,
            "discovered": first.discovered, "tracks": restored.tracks.count,
            "updated": first.updated, "scanSeconds": scanSeconds,
            "incrementalUpdated": second.updated, "incrementalUnchanged": second.unchanged,
            "incrementalSeconds": incrementalSeconds,
            "formats": Dictionary(grouping: restored.tracks, by: { $0.metadata.format }).mapValues(\.count),
            "notPlayable": restored.tracks.filter { !$0.metadata.isPlayable }.count,
            "artwork": restored.tracks.filter { $0.artworkHash != nil }.count,
            "issues": first.issues.map { ["path": $0.path, "message": $0.message] },
            "sourceStatChecked": before.count, "sourceDigestChecked": samples.count, "sourceUnchanged": true
        ]
        try JSONSerialization.data(withJSONObject: summary, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appending(path: "verification.json"), options: .atomic)
        print("Real Music: \(restored.tracks.count) tracks persisted/reopened; incremental \(second.updated) updates; \(first.issues.count) issues; source unchanged")
    }

    private func fingerprints(under root: URL) throws -> [String: LocalFileFingerprint] {
        var result: [String: LocalFileFingerprint] = [:]
        var enumerationError: Error?
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: root,
            includingPropertiesForKeys: [.isRegularFileKey], errorHandler: { _, error in enumerationError = error; return false }))
        for case let url as URL in enumerator where try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
            result[url.path] = try LocalLibraryFiles.fingerprint(url)
        }
        if let enumerationError { throw enumerationError }
        return result
    }
    private func digest(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let data = try handle.read(upToCount: 1_048_576), !data.isEmpty { hash.update(data: data) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
