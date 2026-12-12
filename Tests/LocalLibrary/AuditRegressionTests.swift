import XCTest
import SwiftData
@testable import MeloXLocalLibrary

final class AuditRegressionTests: XCTestCase {
    actor Memory: LocalLibraryPersistence {
        var state = LocalLibraryState()
        var failing = false
        func load() -> LocalLibraryState { state }
        func save(_ next: LocalLibraryState) async throws {
            try await Task.sleep(for: .milliseconds(2))
            if failing { throw CocoaError(.fileWriteOutOfSpace) }
            state = next
        }
        func fail(_ value: Bool) { failing = value }
    }
    struct Reader: LocalMetadataReading {
        func read(_ url: URL) async throws -> LocalMetadataRead {
            if url.lastPathComponent == "bad.flac" { throw CocoaError(.fileReadCorruptFile) }
            return .init(metadata: .init(title: url.lastPathComponent, duration: 180, format: "FLAC", containerFormat: "FLAC", isPlayable: true))
        }
    }
    func setup() async throws -> (URL, Memory, LocalLibraryStore, LocalLibraryFolder, LocalTrack) {
        let root = FileManager.default.temporaryDirectory.appending(path: "MeloX-Audit-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appending(path: "song.flac")
        try Data("disposable".utf8).write(to: file)
        let memory = Memory(), store = try await LocalLibraryStore.open(persistence: memory)
        let folder = LocalLibraryFolder(id: UUID(), fileURL: root, kind: .managed)
        try await store.register(folder)
        let metadata = try await Reader().read(file).metadata
        let track = LocalTrack(id: UUID(), playbackID: LocalLibraryStore.playbackIDs.lowerBound + 1,
                               folderID: folder.id, relativePath: file.lastPathComponent, fileURL: file,
                               fingerprint: try LocalLibraryFiles.fingerprint(file), metadata: metadata, dateAdded: Date())
        try await store.apply([track], folderID: folder.id)
        return (root, memory, store, folder, track)
    }
    func testConcurrentWritesRebaseInsteadOfConflictingOrLosingStatistics() async throws {
        let (root, _, store, folder, track) = try await setup()
        defer { try? FileManager.default.removeItem(at: root) }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<40 { group.addTask { try await store.recordPlayback(track.playbackID, played: true, skipped: false, at: Date()) } }
            group.addTask { try await store.setRating(5, tracks: [track.id]) }
            group.addTask { try await store.apply([track], folderID: folder.id) }
            group.addTask { try await store.setFavorite([.init(kind: .song, key: track.id.uuidString)], enabled: true) }
            try await group.waitForAll()
        }
        let state = await store.snapshot()
        XCTAssertEqual(state.tracks[0].playCount, 40)
        XCTAssertEqual(state.tracks[0].rating, 5)
        XCTAssertEqual(state.userContent.favorites.count, 1)
        XCTAssertEqual(state.revision, 45)
    }
    func testRestoredTrackOutsideScanBaselineDoesNotBecomeMissing() async throws {
        let (root, _, store, folder, track) = try await setup()
        defer { try? FileManager.default.removeItem(at: root) }
        try await store.removeFromLibrary([track.id])
        let baseline = Set(await store.snapshot().tracks.map(\.id))
        try await store.restoreRemoved([track.id])
        try await store.finishScan(folderID: folder.id, seen: [], complete: true, offline: false, issues: [], baseline: baseline)
        let state = await store.snapshot()
        XCTAssertEqual(state.tracks.first?.availability, .available)
    }
    func testBadTagsDoNotBlockMissingDetectionAndOfflineTrashRecoversOnRescan() async throws {
        let (root, memory, store, folder, track) = try await setup()
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("bad tags".utf8).write(to: root.appending(path: "bad.flac"))
        _ = try await store.beginTrash(track.id)
        let disconnected = root.appendingPathExtension("disconnected")
        try FileManager.default.moveItem(at: root, to: disconnected)
        let reopened = try await LocalLibraryStore.open(persistence: memory)
        await LocalLibraryTrashService.recover(store: reopened)
        let offline = await reopened.snapshot()
        XCTAssertEqual(offline.userContent.pendingTrash, [track.id])
        try FileManager.default.moveItem(at: disconnected, to: root)
        let scanner = LocalLibraryScanner(store: reopened, reader: Reader(), artworkDirectory: root.appending(path: "art"))
        _ = try await scanner.scan(folder.id)
        var state = await reopened.snapshot()
        XCTAssertTrue(state.userContent.pendingTrash.isEmpty)
        XCTAssertEqual(state.tracks.first?.availability, .available)
        try FileManager.default.removeItem(at: track.fileURL)
        let report = try await scanner.scan(folder.id)
        state = await reopened.snapshot()
        XCTAssertEqual(report.issues.count, 1)
        XCTAssertEqual(state.tracks.first?.availability, .missing)
    }
    func testRuntimeRetainsFailedStatisticsRetriesAndDeduplicates() async throws {
        let (root, memory, store, _, track) = try await setup()
        defer { try? FileManager.default.removeItem(at: root) }
        let scanner = LocalLibraryScanner(store: store, reader: Reader(), artworkDirectory: root.appending(path: "art"))
        let runtime = LocalLibraryRuntime(root: root, opening: { (store, scanner) })
        let events = (0..<3).map { _ in LocalPlaybackEvent(sessionID: UUID(), playbackID: track.playbackID, kind: .played, date: Date()) }
        await memory.fail(true)
        await runtime.record(events)
        let warning = await runtime.statisticsIssue
        XCTAssertNotNil(warning)
        await memory.fail(false)
        await runtime.retryStatistics()
        await runtime.record(events)
        let state = await store.snapshot(), issue = await runtime.statisticsIssue
        XCTAssertNil(issue)
        XCTAssertEqual(state.tracks.first?.playCount, 3)
        let source = try await runtime.sourceInfo(Int(track.playbackID))
        XCTAssertEqual(source?.url, track.fileURL)
    }
    func testStalePlaybackWriteRollsBackChangedRecordAndHalfPoint() async throws {
        let (root, _, _, folder, track) = try await setup()
        defer { try? FileManager.default.removeItem(at: root) }
        let db = root.appending(path: "db")
        let current = try await LocalLibraryDatabase.open(at: db)
        try await current.register(folder)
        try await current.apply([track], folderID: folder.id)
        let stale = try await LocalLibraryDatabase.open(at: db)
        let baseline = await stale.snapshot()
        try await current.recordPlayback(track.playbackID, played: true, skipped: false, at: Date())
        do {
            try await stale.recordPlayback(track.playbackID, played: false, skipped: true, completed: true, at: Date())
            XCTFail("An outdated statistics write must not replace newer counters")
        } catch LocalLibraryError.conflict { }
        let staleAfter = await stale.snapshot()
        XCTAssertEqual(staleAfter, baseline)
        let disk = try await LocalLibraryDatabase.open(at: db).snapshot()
        XCTAssertEqual(disk.tracks[0].playCount, 1)
        XCTAssertEqual(disk.tracks[0].skipCount, 0)
        XCTAssertTrue(disk.userContent.halfRatedSongs.isEmpty)
        XCTAssertEqual(disk.revision, baseline.revision + 1)
    }

    func testArchivedPlaybackUpdateSurvivesReopenAndRestoration() async throws {
        let (root, _, _, folder, track) = try await setup()
        defer { try? FileManager.default.removeItem(at: root) }
        let db = root.appending(path: "db")
        let store = try await LocalLibraryDatabase.open(at: db)
        try await store.register(folder)
        try await store.apply([track], folderID: folder.id)
        try await store.removeFromLibrary([track.id])
        try await store.recordPlayback(track.playbackID, played: true, skipped: false, completed: true, at: Date())
        let reopened = try await LocalLibraryDatabase.open(at: db)
        let archived = await reopened.snapshot()
        XCTAssertTrue(archived.tracks.isEmpty)
        XCTAssertEqual(archived.userContent.removals.first?.track.playCount, 1)
        try await reopened.restoreRemoved([track.id])
        let restored = await reopened.snapshot()
        XCTAssertEqual(restored.tracks[0].playCount, 1)
        XCTAssertEqual(restored.rating(for: restored.tracks[0]), 0.5)
    }

    func testIncrementalPersistencePreservesUnchangedRowsAndReloadsAllUserChanges() async throws {
        let (root, _, _, folder, track) = try await setup()
        defer { try? FileManager.default.removeItem(at: root) }
        let db = root.appending(path: "db")
        let store = try await LocalLibraryDatabase.open(at: db)
        try await store.register(folder)
        var tracks = (0..<120).map { i in
            var value = track
            value.id = UUID(); value.playbackID += Int64(i); value.relativePath = "\(i).flac"
            value.fileURL = root.appending(path: value.relativePath)
            return value
        }
        try await store.apply(tracks, folderID: folder.id)
        try await store.setRating(4, tracks: [tracks[61].id])
        try await store.recordPlayback(tracks[2].playbackID, played: true, skipped: false, at: Date())
        try await store.removeFromLibrary([tracks[0].id])
        let expected = await store.snapshot()
        let reopened = try await LocalLibraryDatabase.open(at: db)
        let actual = await reopened.snapshot()
        XCTAssertEqual(Set(actual.tracks.map(\.id)), Set(expected.tracks.map(\.id)))
        XCTAssertEqual(actual.tracks.first { $0.id == tracks[61].id }?.rating, 4)
        XCTAssertEqual(actual.tracks.first { $0.id == tracks[2].id }?.playCount, 1)
        XCTAssertEqual(actual.userContent, expected.userContent)
        tracks.removeAll()
    }

    func testBackgroundCatalogRestoresOrderAndCommitsPlaybackDuringCompaction() async throws {
        let (root, _, _, folder, original) = try await setup()
        defer { try? FileManager.default.removeItem(at: root) }
        let db = root.appending(path: "db")
        let store = try await LocalLibraryDatabase.open(at: db)
        try await store.register(folder)
        let tracks = (0..<82).reversed().map { i -> LocalTrack in
            if i == 0 { return original }
            var track = original
            track.id = UUID(); track.playbackID += Int64(i)
            track.relativePath = "\(i).flac"; track.fileURL = root.appending(path: track.relativePath)
            return track
        }
        try await store.apply(tracks, folderID: folder.id)
        let retired = tracks[1]
        try await store.removeFromLibrary([retired.id])
        try await store.linkCloudSong(.init(id: 73, title: original.title, artists: [], durationMS: 180_000), track: original)
        let before = await store.snapshot()
        await store.setBackgroundPlayback(true)
        let compact = await store.isUsingPlaybackCatalog, checkpoint = await store.snapshot()
        XCTAssertTrue(compact)
        XCTAssertEqual(checkpoint, before)
        let hydrated = await store.isUsingPlaybackCatalog
        XCTAssertFalse(hydrated)
        await store.setBackgroundPlayback(true, retainingPlaybackIDs: [Int(original.playbackID)])
        let scanner = LocalLibraryScanner(store: store, reader: Reader(), artworkDirectory: root.appending(path: "art"))
        let runtime = LocalLibraryRuntime(root: root, opening: { (store, scanner) })
        let source = try await runtime.sourceInfo(Int(original.playbackID))
        XCTAssertEqual(source?.url, original.fileURL)
        let date = Date()
        await runtime.record([.init(sessionID: UUID(), playbackID: 73, kind: .completed, date: date)])
        try await store.recordPlayback(retired.playbackID, played: true, skipped: false, at: date)
        try await store.recordPlayback(original.playbackID, played: true, skipped: false, at: date)
        await runtime.recordPlaybackFailure(Int(original.playbackID), message: "Test error", at: date)
        let current = try await store.playbackTrack(original.playbackID), removed = try await store.playbackTrack(retired.playbackID)
        let archivedAfterWrites = await store.isUsingPlaybackCatalog, updated = await store.snapshot()
        XCTAssertTrue(archivedAfterWrites)
        XCTAssertEqual(current?.playCount, 1)
        XCTAssertEqual(removed?.playCount, 1)
        XCTAssertEqual(updated.rating(for: original), 0.5)
        XCTAssertEqual(updated.tracks.map(\.id), before.tracks.map(\.id))
        XCTAssertEqual(updated.userContent.refreshReport.playback.last?.trackID, original.id)
        let reopened = try await LocalLibraryDatabase.open(at: db).snapshot()
        XCTAssertEqual(reopened.userContent, updated.userContent)
        XCTAssertEqual(reopened.tracks.first { $0.id == original.id }, current)
        // A management write and a foreground transition may both arrive while
        // statistics and the catalogue are changing.
        await store.setBackgroundPlayback(true)
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { await store.setBackgroundPlayback(false) }
            group.addTask { try await store.setRating(4, tracks: [original.id]) }
            for _ in 0..<5 {
                group.addTask { try await store.recordPlayback(original.playbackID, played: true, skipped: false, at: date) }
            }
            try await group.waitForAll()
        }
        let foreground = await store.snapshot(), stillArchived = await store.isUsingPlaybackCatalog
        XCTAssertFalse(stillArchived)
        XCTAssertEqual(foreground.tracks.map(\.id), before.tracks.map(\.id))
        XCTAssertEqual(foreground.tracks.first { $0.id == original.id }?.playCount, 6)
        XCTAssertEqual(foreground.rating(for: try XCTUnwrap(foreground.tracks.first { $0.id == original.id })), 4)
    }

    func testLateCloudWriteReturnsHiddenLibraryToPlaybackCatalog() async throws {
        let (root, _, _, folder, original) = try await setup()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try await LocalLibraryDatabase.open(at: root.appending(path: "db"))
        try await store.register(folder)
        let tracks = (0..<72).map { i -> LocalTrack in
            var track = original
            track.id = UUID(); track.playbackID += Int64(i)
            track.relativePath = "\(i).flac"; track.fileURL = root.appending(path: track.relativePath)
            return track
        }
        try await store.apply(tracks, folderID: folder.id)
        await store.setBackgroundPlayback(true, retainingPlaybackIDs: [Int(tracks[0].playbackID)])
        // The network response arrives after the window already hid.
        let report = LocalLibraryRefreshReport.Cloud(completed: true)
        try await store.saveCloudReport(report)
        let compact = await store.isUsingPlaybackCatalog
        XCTAssertTrue(compact, "Finishing a cloud write after hide must release browsing records")
        for _ in 0..<3 {
            let feedback = try await store.feedbackSnapshot(Int(tracks[0].playbackID))
            XCTAssertEqual(feedback.tracks, [tracks[0]])
        }
        let afterFeedback = await store.isUsingPlaybackCatalog
        XCTAssertTrue(afterFeedback)

        // Two overlapping real jobs can materialize the catalogue; only the
        // final completion should release it while the window is hidden.
        await store.beginFullCatalogJob()
        await store.beginFullCatalogJob()
        _ = await store.snapshot()
        await store.endFullCatalogJob()
        let firstFinished = await store.isUsingPlaybackCatalog
        XCTAssertFalse(firstFinished)
        await store.endFullCatalogJob()
        let bothFinished = await store.isUsingPlaybackCatalog
        XCTAssertTrue(bothFinished)

        // A response from before the user returned must respect the latest
        // visibility request and preserve the foreground state.
        await store.beginFullCatalogJob()
        await store.setBackgroundPlayback(false)
        await store.endFullCatalogJob()
        await store.releaseInactiveCatalog()
        let stillForeground = await store.isUsingPlaybackCatalog
        XCTAssertFalse(stillForeground)
        let foreground = await store.snapshot()
        XCTAssertEqual(foreground.tracks, tracks)
        XCTAssertEqual(foreground.userContent.refreshReport.cloud, report)
    }

    func testCompactCatalogKeepsQueueOnTransientReadFailureAndLoadsOnceForBrowsing() async throws {
        actor CountingReader: LocalPlaybackTrackPersistence {
            let state: LocalLibraryState
            var loads = 0, failing = false
            init(_ state: LocalLibraryState) { self.state = state }
            func setFailure(_ flag: Bool) { failing = flag }
            func load() throws -> LocalLibraryState {
                loads += 1
                if failing { throw CocoaError(.fileReadUnknown) }
                return state
            }
            func fetchPlaybackTrack(_ lookup: LocalPlaybackTrackLookup, revision: Int) throws -> LocalTrack? {
                if failing { throw CocoaError(.fileReadUnknown) }
                switch lookup {
                case .id(let id): return state.tracks.first { $0.id == id }
                case .playbackID(let id): return state.tracks.first { $0.playbackID == id }
                }
            }
            func save(_ state: LocalLibraryState) throws { throw CocoaError(.fileWriteUnknown) }
            func savePlaybackChange(track: LocalTrack?, userContent: LocalLibraryUserContent?,
                                    replacingRevision: Int, schemaVersion: Int) throws { throw CocoaError(.fileWriteUnknown) }
        }
        let (root, _, _, folder, original) = try await setup()
        defer { try? FileManager.default.removeItem(at: root) }
        var base = LocalLibraryState()
        base.folders = [folder]
        base.tracks = (0..<65).map { i in
            var track = original
            track.id = UUID(); track.playbackID += Int64(i); track.relativePath = "\(i).flac"
            track.fileURL = root.appending(path: track.relativePath)
            return track
        }
        let reader = CountingReader(base)
        let store = try await LocalLibraryStore.open(persistence: reader)
        let queued = base.tracks[0]
        await store.setBackgroundPlayback(true, retainingPlaybackIDs: [Int(queued.playbackID)])
        await reader.setFailure(true)
        let available = try await store.playbackTrack(queued.playbackID)
        XCTAssertEqual(available, queued)
        let recovery = await store.snapshot()
        XCTAssertNotNil(recovery.readOnlyReason)
        XCTAssertEqual(recovery.tracks, [queued])
        await reader.setFailure(false)
        let first = await store.snapshot(), second = await store.snapshot()
        XCTAssertEqual(first, base)
        XCTAssertEqual(second, base)
        let loadCount = await reader.loads
        XCTAssertEqual(loadCount, 3, "Only initial open, failed read and first successful browse should read all rows")
    }
}

extension AuditRegressionTests {
    func testStrictYearsAndBlankAlbumArtistFallBackToTrackArtist() async throws {
        for valid in ["1999", "1999-01", "1999-01-31", "1999-01-31T12:30:00Z"] { XCTAssertEqual(LocalLibraryTagValues.year(valid), 1999, valid) }
        for invalid in ["99999", "19999-01-01", "1999foo", "1999-13-01", "1999-02-30", "0999", "２０２０"] { XCTAssertNil(LocalLibraryTagValues.year(invalid), invalid) }
        let (root, _, _, _, track) = try await setup()
        defer { try? FileManager.default.removeItem(at: root) }
        var blank = track; blank.metadata.artist = "Artist"; blank.metadata.album = "Album"; blank.metadata.albumArtist = "  "
        var absent = blank; absent.metadata.albumArtist = nil
        XCTAssertEqual(LocalLibraryBrowse.key(blank, facet: .albumArtist), LocalLibraryBrowse.key(absent, facet: .albumArtist))
        XCTAssertEqual(LocalLibraryBrowse.facets([blank, absent], field: .album).count, 1)
    }
    func testAtomicReplacementDoesNotInheritRatingOrStayExcluded() async throws {
        let (root, _, store, folder, track) = try await setup()
        defer { try? FileManager.default.removeItem(at: root) }
        try await store.setRating(5, tracks: [track.id])
        try await store.recordPlayback(track.playbackID, played: true, skipped: false, at: Date())
        // Atomic write replaces the inode while the old inode is still alive.
        try Data("replacement with different bytes".utf8).write(to: track.fileURL, options: .atomic)
        let scanner = LocalLibraryScanner(store: store, reader: Reader(), artworkDirectory: root.appending(path: "art"))
        _ = try await scanner.scan(folder.id)
        var state = await store.snapshot()
        XCTAssertEqual(state.tracks.count, 1)
        XCTAssertNotEqual(state.tracks[0].id, track.id)
        XCTAssertEqual(state.tracks[0].rating, 0)
        XCTAssertEqual(state.tracks[0].playCount, 0)
        XCTAssertEqual(state.userContent.removals[0].track.rating, 5)
        let current = state.tracks[0]
        try await store.removeFromLibrary([current.id])
        try Data("third file".utf8).write(to: track.fileURL, options: .atomic)
        _ = try await scanner.scan(folder.id)
        state = await store.snapshot()
        XCTAssertEqual(state.tracks.count, 1)
        XCTAssertNotEqual(state.tracks.first?.id, current.id)
        var recycled = current.fingerprint; recycled.modifiedAt += 10
        XCTAssertFalse(state.userContent.excludes(path: root.appending(path: "renamed.flac").path, fingerprint: recycled))
    }
    func testBadDatabaseRowOpensReadOnlyWithoutDeletingRawRecord() async throws {
        let schema = Schema(versionedSchema: LocalLibrarySchemaV3.self)
        let container = try ModelContainer(for: schema, configurations: [.init(schema: schema, isStoredInMemoryOnly: true)])
        let (root, _, _, folder, track) = try await setup()
        defer { try? FileManager.default.removeItem(at: root) }
        let context = ModelContext(container)
        context.insert(LocalLibrarySchemaV1.FolderRecord(folder))
        context.insert(LocalLibrarySchemaV1.TrackRecord(track))
        var broken = track; broken.id = UUID(); broken.playbackID += 10; broken.relativePath = "broken.flac"; broken.fileURL = root.appending(path: "broken.flac")
        let raw = LocalLibrarySchemaV1.TrackRecord(broken); raw.availability = "unknown-state"
        context.insert(raw); try context.save()
        let store = try await LocalLibraryStore.open(persistence: SwiftDataLocalLibraryPersistence(modelContainer: container))
        let state = await store.snapshot()
        XCTAssertNotNil(state.readOnlyReason)
        XCTAssertEqual(state.tracks.map(\.id), [track.id])
        do { try await store.setRating(5, tracks: [track.id]); XCTFail("Recovery projection must never be written back") }
        catch LocalLibraryError.recoveryRequired { }
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<LocalLibrarySchemaV1.TrackRecord>()), 2)
        XCTAssertEqual(raw.availability, "unknown-state")
    }
    func testLegacyPartialMigrationKeepsBadBytesAndCanResumeAfterRepair() async throws {
        let (root, _, store, _, _) = try await setup()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appending(path: "legacy"), backup = root.appending(path: "backups")
        let id = LocalLibraryStore.playbackIDs.lowerBound + 88
        let good = source.appending(path: String(id)), bad = source.appending(path: String(id + 1))
        try FileManager.default.createDirectory(at: good, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: bad, withIntermediateDirectories: true)
        let record: [String: Any] = ["id": id, "title": "Valid", "durationMS": 1000, "fileExtension": "flac"]
        try JSONSerialization.data(withJSONObject: record).write(to: good.appending(path: "track.json"))
        let badBytes = Data("not-json-original-bytes".utf8)
        try badBytes.write(to: bad.appending(path: "track.json"))
        let count = try await LocalLibraryLegacyMigration.migrate(from: source, into: store, backupDirectory: backup)
        var state = await store.snapshot()
        XCTAssertEqual(count, 1); XCTAssertEqual(state.tracks.count, 2)
        XCTAssertFalse(state.issues.isEmpty); XCTAssertTrue(state.completedMigrations.isEmpty)
        let backups = try FileManager.default.contentsOfDirectory(at: backup, includingPropertiesForKeys: nil)
        let payload = try JSONDecoder().decode([String: Data].self, from: Data(contentsOf: XCTUnwrap(backups.first)))
        XCTAssertEqual(payload["\(id + 1)/track.json"], badBytes)
        var fixed = record; fixed["id"] = id + 1
        try JSONSerialization.data(withJSONObject: fixed).write(to: bad.appending(path: "track.json"))
        _ = try await LocalLibraryLegacyMigration.migrate(from: source, into: store, backupDirectory: backup)
        state = await store.snapshot()
        XCTAssertEqual(state.tracks.count, 3)
        XCTAssertTrue(state.issues.isEmpty)
        XCTAssertEqual(state.completedMigrations.count, 1)
    }
    func testArtworkRepairsTruncatedCacheAndGarbageCollectsOnlyOldOrphans() async throws {
        let path = try XCTUnwrap(ProcessInfo.processInfo.environment["MELOX_LOCAL_LIBRARY_FIXTURES"])
        let data = try Data(contentsOf: URL(fileURLWithPath: path).appending(path: "cover.jpg"))
        let (root, _, _, _, originalTrack) = try await setup()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = LocalLibraryArtworkCache(directory: root.appending(path: "art"))
        let artwork = try cache.save(data)
        try Data().write(to: artwork.thumbnailURL)
        try Data("damaged".utf8).write(to: artwork.originalURL)
        let repaired = try cache.save(data)
        XCTAssertEqual(try Data(contentsOf: repaired.originalURL), data)
        XCTAssertGreaterThan(try Data(contentsOf: repaired.thumbnailURL).count, 0)
        let orphan = root.appending(path: "art/Originals/" + String(repeating: "a", count: 64) + ".image")
        try data.write(to: orphan)
        let old = Date().addingTimeInterval(-10 * 86_400)
        for file in [orphan, repaired.originalURL, repaired.thumbnailURL] { try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: file.path) }
        var track = originalTrack; track.artworkHash = repaired.hash
        var state = LocalLibraryState(); state.userContent.removals = [.init(track: track)]
        XCTAssertEqual(try cache.collectGarbage(state: state), 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: repaired.originalURL.path))
        state.userContent.removals = []
        XCTAssertEqual(try cache.collectGarbage(state: state), 2)
    }
}

extension AuditRegressionTests {
    func testOneUnwritableStatisticsEventDoesNotBlockOtherTracks() async throws {
        let (root, _, store, folder, track) = try await setup()
        defer { try? FileManager.default.removeItem(at: root) }
        var poison = track; poison.id = UUID(); poison.playbackID += 1; poison.relativePath = "poison.flac"
        poison.fileURL = root.appending(path: poison.relativePath); poison.playCount = Int.max
        try await store.apply([poison], folderID: folder.id)
        let scanner = LocalLibraryScanner(store: store, reader: Reader(), artworkDirectory: root.appending(path: "art"))
        let runtime = LocalLibraryRuntime(root: root, opening: { (store, scanner) })
        let events = [poison, track].map { LocalPlaybackEvent(sessionID: UUID(), playbackID: $0.playbackID, kind: .played, date: Date()) }
        await runtime.record(events)
        let state = await store.snapshot(), issue = await runtime.statisticsIssue
        XCTAssertEqual(state.tracks.first { $0.id == track.id }?.playCount, 1)
        XCTAssertEqual(state.tracks.first { $0.id == poison.id }?.playCount, Int.max)
        XCTAssertNotNil(issue)
    }
}

extension AuditRegressionTests {
    func testPrepareIsolatedRealFLACQueueFixture() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let output = env["MELOX_QUEUE_COPY_ROOT"], let music = env["MELOX_CONTEXT_MUSIC_ROOT"] else {
            throw XCTSkip("Opt-in sandbox-owned FLAC copies for the real PlayerStore integration check")
        }
        guard output.contains("/local.megatron.MeloX.phase2check/"), output.hasSuffix("/QueueIsolation") else { XCTFail("Disposable verification container only"); return }
        let root = URL(fileURLWithPath: output)
        guard !FileManager.default.fileExists(atPath: root.path) else { XCTFail("Fixture must be a new directory"); return }
        let audio = root.appending(path: "Audio")
        try FileManager.default.createDirectory(at: audio, withIntermediateDirectories: true)
        let store = try await LocalLibraryDatabase.open(at: root.appending(path: ".library"))
        let folder = LocalLibraryFolder(id: UUID(), fileURL: audio, kind: .managed)
        try await store.register(folder)
        let sources = Array(try LocalLibraryFiles.enumerate(URL(fileURLWithPath: music)).candidates.filter { $0.url.pathExtension.lowercased() == "flac" }.prefix(2))
        XCTAssertEqual(sources.count, 2)
        for (i, source) in sources.enumerated() {
            let url = audio.appending(path: "real-copy-\(i).flac")
            let before = try Data(contentsOf: source.url)
            try FileManager.default.copyItem(at: source.url, to: url)
            XCTAssertEqual(try Data(contentsOf: url), before)
            let metadata = try await TagLibMetadataReader().read(url).metadata
            XCTAssertTrue(metadata.isPlayable)
            let track = LocalTrack(id: UUID(), playbackID: LocalLibraryStore.playbackIDs.lowerBound + Int64(i + 1), folderID: folder.id,
                                   relativePath: url.lastPathComponent, fileURL: url, fingerprint: try LocalLibraryFiles.fingerprint(url), metadata: metadata, dateAdded: Date())
            try await store.apply([track], folderID: folder.id)
            XCTAssertEqual(try Data(contentsOf: source.url), before)
        }
    }
}

extension AuditRegressionTests {
    func testFutureDatabaseHeaderIsRejectedWithoutOverwritingIt() async throws {
        let schema = Schema(versionedSchema: LocalLibrarySchemaV3.self)
        let container = try ModelContainer(for: schema, configurations: [.init(schema: schema, isStoredInMemoryOnly: true)])
        let context = ModelContext(container), header = LocalLibrarySchemaV1.LibraryInfo()
        header.schemaVersion = 999
        context.insert(header); try context.save()
        do { _ = try await LocalLibraryStore.open(persistence: SwiftDataLocalLibraryPersistence(modelContainer: container)); XCTFail("Future library must not be opened for writes") }
        catch LocalLibraryError.futureSchema { }
        XCTAssertEqual(try context.fetch(FetchDescriptor<LocalLibrarySchemaV1.LibraryInfo>()).first?.schemaVersion, 999)
        XCTAssertTrue(LocalLibraryFiles.contains(URL(fileURLWithPath: "/tmp/song.flac"), in: URL(fileURLWithPath: "/")))
    }
}

extension AuditRegressionTests {
    func testLocalLRCOffsetClampsAtZeroPreservesTieOrderAndPlainText() {
        let raw = "[offset:500]\n[00:01.00]First\n[00:01.00]Second\n[00:00.10]Start"
        let normalized = LocalLibraryLRC.applyingOffset(to: raw)
        XCTAssertTrue(normalized.contains("[0:00.500]First\n[0:00.500]Second"), normalized)
        XCTAssertTrue(normalized.contains("[0:00.000]Start"), normalized)
        let delayed = LocalLibraryLRC.applyingOffset(to: "[offset:-1500]\n[01:59.00]A")
        XCTAssertTrue(delayed.contains("[2:00.500]A"), delayed)
        XCTAssertEqual(LocalLibraryLRC.applyingOffset(to: "[offset:invalid]\n[00:01.00]A"), "[offset:invalid]\n[00:01.00]A")
        XCTAssertEqual(LocalLibraryLRC.plainText("[ar:Artist]\n[ti:Song]\nPlain lyrics"), "Plain lyrics")
        XCTAssertTrue(LocalLibraryLRC.plainText("[ar:Artist]\n[offset:500]").isEmpty)
    }
}

extension AuditRegressionTests {
    func testUnicodeEquivalentPathsCannotCreateTwoTrackIdentities() async throws {
        let (root, _, store, folder, prototype) = try await setup()
        defer { try? FileManager.default.removeItem(at: root) }
        var a = prototype; a.id = UUID(); a.playbackID += 50; a.relativePath = "caf\u{e9}.flac"; a.fileURL = root.appending(path: a.relativePath)
        var b = a; b.id = UUID(); b.playbackID += 1; b.relativePath = "cafe\u{301}.flac"; b.fileURL = root.appending(path: b.relativePath)
        var state = LocalLibraryState(); state.folders = [folder]; state.tracks = [a, b]
        XCTAssertThrowsError(try LocalLibraryStore.validate(state))
        let scanner = LocalLibraryScanner(store: store, reader: Reader(), artworkDirectory: root.appending(path: "art"))
        if try root.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames == false {
            let original = try await scanner.addFolder(root, kind: .managed)
            let alias = try await scanner.addFolder(URL(fileURLWithPath: root.path.lowercased()), kind: .managed)
            XCTAssertEqual(original.id, alias.id, "Case aliases on an insensitive volume must share a folder identity")
        }
    }
}
