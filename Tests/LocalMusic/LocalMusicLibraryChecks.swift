import Foundation

@main
struct LocalMusicLibraryChecks {
    static var checks = 0
    static func expect(_ condition: Bool, _ message: String) {
        checks += 1
        guard condition else { fatalError("CHECK FAILED: \(message)") }
    }
    static func track(_ id: Int, artist: String = "Artist", album: String? = "Album", albumArtist: String? = nil,
                      number: Int? = nil, disc: Int? = nil) -> LocalMusicTrack {
        var track = LocalMusicTrack(id: id, title: "Song \(id)", artist: artist, album: album, durationMS: 125000, fileExtension: "mp3", location: nil)
        track.albumArtist = albumArtist; track.trackNumber = number; track.discNumber = disc
        return track
    }
    static func main() async throws {
        let fixtures = URL(fileURLWithPath: CommandLine.arguments[1])
        let temporary = FileManager.default.temporaryDirectory.appending(path: "MeloX-LibraryChecks-" + UUID().uuidString)
        let manager = FileManager.default
        try manager.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: temporary) }

        let legacy = Data(#"{"id":-100,"title":"Old song","artist":"Artist","album":"Album","durationMS":1000,"fileExtension":"mp3"}"#.utf8)
        let old = try JSONDecoder().decode(LocalMusicTrack.self, from: legacy)
        expect(old.metadataVersion == nil && old.artworkURL == nil && old.location == nil, "old records decode without migration loss")
        let a = track(-1, number: 2), b = track(-2, number: 1)
        expect(a.albumID == b.albumID && a.artistID == b.artistID, "entities have stable shared identities")
        expect(a.song.album?.id == b.song.album?.id && a.song.id != b.song.id, "player preserves track identities")
        expect(LocalMusicCatalog.albums([a,b])[0].tracks.map(\.id) == [-2,-1], "track number beats title")
        let disc2 = track(-3, number: 1, disc: 2)
        expect(LocalMusicCatalog.albums([disc2,a,b])[0].tracks.map(\.id) == [-2,-1,-3], "disc before track")
        expect(LocalMusicCatalog.albums([a,track(-4,artist:"Other")]).count == 2, "same album title by different artists stays separate")
        let compilation = [track(-5,artist:"A",albumArtist:"Various Artists"),track(-6,artist:"B",albumArtist:"Various Artists")]
        expect(LocalMusicCatalog.albums(compilation).count == 1, "compilation groups by album artist")
        expect(LocalMusicCatalog.artists(compilation).count == 2, "performers stay browsable")
        expect(track(-7, artist:"ＡＲＴＩＳＴ").albumID == a.albumID, "case and width normalization")
        expect(LocalMusicCatalog.albums([track(-8,album:nil),track(-9,album:nil)]).count == 2, "untagged managed files aren't invented as one album")
        expect(!LocalMusicLibrary.identifiers.contains(a.albumID), "entity IDs cannot resolve as local audio track IDs")
        var tagged = a; tagged.genre = "Jazz"; tagged.year = 2004
        var filter = LocalMusicFilter(query:"ARTIST 2004 jazz", year:2004,genre:"Jazz")
        expect(filter.matches(tagged), "search terms and structured filters combine")
        filter.year = 2005
        expect(!filter.matches(tagged), "filters narrow results")
        expect(LocalMusicFilter(query:"cafe").matches(track(-10,artist:"Café")), "diacritic search")
        expect(tagged.durationText == "2:05", "duration")

        for ext in ["mp3", "m4a", "flac"] {
            let metadata = try await LocalMusicLibrary.readMetadata(at: fixtures.appending(path:"tagged.\(ext)"), fallbackTitle:"fallback",id:-500,location:nil,artworkDirectory:temporary.appending(path:"artwork-\(ext)"))
            print("Metadata \(ext): \(metadata.title), \(metadata.artist ?? "nil"), \(metadata.albumArtist ?? "nil"), \(metadata.trackNumber ?? 0), \(metadata.discNumber ?? 0), \(metadata.year ?? 0), \(metadata.genre ?? "nil")")
            expect(metadata.title == "Track Two", "\(ext) title")
            expect(metadata.artist == "Solo Artist" && metadata.album == "Shared Album", "\(ext) artist and album")
            expect(metadata.albumArtist == "Various Artists", "\(ext) album artist")
            expect(metadata.trackNumber == 2 && metadata.discNumber == 2, "\(ext) track/disc decoding including binary iTunes values")
            expect(metadata.year == 2004 && metadata.genre == "Jazz", "\(ext) year and genre")
            expect(metadata.artworkURL != nil && manager.fileExists(atPath:metadata.artworkURL!.path), "\(ext) sidecar artwork cached")
        }
        let expectedEmbedded = try LocalMusicArtworkCache.save(Data(contentsOf: fixtures.appending(path:"replacement.jpg")), in:temporary.appending(path:"expected"))
        for ext in ["mp3", "m4a", "flac"] {
            let embedded = try await LocalMusicLibrary.readMetadata(at:fixtures.appending(path:"embedded.\(ext)"), fallbackTitle:"fallback",id:-501,location:nil,artworkDirectory:temporary.appending(path:"embedded-\(ext)"))
            expect(embedded.artworkURL?.lastPathComponent == expectedEmbedded.lastPathComponent, "\(ext) embedded art takes priority over folder art")
        }
        expect(LocalMusicTrack.entityIdentifiers.contains(a.albumID), "entity namespace is explicit")
        expect(!LocalMusicTrack.entityIdentifiers.contains(MusicSourceTrackID(packageID:"test",trackID:"song").songID), "external source IDs stay out of local routes")
        expect(makeArtworkURL(from: "file:///tmp/cover.jpg")?.isFileURL == true, "player preserves file artwork URLs")
        expect(makeArtworkURL(from: "http://example.com/image.jpg")?.scheme == "https", "existing remote artwork behavior retained")
        let stemDirectory = temporary.appending(path:"StemArtwork")
        try manager.createDirectory(at:stemDirectory,withIntermediateDirectories:true)
        try manager.copyItem(at:fixtures.appending(path:"tagged.mp3"),to:stemDirectory.appending(path:"track.mp3"))
        try manager.copyItem(at:fixtures.appending(path:"cover.jpg"),to:stemDirectory.appending(path:"cover.jpg"))
        try manager.copyItem(at:fixtures.appending(path:"replacement.jpg"),to:stemDirectory.appending(path:"track.jpg"))
        let stem = try await LocalMusicLibrary.readMetadata(at:stemDirectory.appending(path:"track.mp3"),fallbackTitle:"track",id:-502,location:nil,artworkDirectory:temporary.appending(path:"stem-cache"))
        expect(stem.artworkURL?.lastPathComponent == expectedEmbedded.lastPathComponent, "same-name artwork beats generic folder artwork")
        let root = temporary.appending(path:"Library")
        let library = LocalMusicLibrary(root:root)
        try await library.importFile(fixtures.appending(path:"tagged.mp3"))
        var imported = try await library.tracks()
        expect(imported.count == 1, "import indexed")
        let importedID = imported[0].id
        expect(imported[0].artworkURL != nil && manager.fileExists(atPath:imported[0].artworkURL!.path), "staged artwork points to final location")
        let source = try await library.source(for: importedID)
        expect(source.url.path.hasPrefix(root.path), "managed copy is used")
        expect(manager.fileExists(atPath:fixtures.appending(path:"tagged.mp3").path), "original preserved")
        let restarted = LocalMusicLibrary(root:root)
        expect(try await restarted.tracks().map(\.id) == [importedID], "SQLite restart identity")
        try await library.setArtwork(fixtures.appending(path:"replacement.jpg"), for:[importedID])
        imported = try await library.tracks()
        let override = imported[0].customArtworkPath
        expect(override != nil && override == imported[0].artworkURL?.path, "manual artwork selected")
        try await library.refresh()
        imported = try await library.tracks()
        expect(imported[0].customArtworkPath == override, "manual artwork survives tag refresh")
        expect((try manager.contentsOfDirectory(atPath:root.appending(path:".backups/\(importedID)").path)).count > 0, "existing records backed up")
        try await library.remove(importedID)
        expect(try await library.tracks().isEmpty, "removed from index")
        expect(!manager.fileExists(atPath: source.url.path), "managed active copy removed")
        let archives = try manager.contentsOfDirectory(at:root.appending(path:".removed"),includingPropertiesForKeys:nil)
        expect(archives.count == 1 && manager.fileExists(atPath:archives[0].appending(path:"audio.mp3").path), "managed copy recoverable")

        let scanned = temporary.appending(path:"Music")
        try manager.createDirectory(at:scanned.appending(path:"Nested"),withIntermediateDirectories:true)
        let scannedAudio = scanned.appending(path:"Nested/first.mp3")
        try manager.copyItem(at:fixtures.appending(path:"tagged.mp3"),to:scannedAudio)
        try manager.copyItem(at:fixtures.appending(path:"cover.jpg"),to:scanned.appending(path:"Nested/Folder.JPG"))
        try await library.scan(scanned)
        let indexed = try await library.tracks()
        expect(indexed.count == 1 && indexed[0].location != nil, "recursive reference scan")
        let scannedID = indexed[0].id
        let scannedSource = try await library.source(for:scannedID)
        expect(scannedSource.url.standardizedFileURL == scannedAudio.standardizedFileURL, "reference playback resolves original")
        expect(indexed[0].artworkURL != nil, "case insensitive folder cover")
        try await library.scan(scanned)
        expect(try await library.tracks().map(\.id) == [scannedID], "rescan is idempotent")
        try await library.setArtwork(fixtures.appending(path:"replacement.jpg"),for:[scannedID])
        let before = try await library.tracks()[0]
        try await library.scan(scanned,refreshMetadata:true)
        let after = try await library.tracks()[0]
        expect(after.id == before.id && after.addedAt == before.addedAt && after.customArtworkPath == before.customArtworkPath, "rescan preserves identity, dates and manual cover")
        let validAudio = try Data(contentsOf:scannedAudio)
        let corrupt = scanned.appending(path:"Nested/broken.mp3")
        try Data("invalid audio".utf8).write(to:corrupt)
        try manager.removeItem(at:scannedAudio)
        do { try await library.scan(scanned); expect(false, "partial unreadable scan should report failure") }
        catch { expect(true, "partial failure surfaced") }
        expect(try await library.tracks().map(\.id) == [scannedID], "partial scan doesn't purge missing tracks")
        expect(try await library.scanIssues().count == 1, "failed file report persists")
        try validAudio.write(to:scannedAudio)
        try manager.removeItem(at:corrupt)
        try await library.remove(scannedID)
        expect(manager.fileExists(atPath:scannedAudio.path), "remove referenced track leaves original audio")
        try await library.scan(scanned)
        let freshID = try await library.tracks()[0].id
        try manager.removeItem(at:scannedAudio)
        try await library.scan(scanned)
        expect(try await library.tracks().isEmpty, "missing files reconciled")
        expect(freshID != scannedID, "removed file can be explicitly re-added")

        // Changes made by an older build are discovered when reopening; the DB is a cache.
        let outsideID = LocalMusicLibrary.identifiers.lowerBound + 100
        let outside = track(outsideID)
        let dir = root.appending(path:String(outsideID))
        try manager.createDirectory(at:dir,withIntermediateDirectories:true)
        try JSONEncoder().encode(outside).write(to:dir.appending(path:"track.json"))
        let reopened = LocalMusicLibrary(root:root)
        expect(try await reopened.tracks().map(\.id) == [outsideID], "record reconciliation on reopen")
        print("Local music library: \(checks) checks passed")
    }
}
