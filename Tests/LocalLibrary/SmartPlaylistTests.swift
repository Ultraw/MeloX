import XCTest
import SwiftData
@testable import MeloXLocalLibrary

final class SmartPlaylistTests: XCTestCase {
    func testManagerCreateEditDeletePreservesOtherPlaylistsAndTracks() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "MeloX-Smart-Manager-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try await LocalLibraryDatabase.open(at: root)
        let original = track()
        try await store.register(.init(id: original.folderID, fileURL: URL(fileURLWithPath: "/tmp"), kind: .managed))
        try await store.apply([original], folderID: original.folderID)
        let preserved = LocalSmartPlaylist(name: "保留歌单")
        var edited = LocalSmartPlaylist(name: "管理验收")
        try await store.savePlaylist(preserved); try await store.savePlaylist(edited)
        let id = edited.id
        edited.name = "管理验收已修改"
        edited.rules = [.init(field: .rating, operation: .atLeast, number: 4)]
        edited.match = .any
        try await store.savePlaylist(edited)
        let reopened = try await LocalLibraryDatabase.open(at: root)
        var state = await reopened.snapshot()
        XCTAssertEqual(state.smartPlaylists.count, 2)
        XCTAssertEqual(state.smartPlaylists.first { $0.id == id }, edited)
        XCTAssertTrue(edited.matches(original, now: Date()))
        try await reopened.removePlaylist(id)
        let final = try await LocalLibraryDatabase.open(at: root)
        state = await final.snapshot()
        XCTAssertEqual(state.smartPlaylists, [preserved])
        XCTAssertEqual(state.tracks, [original])
    }
    private func track() -> LocalTrack {
        LocalTrack(id: UUID(), playbackID: LocalLibraryStore.playbackIDs.lowerBound + 1,
            folderID: UUID(), relativePath: "song.flac", fileURL: URL(fileURLWithPath: "/tmp/song.flac"),
            fingerprint: LocalFileFingerprint(size: 100, modifiedAt: .distantPast),
            metadata: LocalAudioMetadata(title: "Song", artist: "Solo", albumArtist: "Various Artists", album: "Album",
                genre: "Jazz", year: 2004, duration: 120, format: "FLAC", containerFormat: "FLAC", isPlayable: true),
            rating: 4, dateAdded: Date(timeIntervalSince1970: 1_000_000))
    }
    func testAllAnyUnknownAndNumericBoundaries() throws {
        let track = track(), now = track.dateAdded
        let flac = SmartPlaylistRule(field: .format, operation: .equals, text: "flac")
        let year = SmartPlaylistRule(field: .year, operation: .between, number: 2000, upperBound: 2004)
        var playlist = LocalSmartPlaylist(rules: [flac, year])
        XCTAssertTrue(playlist.matches(track, now: now))
        playlist.rules[1].upperBound = 2003
        XCTAssertFalse(playlist.matches(track, now: now))
        playlist.match = .any
        XCTAssertTrue(playlist.matches(track, now: now))
        var unknown = track; unknown.metadata.year = nil
        XCTAssertFalse(year.matches(unknown, now: now))
        XCTAssertTrue(SmartPlaylistRule(field: .year, operation: .unknown).matches(unknown, now: now))
        XCTAssertFalse(SmartPlaylistRule(field: .rating, operation: .atLeast, number: 6).isValid)
        XCTAssertFalse(SmartPlaylistRule(field: .year, operation: .between, number: 2020, upperBound: 2000).isValid)
        playlist.rules = []
        XCTAssertFalse(playlist.matches(track, now: now))
        XCTAssertEqual(try JSONDecoder().decode(LocalSmartPlaylist.self, from: JSONEncoder().encode(LocalSmartPlaylist(rules: [flac, year]))).rules, [flac, year])
    }
    func testRelativeDatesUseOneClockAndNeverPlayedIsExplicit() {
        var track = track()
        let now = track.dateAdded.addingTimeInterval(3 * 86_400)
        let recent = SmartPlaylistRule(field: .dateAdded, operation: .withinDays, number: 3)
        XCTAssertTrue(recent.matches(track, now: now))
        XCTAssertFalse(recent.matches(track, now: now.addingTimeInterval(0.001)))
        XCTAssertFalse(SmartPlaylistRule(field: .lastPlayedAt, operation: .olderThanDays, number: 0).matches(track, now: now))
        XCTAssertTrue(SmartPlaylistRule(field: .lastPlayedAt, operation: .unknown).matches(track, now: now))
        track.lastPlayedAt = now.addingTimeInterval(1)
        XCTAssertFalse(SmartPlaylistRule(field: .lastPlayedAt, operation: .withinDays, number: 7).matches(track, now: now))
    }
    func testColumnUnionIntersectionAndDownstreamReconciliation() {
        var jazz = track(); jazz.metadata.year = 1999
        var pop = jazz; pop.id = UUID(); pop.metadata.genre = "Pop"; pop.metadata.albumArtist = "Other"; pop.metadata.album = "Album"
        pop.metadata.year = 2004
        var unknown = jazz; unknown.id = UUID(); unknown.metadata.genre = nil; unknown.metadata.year = nil
        var namedUnknown = jazz; namedUnknown.id = UUID(); namedUnknown.metadata.genre = "未知流派"; namedUnknown.metadata.year = 2011
        let rows = [jazz, pop, unknown, namedUnknown]
        XCTAssertEqual(LocalLibraryBrowse.facets(rows, field: .genre).count, 4)
        XCTAssertNotEqual(LocalLibraryBrowse.key(jazz, facet: .album), LocalLibraryBrowse.key(pop, facet: .album))
        var selection = LocalLibraryColumnSelection(decades: [LocalLibraryBrowse.key(jazz, facet: .decade), LocalLibraryBrowse.key(pop, facet: .decade)])
        XCTAssertEqual(LocalLibraryBrowse.filter(rows, selection: selection).count, 2)
        selection.artists = [LocalLibraryBrowse.key(pop, facet: .albumArtist)]
        XCTAssertEqual(LocalLibraryBrowse.filter(rows, selection: selection).map(\.id), [pop.id])
        selection.decades = [LocalLibraryBrowse.key(jazz, facet: .decade)]
        selection.albums = [LocalLibraryBrowse.key(pop, facet: .album)]
        let cleaned = LocalLibraryBrowse.reconcile(selection, in: rows)
        XCTAssertTrue(cleaned.artists.isEmpty)
        XCTAssertTrue(cleaned.albums.isEmpty)
        XCTAssertEqual(LocalLibraryBrowse.search(rows, query: "flac solo").count, 4)
    }
    func testDecadeBoundariesUnknownYearsAndMultiSelection() {
        let years: [Int?] = [1989, 1990, 1999, 2000, 2009, 2010, nil, 0, 10000]
        let rows = years.map { year in
            var row = track(); row.metadata.year = year
            return row
        }
        let facets = LocalLibraryBrowse.facets(rows, field: .decade)
        XCTAssertEqual(facets.map(\.label), ["1980年代", "1990年代", "2000年代", "2010年代", "未知年代"])
        XCTAssertEqual(facets.map(\.count), [1, 2, 2, 1, 3])
        let selection = LocalLibraryColumnSelection(decades: ["decade:1990", "decade:2000"])
        XCTAssertEqual(LocalLibraryBrowse.filter(rows, selection: selection).compactMap(\.year), [1990, 1999, 2000, 2009])
        XCTAssertEqual(LocalLibraryBrowse.filter(rows, selections: ["unknown:decade"], field: .decade).count, 3)
    }
    func testFacetUsesLowestPlaybackIDForNormalizedLabel() {
        var first = track(), second = first
        first.metadata.albumArtist = "SÖLO"
        second.metadata.albumArtist = "solo"
        second.playbackID = first.playbackID + 1
        let facets = LocalLibraryBrowse.facets([second, first], field: .albumArtist)
        XCTAssertEqual(facets, [.init(id: "v:solo", label: "SÖLO", count: 2)])
    }
    func testV1MigrationAndPlaylistPersistence() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "MeloX-SchemaMigration-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let original = track()
        let folder = LocalLibraryFolder(id: original.folderID, fileURL: root, kind: .managed)
        try await Task.detached {
            let schema = Schema(versionedSchema: LocalLibrarySchemaV1.self)
            let config = ModelConfiguration("MeloXLocalLibrary", schema: schema, url: root.appending(path: "Library.store"), cloudKitDatabase: .none)
            let container = try ModelContainer(for: schema, configurations: [config])
            let context = ModelContext(container)
            context.insert(LocalLibrarySchemaV1.TrackRecord(original))
            context.insert(LocalLibrarySchemaV1.FolderRecord(folder))
            context.insert(LocalLibrarySchemaV1.LibraryInfo())
            try context.save()
        }.value
        let store = try await LocalLibraryDatabase.open(at: root)
        let migrated = await store.snapshot()
        XCTAssertEqual(migrated.tracks, [original])
        let playlist = LocalSmartPlaylist(name: "无损收藏")
        try await store.savePlaylist(playlist)
        try await store.setRating(5, tracks: [original.id])
        let reopened = try await LocalLibraryDatabase.open(at: root)
        let state = await reopened.snapshot()
        XCTAssertEqual(state.schemaVersion, 3)
        XCTAssertEqual(state.smartPlaylists, [playlist])
        XCTAssertEqual(state.tracks.first?.rating, 5)
        XCTAssertTrue(playlist.matches(try XCTUnwrap(state.tracks.first), now: Date()))
    }
    func testProductionV1CollectionCopyUpgradesWithoutTrackChanges() async throws {
        guard let path = ProcessInfo.processInfo.environment["MELOX_V1_LIBRARY_COPY"] else {
            throw XCTSkip("Set MELOX_V1_LIBRARY_COPY to a disposable copy of a closed v1 library")
        }
        let root = URL(fileURLWithPath: path)
        let store = try await LocalLibraryDatabase.open(at: root)
        let before = await store.snapshot()
        XCTAssertGreaterThan(before.tracks.count, 1_000)
        let playlist = LocalSmartPlaylist(name: "验证·v1 升级")
        try await store.savePlaylist(playlist)
        let reopened = try await LocalLibraryDatabase.open(at: root)
        let after = await reopened.snapshot()
        let tracks = Dictionary(uniqueKeysWithValues: before.tracks.map { ($0.id, $0) })
        XCTAssertEqual(after.tracks.count, tracks.count)
        for track in after.tracks { XCTAssertEqual(track, tracks[track.id]) }
        XCTAssertTrue(after.smartPlaylists.contains(playlist))
        XCTAssertEqual(after.schemaVersion, 3)
    }
}
