import Foundation

@main struct DesktopProjectionChecks {
    static func main() {
        let folderID = UUID(), root = URL(fileURLWithPath: "/tmp/MeloX-Projection-ReadOnly")
        var snapshot = LocalLibraryState()
        snapshot.folders = [.init(id: folderID, fileURL: root, kind: .managed)]
        snapshot.tracks = (0..<1974).map { i in
            LocalTrack(id: UUID(), playbackID: LocalLibraryStore.playbackIDs.lowerBound + Int64(i), folderID: folderID,
                       relativePath: "\(i).flac", fileURL: root.appending(path: "\(i).flac"),
                       fingerprint: .init(size: 100, modifiedAt: .distantPast),
                       metadata: .init(title: "Song \(i)", artist: "Artist \(i % 100)", album: "Album \(i / 10)", year: 2000,
                                       duration: 180, format: "FLAC", containerFormat: "FLAC", isPlayable: true), dateAdded: .distantPast)
        }
        var key = DesktopLibraryProjection.Key(revision: 1, now: Date(), source: "all", mode: "歌手", query: "",
                    columns: .init(decades: ["decade:2000"]), sorting: .title, ascending: true,
                    artistsAscending: true, albumsAscending: true, playlistOrder: true)
        let start = Date()
        let full = DesktopLibraryProjection.make(snapshot: snapshot, key: key)
        precondition(full.rows.count == 1974 && full.artists.count == 100)
        precondition(full.rows[0].title == "Song 0" && full.rows[2].title == "Song 2")
        precondition(full.rows.allSatisfy { full.track(playbackID: Int($0.playbackID))?.id == $0.id })
        precondition(full.songIndex.map(\.title) == full.rows.map(\.title))
        precondition(full.albumIndex.map(\.title) == full.albums.map(\.title))
        precondition(full.artistIndex.map(\.title) == full.artists.map(\.name))
        print("Projection: 1974 tracks in \(Date().timeIntervalSince(start)) s off-main; \(full.albums.count) albums")
        key.query = "nothing-matches"
        let empty = DesktopLibraryProjection.make(snapshot: snapshot, key: key)
        precondition(empty.rows.isEmpty && empty.columns == key.columns, "Search must preserve facet intent")
        key.query = ""
        let restored = DesktopLibraryProjection.make(snapshot: snapshot, key: key)
        precondition(restored.rows.count == full.rows.count && restored.columns == key.columns)
        key.artistID = restored.artists[0].id
        let detail = DesktopLibraryProjection.make(snapshot: snapshot, key: key)
        precondition(!detail.rows.isEmpty && detail.rows.allSatisfy { $0.displayTrack.artistID == key.artistID })
        precondition(detail.rows.allSatisfy { detail.track(playbackID: Int($0.playbackID))?.id == $0.id })
        precondition(detail.albums.flatMap(\.tracks).allSatisfy { detail.track(playbackID: $0.id) != nil })
        key.artistID = nil; key.ascending = false
        let descending = DesktopLibraryProjection.make(snapshot: snapshot, key: key)
        precondition(descending.rows.map(\.id) == full.rows.reversed().map(\.id))
        key.columns.artists = [LocalLibraryBrowse.key(snapshot.tracks[0], facet: .albumArtist)]
        let filtered = DesktopLibraryProjection.make(snapshot: snapshot, key: key)
        key.showBrowser = false
        let hidden = DesktopLibraryProjection.make(snapshot: snapshot, key: key)
        precondition(hidden.decades.isEmpty && hidden.albumArtists.isEmpty && hidden.albumFacets.isEmpty)
        precondition(!filtered.decades.isEmpty && !filtered.albumArtists.isEmpty && !filtered.albumFacets.isEmpty)
        precondition(hidden.columns == filtered.columns && hidden.rows.map(\.id) == filtered.rows.map(\.id))
        precondition(!hidden.rows.isEmpty && hidden.rows.count < full.rows.count)
        key.columns.artists = []
        let ids = Array(snapshot.tracks.prefix(3).map(\.id).reversed())
        let playlist = LocalPlaylist(name: "Ordered", trackIDs: ids)
        snapshot.userContent.playlists = [playlist]
        key.source = "manual:\(playlist.id)"; key.ascending = true
        let manual = DesktopLibraryProjection.make(snapshot: snapshot, key: key)
        precondition(manual.rows.map(\.id) == ids)
        print("Projection: search/facets, drill-down, natural sorting and manual playlist order passed")
    }
}
