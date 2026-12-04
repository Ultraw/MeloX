import XCTest
import SwiftData
import CryptoKit
@testable import MeloXLocalLibrary

final class UserContentTests: XCTestCase {
    private actor Memory: LocalLibraryPersistence {
        var state = LocalLibraryState()
        var failNext = false
        func load() -> LocalLibraryState { state }
        func save(_ state: LocalLibraryState) throws {
            if failNext { failNext = false; throw CocoaError(.fileWriteUnknown) }
            self.state = state
        }
        func fail() { failNext = true }
    }
    private struct Reader: LocalMetadataReading {
        func read(_ url: URL) async throws -> LocalMetadataRead {
            .init(metadata: .init(title: url.lastPathComponent, duration: 1, format: "FLAC", containerFormat: "FLAC", isPlayable: true))
        }
    }
    private struct FakeTrash: LocalLibraryTrashing {
        var root: URL
        var persistence: Memory?
        func trash(_ url: URL, fingerprint: LocalFileFingerprint) async throws -> URL {
            guard try LocalLibraryFiles.fingerprint(url) == fingerprint else { throw LocalLibraryError.fileChanged }
            let target = root.appending(path: UUID().uuidString)
            try FileManager.default.moveItem(at: url, to: target)
            await persistence?.fail()
            return target
        }
        func restore(_ trashURL: URL, to original: URL, fingerprint: LocalFileFingerprint) async throws {
            guard !FileManager.default.fileExists(atPath: original.path) else { throw LocalLibraryError.conflict }
            try FileManager.default.moveItem(at: trashURL, to: original)
        }
    }
    private func root() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "MeloX-UserContent-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    private func track(_ root: URL, folder: UUID, number: Int) throws -> LocalTrack {
        let file = root.appending(path: "song\(number).flac")
        try Data("unmodified-audio-\(number)".utf8).write(to: file)
        return LocalTrack(id: UUID(), playbackID: LocalLibraryStore.playbackIDs.lowerBound + Int64(number), folderID: folder,
                          relativePath: file.lastPathComponent, fileURL: file, fingerprint: try LocalLibraryFiles.fingerprint(file),
                          metadata: .init(title: "Song \(number)", duration: 1, format: "FLAC", containerFormat: "FLAC", isPlayable: true), dateAdded: Date())
    }
    func testFavoritesAreIndependentPlaylistDeduplicatesAndRemovalRestoresOrder() async throws {
        let root = try root(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try await LocalLibraryDatabase.open(at: root.appending(path: "db"))
        let folder = LocalLibraryFolder(id: UUID(), fileURL: root, kind: .managed)
        try await store.register(folder)
        let tracks = try (1...3).map { try track(root, folder: folder.id, number: $0) }
        try await store.apply(tracks, folderID: folder.id)
        let album = LocalLibraryFavorite(kind: .album, key: "album")
        let song = LocalLibraryFavorite(kind: .song, key: tracks[0].id.uuidString)
        try await store.setFavorite([album], enabled: true)
        try await store.setRating(5, tracks: [tracks[0].id])
        var state = await store.snapshot()
        XCTAssertFalse(state.userContent.favorites.contains(song))
        let playlist = LocalPlaylist(name: "Road", trackIDs: [tracks[0].id])
        try await store.saveManualPlaylist(playlist)
        let count = try await store.addToPlaylist(playlist.id, tracks: [tracks[0].id, tracks[1].id, tracks[1].id, tracks[2].id])
        XCTAssertEqual(count, 2)
        try await store.removeFromLibrary([tracks[0].id, tracks[1].id])
        try await store.recordPlayback(tracks[0].playbackID, played: true, skipped: false, at: Date())
        state = await store.snapshot()
        XCTAssertEqual(state.tracks.map(\.id), [tracks[2].id])
        XCTAssertEqual(state.userContent.playlists[0].trackIDs, [tracks[2].id])
        try await store.restoreRemoved([tracks[0].id, tracks[1].id])
        let reopened = try await LocalLibraryDatabase.open(at: root.appending(path: "db"))
        state = await reopened.snapshot()
        XCTAssertEqual(state.userContent.playlists[0].trackIDs, tracks.map(\.id))
        XCTAssertEqual(state.tracks.first { $0.id == tracks[0].id }?.rating, 5)
        XCTAssertEqual(state.tracks.first { $0.id == tracks[0].id }?.playCount, 1)
        XCTAssertEqual(state.userContent.favorites, [album])
        try await store.removeFromPlaylist(playlist.id, tracks: [tracks[0].id])
        XCTAssertTrue(FileManager.default.fileExists(atPath: tracks[0].fileURL.path))
    }
    func testRemovedFilesDoNotReturnOnForcedRescanAndInFlightApply() async throws {
        let root = try root(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try await LocalLibraryStore.open(persistence: Memory())
        let scanner = LocalLibraryScanner(store: store, reader: Reader(), artworkDirectory: root.appending(path: "art"))
        let folder = try await scanner.addFolder(root, kind: .managed)
        let track = try track(root, folder: folder.id, number: 1)
        try await store.apply([track], folderID: folder.id)
        try await store.removeFromLibrary([track.id])
        try await store.apply([track], folderID: folder.id)
        _ = try await scanner.scan(folder.id, force: true)
        let state = await store.snapshot()
        XCTAssertTrue(state.tracks.isEmpty)
        XCTAssertEqual(state.userContent.removals.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: track.fileURL.path))
    }
    func testTrashRollbackOnDatabaseFailureAndFingerprintProtection() async throws {
        let root = try root(); defer { try? FileManager.default.removeItem(at: root) }
        let memory = Memory()
        let store = try await LocalLibraryStore.open(persistence: memory)
        let folder = LocalLibraryFolder(id: UUID(), fileURL: root, kind: .managed)
        try await store.register(folder)
        let track = try track(root, folder: folder.id, number: 1)
        let original = try Data(contentsOf: track.fileURL)
        try await store.apply([track], folderID: folder.id)
        let rolledBack = await LocalLibraryTrashService.run(store: store, ids: [track.id], driver: FakeTrash(root: root, persistence: memory))
        XCTAssertEqual(rolledBack.removed, 0)
        XCTAssertFalse(rolledBack.failures.isEmpty)
        XCTAssertEqual(try Data(contentsOf: track.fileURL), original)
        var state = await store.snapshot()
        XCTAssertEqual(state.tracks.count, 1)
        XCTAssertTrue(state.userContent.pendingTrash.isEmpty)
        try Data("replacement".utf8).write(to: track.fileURL)
        let protected = await LocalLibraryTrashService.run(store: store, ids: [track.id], driver: FakeTrash(root: root))
        XCTAssertEqual(protected.removed, 0)
        XCTAssertEqual(try Data(contentsOf: track.fileURL), Data("replacement".utf8))
        state = await store.snapshot()
        XCTAssertEqual(state.tracks.count, 1)
    }
    func testV2DatabaseMigrationPreservesTracksAndSmartPlaylists() async throws {
        let root = try root(); defer { try? FileManager.default.removeItem(at: root) }
        let folder = LocalLibraryFolder(id: UUID(), fileURL: root, kind: .managed)
        let track = try track(root, folder: folder.id, number: 1)
        let smart = LocalSmartPlaylist(name: "FLAC")
        try await Task.detached {
            let schema = Schema(versionedSchema: LocalLibrarySchemaV2.self)
            let config = ModelConfiguration("MeloXLocalLibrary", schema: schema, url: root.appending(path: "Library.store"), cloudKitDatabase: .none)
            let container = try ModelContainer(for: schema, configurations: [config])
            let context = ModelContext(container)
            context.insert(LocalLibrarySchemaV1.TrackRecord(track))
            context.insert(LocalLibrarySchemaV1.FolderRecord(folder))
            let info = LocalLibrarySchemaV1.LibraryInfo(); info.schemaVersion = 2; context.insert(info)
            context.insert(try LocalLibrarySchemaV2.SmartPlaylistRecord(smart))
            try context.save()
        }.value
        let store = try await LocalLibraryDatabase.open(at: root)
        let state = await store.snapshot()
        XCTAssertEqual(state.schemaVersion, 3)
        XCTAssertEqual(state.tracks, [track])
        XCTAssertEqual(state.smartPlaylists, [smart])
        XCTAssertEqual(state.userContent, .init())
    }
    func testInterruptedTrashRecoveryRetainsMissingRecord() async throws {
        let root = try root(); defer { try? FileManager.default.removeItem(at: root) }
        let memory = Memory()
        var store = try await LocalLibraryStore.open(persistence: memory)
        let folder = LocalLibraryFolder(id: UUID(), fileURL: root, kind: .managed)
        try await store.register(folder)
        let track = try track(root, folder: folder.id, number: 1)
        try await store.apply([track], folderID: folder.id)
        _ = try await store.beginTrash(track.id)
        // A running filesystem operation must not be mistaken for a crash.
        await LocalLibraryTrashService.recover(store: store)
        let running = await store.snapshot()
        XCTAssertEqual(running.userContent.pendingTrash, [track.id])
        store = try await LocalLibraryStore.open(persistence: memory)
        await LocalLibraryTrashService.recover(store: store)
        var state = await store.snapshot()
        XCTAssertTrue(state.userContent.pendingTrash.isEmpty)
        XCTAssertEqual(state.tracks[0].availability, .available)
        _ = try await store.beginTrash(track.id)
        try FileManager.default.moveItem(at: track.fileURL, to: root.appending(path: "interrupted.flac"))
        store = try await LocalLibraryStore.open(persistence: memory)
        await LocalLibraryTrashService.recover(store: store)
        state = await store.snapshot()
        XCTAssertEqual(state.tracks[0].availability, .missing)
        XCTAssertFalse(state.issues.isEmpty)
        XCTAssertTrue(state.userContent.pendingTrash.isEmpty)
    }
    func testActualMusicCopiesMoveToSystemTrashWithoutChangingSourceOrLyrics() async throws {
        guard let path = ProcessInfo.processInfo.environment["MELOX_CONTEXT_MUSIC_ROOT"] else {
            throw XCTSkip("Set MELOX_CONTEXT_MUSIC_ROOT for real FLAC/MP3 copy-to-trash validation")
        }
        let files = try LocalLibraryFiles.enumerate(URL(fileURLWithPath: path)).candidates
        let root = try root(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try await LocalLibraryDatabase.open(at: root.appending(path: "db"))
        let folder = LocalLibraryFolder(id: UUID(), fileURL: root, kind: .managed)
        try await store.register(folder)
        for (index, format) in ["flac", "mp3"].enumerated() {
            let source = try XCTUnwrap(files.first { $0.url.pathExtension.lowercased() == format }?.url)
            let digest = SHA256.hash(data: try Data(contentsOf: source))
            let copy = root.appending(path: "MeloX-Disposable-" + UUID().uuidString + "." + format)
            try FileManager.default.copyItem(at: source, to: copy)
            let lyrics = copy.deletingPathExtension().appendingPathExtension("lrc")
            try Data("[00:00.00]Disposable sidecar".utf8).write(to: lyrics)
            let metadata = try await TagLibMetadataReader().read(copy).metadata
            let track = LocalTrack(id: UUID(), playbackID: LocalLibraryStore.playbackIDs.lowerBound + 100 + Int64(index),
                folderID: folder.id, relativePath: copy.lastPathComponent, fileURL: copy,
                fingerprint: try LocalLibraryFiles.fingerprint(copy), metadata: metadata, dateAdded: Date())
            try await store.apply([track], folderID: folder.id)
            let result = await LocalLibraryTrashService.run(store: store, ids: [track.id], driver: LocalLibrarySystemTrash())
            XCTAssertEqual(result.removed, 1, result.failures.joined(separator: "\n"))
            let state = await store.snapshot()
            let trash = try XCTUnwrap(state.userContent.removals.first { $0.id == track.id }?.trashURL)
            XCTAssertEqual(SHA256.hash(data: try Data(contentsOf: trash)), digest)
            XCTAssertEqual(SHA256.hash(data: try Data(contentsOf: source)), digest)
            XCTAssertTrue(FileManager.default.fileExists(atPath: lyrics.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
            // Return only this disposable copy before deleting its test folder.
            try await LocalLibrarySystemTrash().restore(trash, to: copy, fingerprint: track.fingerprint)
        }
    }
    func testPrepareDisposableDesktopContextMenuCopies() async throws {
        guard let library = ProcessInfo.processInfo.environment["MELOX_CONTEXT_UI_LIBRARY"],
              let music = ProcessInfo.processInfo.environment["MELOX_CONTEXT_MUSIC_ROOT"] else {
            throw XCTSkip("Opt-in seeding of a CLOSED disposable desktop verification library")
        }
        // This entry point only accepts the existing isolated verification app.
        XCTAssertTrue(library.contains("/local.megatron.MeloX.phase2check/"))
        guard library.contains("/local.megatron.MeloX.phase2check/") else { return }
        let directory = URL(fileURLWithPath: library)
        let copies = directory.deletingLastPathComponent().appending(path: "ContextMenuDisposableCopies")
        try FileManager.default.createDirectory(at: copies, withIntermediateDirectories: true)
        let store = try await LocalLibraryDatabase.open(at: directory)
        let before = await store.snapshot()
        let folder = LocalLibraryFolder(id: UUID(), fileURL: copies, kind: .managed, isReadOnly: false)
        try await store.register(folder)
        let files = try LocalLibraryFiles.enumerate(URL(fileURLWithPath: music)).candidates
        for (index, format) in ["flac", "mp3"].enumerated() {
            let source = try XCTUnwrap(files.first { $0.url.pathExtension.lowercased() == format }?.url)
            let copy = copies.appending(path: "ContextMenu-\(UUID().uuidString).\(format)")
            try FileManager.default.copyItem(at: source, to: copy)
            var metadata = try await TagLibMetadataReader().read(copy).metadata
            metadata.title = "右键验收副本 \(format.uppercased())"
            metadata.artist = "右键验收歌手"; metadata.albumArtist = "右键验收歌手"; metadata.album = "右键验收专辑"
            let track = LocalTrack(id: UUID(), playbackID: LocalLibraryStore.playbackIDs.lowerBound + 9000 + Int64(index),
                folderID: folder.id, relativePath: copy.lastPathComponent, fileURL: copy,
                fingerprint: try LocalLibraryFiles.fingerprint(copy), metadata: metadata, dateAdded: Date())
            try await store.apply([track], folderID: folder.id)
        }
        let after = await store.snapshot()
        XCTAssertEqual(after.tracks.count, before.tracks.count + 2)
        let originalIDs = Set(before.tracks.map(\.id))
        XCTAssertEqual(Set(after.tracks.filter { originalIDs.contains($0.id) }.map(\.id)), originalIDs)
        for track in before.tracks { XCTAssertEqual(after.tracks.first { $0.id == track.id }, track) }
        print("Seeded only disposable copies into closed verification library: \(copies.path)")
    }
}
