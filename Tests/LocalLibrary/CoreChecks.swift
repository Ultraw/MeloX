import Foundation

actor TestLibraryPersistence: LocalLibraryPersistence {
    var state: LocalLibraryState
    var fail = false
    init(_ state: LocalLibraryState = LocalLibraryState()) { self.state = state }
    func load() -> LocalLibraryState { state }
    func save(_ next: LocalLibraryState) throws {
        if fail { throw CocoaError(.fileWriteOutOfSpace) }
        state = next
    }
    func setFailure(_ value: Bool) { fail = value }
}
actor TestMetadataReader: LocalMetadataReading {
    var calls = 0; var active = 0; var peak = 0
    var delay: UInt64 = 2_000_000
    func read(_ url: URL) async throws -> LocalMetadataRead {
        calls += 1; active += 1; peak = max(peak, active)
        defer { active -= 1 }
        try await Task.sleep(nanoseconds: delay)
        if url.lastPathComponent.hasPrefix("broken") { throw CocoaError(.fileReadCorruptFile) }
        return LocalMetadataRead(metadata: LocalAudioMetadata(title: url.deletingPathExtension().lastPathComponent,
            artist: "Artist", albumArtist: "Album Artist", album: "Album", year: 2004,
            trackNumber: 1, discNumber: 1, duration: 10, bitrate: 1_000_000, sampleRate: 96_000, bitDepth: 24,
            format: "FLAC", containerFormat: "FLAC", isPlayable: true), embeddedArtwork: nil)
    }
    func setDelay(_ value: UInt64) { delay = value }
}
@main struct LocalLibraryCoreChecks {
    static var checks = 0
    static func expect(_ value: Bool, _ name: String) { checks += 1; precondition(value, "FAILED: " + name) }
    static func main() async throws {
        let manager = FileManager.default
        let temp = manager.temporaryDirectory.appending(path: "MeloX-Phase1-" + UUID().uuidString)
        try manager.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: temp) }
        let music = temp.appending(path: "Music")
        try manager.createDirectory(at: music, withIntermediateDirectories: true)
        for number in 0..<20 { try Data([UInt8(number)]).write(to: music.appending(path: "\(number).flac")) }
        let persistence = TestLibraryPersistence()
        let store = try await LocalLibraryStore.open(persistence: persistence)
        let reader = TestMetadataReader()
        let scanner = LocalLibraryScanner(store: store, reader: reader, artworkDirectory: temp.appending(path: "Artwork"))
        let folder = try await scanner.addFolder(music, kind: .managed)
        var report = try await scanner.scan(folder.id, concurrency: 3)
        expect(report.updated == 20 && report.issues.isEmpty, "new files indexed")
        let peak = await reader.peak
        expect(peak <= 3 && peak > 1, "metadata concurrency is bounded and parallel")
        var state = await store.snapshot()
        expect(Set(state.tracks.map(\.playbackID)).count == 20, "unique playback IDs")
        expect(state.tracks.allSatisfy { LocalLibraryStore.playbackIDs.contains($0.playbackID) }, "local identity namespace")
        let originalIDs = Dictionary(uniqueKeysWithValues: state.tracks.map { ($0.relativePath, $0.id) })
        let calls = await reader.calls
        report = try await scanner.scan(folder.id)
        expect(report.updated == 0 && report.unchanged == 20, "incremental scan skips unchanged files")
        expect(await reader.calls == calls, "unchanged files do not read tags")
        expect(Dictionary(uniqueKeysWithValues: await store.snapshot().tracks.map { ($0.relativePath, $0.id) }) == originalIDs, "rescan identity stability")

        let file = music.appending(path: "0.flac")
        try Data([0, 1]).write(to: file)
        report = try await scanner.scan(folder.id)
        expect(report.updated == 1 && report.unchanged == 19, "size change reparses only modified file")
        expect(await store.snapshot().tracks.first { $0.relativePath == "0.flac" }?.id == originalIDs["0.flac"], "changed tags keep ID")
        let modified = try LocalLibraryFiles.fingerprint(file)
        try manager.setAttributes([.modificationDate: modified.modifiedAt.addingTimeInterval(10)], ofItemAtPath: file.path)
        report = try await scanner.scan(folder.id)
        expect(report.updated == 1, "mtime change reparses")
        let moved = music.appending(path: "moved.flac")
        try manager.moveItem(at: file, to: moved)
        report = try await scanner.scan(folder.id)
        expect(await store.snapshot().tracks.count == 20, "move does not duplicate record")
        expect(await store.snapshot().tracks.first { $0.relativePath == "moved.flac" }?.id == originalIDs["0.flac"], "file identity survives move")

        // Seed user metadata through persistence, then open a fresh production store.
        state = await store.snapshot()
        state.tracks[0].rating = 5; state.tracks[0].playCount = 7; state.tracks[0].skipCount = 2
        state.tracks[0].customArtworkURL = temp.appending(path: "manual.jpg")
        let preservedID = state.tracks[0].id
        let seeded = TestLibraryPersistence(state)
        let seededStore = try await LocalLibraryStore.open(persistence: seeded)
        let seededScanner = LocalLibraryScanner(store: seededStore, reader: reader, artworkDirectory: temp.appending(path: "Art2"))
        _ = try await seededScanner.scan(folder.id, force: true)
        let kept = await seededStore.snapshot().tracks.first { $0.id == preservedID }!
        expect(kept.rating == 5 && kept.playCount == 7 && kept.skipCount == 2 && kept.customArtworkURL != nil, "scan preserves user edits and statistics")

        try manager.removeItem(at: moved)
        _ = try await scanner.scan(folder.id)
        expect(await store.snapshot().tracks.first { $0.id == originalIDs["0.flac"] }?.availability == .missing, "complete scan marks deleted file missing")
        expect(await store.snapshot().tracks.count == 20, "missing track keeps statistics and identity")
        let offline = temp.appending(path: "Offline")
        try manager.moveItem(at: music, to: offline)
        report = try await scanner.scan(folder.id)
        expect(report.offline && report.issues.count == 1, "missing mount reported offline")
        expect(await store.snapshot().tracks.allSatisfy { $0.availability == .offline }, "offline does not purge tracks")
        try manager.moveItem(at: offline, to: music)
        _ = try await scanner.scan(folder.id)
        expect(await store.snapshot().tracks.filter { $0.availability == .available }.count == 19, "mounted folder recovers available tracks")

        try Data([1]).write(to: music.appending(path: "broken.flac"))
        try manager.removeItem(at: music.appending(path: "1.flac"))
        report = try await scanner.scan(folder.id)
        expect(report.issues.count == 1 && report.updated == 0, "per-file error reported")
        expect(await store.snapshot().tracks.first { $0.id == originalIDs["1.flac"] }?.availability == .missing, "bad tags do not block missing-file detection")
        try manager.removeItem(at: music.appending(path: "broken.flac"))
        try Data([1]).write(to: music.appending(path: "1.flac"))

        let outside = temp.appending(path: "outside.flac")
        try Data([1]).write(to: outside)
        try manager.createSymbolicLink(at: music.appending(path: "link.flac"), withDestinationURL: outside)
        let enumeration = try LocalLibraryFiles.enumerate(music)
        expect(enumeration.issues.contains { $0.path.hasSuffix("link.flac") }, "symlink escape rejected")
        expect(!enumeration.candidates.contains { $0.url == outside }, "outside files aren't read")
        try manager.removeItem(at: music.appending(path: "link.flac"))

        await reader.setDelay(20_000_000)
        let scan = Task { try await scanner.scan(folder.id, concurrency: 2, force: true) }
        try await Task.sleep(nanoseconds: 5_000_000)
        do { _ = try await scanner.scan(folder.id); expect(false, "duplicate scan must reject") }
        catch { expect(true, "same-folder overlapping scans rejected") }
        scan.cancel()
        let cancelled = try await scan.value
        expect(cancelled.cancelled, "cancelled scan reports cancellation")
        expect(await store.snapshot().tracks.count == 20, "cancellation does not purge records")
        await reader.setDelay(2_000_000)

        let prior = await store.snapshot().tracks[0]
        try await store.apply([prior], folderID:folder.id)
        do { try await store.apply([prior], folderID:folder.id); expect(false, "stale write") }
        catch LocalLibraryError.conflict { expect(true, "stale revisions rejected") }
        let revision = await store.snapshot().revision
        await persistence.setFailure(true)
        do { try await store.register(LocalLibraryFolder(id: UUID(), fileURL: temp, kind: .managed)); expect(false, "save should fail") }
        catch { expect(await store.snapshot().revision == revision, "failed commit does not publish state") }
        await persistence.setFailure(false)
        var invalid = await store.snapshot()
        invalid.tracks[0].rating = 6
        do { try LocalLibraryStore.validate(invalid); expect(false, "invalid rating") } catch { expect(true, "rating range enforced") }
        invalid = await store.snapshot(); invalid.tracks[0].relativePath = "../escape.flac"
        do { try LocalLibraryStore.validate(invalid); expect(false, "invalid path") } catch { expect(true, "relative traversal rejected") }
        invalid = await store.snapshot(); invalid.tracks[0].playbackID = 1
        do { try LocalLibraryStore.validate(invalid); expect(false, "invalid ID") } catch { expect(true, "online IDs not reused") }

        let legacy = temp.appending(path: "Legacy")
        let legacyID = LocalLibraryStore.playbackIDs.lowerBound + 200
        let legacyDir = legacy.appending(path: String(legacyID))
        try manager.createDirectory(at: legacyDir, withIntermediateDirectories: true)
        try Data([1,2,3]).write(to: legacyDir.appending(path: "audio.flac"))
        let record: [String:Any] = ["id":legacyID,"title":"Legacy","artist":"Artist","album":"Album","durationMS":10000,"fileExtension":"flac","addedAt":100.0]
        try JSONSerialization.data(withJSONObject: record).write(to: legacyDir.appending(path: "track.json"))
        let migratedStore = try await LocalLibraryStore.open(persistence: TestLibraryPersistence())
        let imported = try await LocalLibraryLegacyMigration.migrate(from: legacy, into: migratedStore, backupDirectory: temp.appending(path: "Backups"))
        expect(imported == 1, "legacy metadata imported")
        let migrated = await migratedStore.snapshot().tracks[0]
        expect(migrated.playbackID == legacyID && migrated.title == "Legacy" && migrated.dateAdded == Date(timeIntervalSinceReferenceDate:100), "legacy IDs, labels and dates preserved")
        expect(migrated.metadataVersion == 0 && !migrated.metadata.isPlayable, "legacy audio properties await verification")
        expect(try await LocalLibraryLegacyMigration.migrate(from: legacy, into: migratedStore, backupDirectory: temp.appending(path:"Backups")) == 0, "migration is idempotent")
        expect(try Data(contentsOf: legacyDir.appending(path:"audio.flac")) == Data([1,2,3]), "migration leaves source audio intact")
        expect(try manager.contentsOfDirectory(atPath: temp.appending(path:"Backups").path).count == 1, "migration metadata backup retained")
        if CommandLine.arguments.count > 1 {
            let imageData = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
            let cache = LocalLibraryArtworkCache(directory: temp.appending(path:"Cache"))
            let first = try cache.save(imageData)
            let second = try cache.save(imageData)
            expect(first.hash == second.hash && first.thumbnailURL == second.thumbnailURL, "cover content deduplication")
            expect(try Data(contentsOf:first.originalURL) == imageData, "original artwork bytes retained")
            expect(try manager.contentsOfDirectory(atPath:temp.appending(path:"Cache/Originals").path).count == 1, "one original cached")
            // A cover change alone must invalidate the incremental metadata cache.
            try imageData.write(to:music.appending(path:"cover.jpg"))
            report = try await scanner.scan(folder.id)
            expect(report.updated == 19, "sidecar addition invalidates unchanged audio")
            expect(await store.snapshot().tracks.filter { $0.availability == .available }.allSatisfy { $0.artworkHash != nil }, "folder artwork fallback")
        }
        if ProcessInfo.processInfo.environment["MELOX_TEST_BOOKMARKS"] == "1" {
            let referencedStore = try await LocalLibraryStore.open(persistence:TestLibraryPersistence())
            let referencedScanner = LocalLibraryScanner(store:referencedStore, reader:reader, artworkDirectory:temp.appending(path:"RefArt"))
            let root = try await referencedScanner.addFolder(music)
            expect(root.bookmarkData != nil && root.isReadOnly, "read-only security bookmark created")
            let resolved = try LocalLibraryFolderAccess.resolve(root)
            expect(resolved.url.standardizedFileURL == music.standardizedFileURL, "persisted bookmark resolves original folder")
            let result = try await referencedScanner.scan(root.id)
            expect(result.issues.isEmpty && result.updated == 19, "referenced folder scan holds access grant")
            let special = temp.appending(path: "SpecialNames")
            try manager.createDirectory(at: special, withIntermediateDirectories: true)
            for name in ["歌手 A;歌手 B.flac", "百分号% #问号?.flac"] {
                try Data([1, 2, 3]).write(to: special.appending(path: name))
            }
            let specialRoot = try await referencedScanner.addFolder(special)
            let specialFirst = try await referencedScanner.scan(specialRoot.id)
            let beforeCalls = await reader.calls
            let specialAgain = try await referencedScanner.scan(specialRoot.id)
            expect(specialFirst.updated == 2 && specialAgain.updated == 0 && specialAgain.unchanged == 2,
                   "bookmark URL encoding does not reparse semicolon or escaped filenames")
            expect(await reader.calls == beforeCalls, "special filenames skip all unchanged tag reads")
        }
        var future = LocalLibraryState(); future.schemaVersion = 999
        do { _ = try await LocalLibraryStore.open(persistence:TestLibraryPersistence(future)); expect(false, "future schema") }
        catch LocalLibraryError.futureSchema { expect(true, "future schemas are not reset") }
        let nested = music.appending(path:"Nested")
        try manager.createDirectory(at:nested,withIntermediateDirectories:true)
        try Data([5]).write(to:nested.appending(path:"nested.flac"))
        _ = try await scanner.scan(folder.id)
        let nestedFolder = try await scanner.addFolder(nested,kind:.managed)
        let overlap = try await scanner.scan(nestedFolder.id)
        expect(overlap.updated == 0 && overlap.unchanged == 1 && overlap.issues.isEmpty, "overlapping roots don't duplicate physical files")
        expect(await store.snapshot().tracks.count == 21, "overlapping roots preserve original owner")
        let badSource = temp.appending(path:"BadLegacy")
        let badID = legacyID + 1
        let badFolderID = UUID()
        try manager.createDirectory(at:badSource.appending(path:String(badID)),withIntermediateDirectories:true)
        try manager.createDirectory(at:badSource.appending(path:".folders"),withIntermediateDirectories:true)
        try Data("invalid bookmark".utf8).write(to:badSource.appending(path:".folders/"+badFolderID.uuidString))
        let badRecord: [String:Any] = ["id":badID,"title":"Authorized","durationMS":10000,"fileExtension":"flac",
            "location":["folderID":badFolderID.uuidString,"relativePath":"nested.flac"]]
        try JSONSerialization.data(withJSONObject:badRecord).write(to:badSource.appending(path:"\(badID)/track.json"))
        let badStore = try await LocalLibraryStore.open(persistence:TestLibraryPersistence())
        _ = try await LocalLibraryLegacyMigration.migrate(from:badSource,into:badStore,backupDirectory:temp.appending(path:"BadBackup"))
        let badState = await badStore.snapshot()
        expect(badState.tracks.isEmpty && !badState.issues.isEmpty, "invalid grants remain reported and retryable")
        let override = LocalLibraryFolder(id:badFolderID,fileURL:nested,kind:.managed)
        let restored = try await LocalLibraryLegacyMigration.migrate(from:badSource,into:badStore,backupDirectory:temp.appending(path:"BadBackup"),authorizedFolders:[badFolderID:override])
        expect(restored == 1, "explicit reauthorization permits migration")
        expect(try Data(contentsOf:badSource.appending(path:".folders/"+badFolderID.uuidString)) == Data("invalid bookmark".utf8), "old grants are preserved in source")
        print("Phase 1 core: \(checks) checks passed")
    }
}
