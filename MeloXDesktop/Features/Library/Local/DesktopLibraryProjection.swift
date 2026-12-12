import Foundation
import SwiftUI

nonisolated enum DesktopLibraryColumn: String, CaseIterable, Sendable {
        case track, title, artist, album, duration, genre, quality, rating, plays
        var label: String {
            switch self {
            case .track: "曲序"
            case .title: "标题"
            case .artist: "艺术家"
            case .album: "专辑"
            case .duration: "时间"
            case .genre: "流派"
            case .quality: "格式/码率"
            case .rating: "评分"
            case .plays: "播放次数"
            }
        }
        var width: CGFloat {
            switch self {
            case .track: 64
            case .title: 250
            case .artist: 145
            case .album: 180
            case .duration: 65
            case .genre: 110
            case .quality: 150
            case .rating: 100
            case .plays: 80
            }
        }
    }

nonisolated struct DesktopLibraryProjection: Sendable {
    struct Key: Equatable, Sendable {
        var revision: Int
        var now: Date
        var source: String
        var mode: String
        var query: String
        var columns: LocalLibraryColumnSelection
        var albumID: Int?
        var artistID: Int?
        var sorting: DesktopLibraryColumn
        var ascending: Bool
        var artistsAscending: Bool
        var albumsAscending: Bool
        var playlistOrder: Bool
        var songsOnly = false
        var showBrowser = true
    }
    struct RowReference: Identifiable, Sendable {
        let id: UUID
        let index: Int
    }
    var rows: [LocalTrack] = []
    var songListRows: [RowReference] = []
    func song(at reference: RowReference) -> LocalTrack? {
        guard rows.indices.contains(reference.index), rows[reference.index].id == reference.id else { return nil }
        return rows[reference.index]
    }
    var artists: [LocalMusicArtist] = []
    var albums: [LocalMusicAlbum] = []
    var decades: [LocalLibraryFacet] = []
    var albumArtists: [LocalLibraryFacet] = []
    var albumFacets: [LocalLibraryFacet] = []
    var columns = LocalLibraryColumnSelection()
    private var rowIndexByPlaybackID: [Int: Int] = [:]
    var artistIndex: [LocalLibraryAlphabetIndex.Item] = []
    var albumIndex: [LocalLibraryAlphabetIndex.Item] = []
    var songIndex: [LocalLibraryAlphabetIndex.Item] = []

    func track(playbackID: Int) -> LocalTrack? {
        rowIndexByPlaybackID[playbackID].map { rows[$0] }
    }

    static func make(snapshot: LocalLibraryState, key: Key) -> Self {
        var result = Self()
        let playlistID = key.source.split(separator: ":").last.flatMap { UUID(uuidString: String($0)) }
        let manual = key.source.hasPrefix("manual:") ? snapshot.userContent.playlists.first { $0.id == playlistID } : nil
        let smart = key.source.hasPrefix("smart:") ? snapshot.smartPlaylists.first { $0.id == playlistID } : nil
        var values = snapshot.tracks
        if let manual {
            let indices = Dictionary(values.indices.lazy.map { (snapshot.tracks[$0].id, $0) }, uniquingKeysWith: { first, _ in first })
            values = manual.trackIDs.compactMap { id in indices[id].map { snapshot.tracks[$0] } }
        } else if let smart { values = values.filter { smart.matches($0, now: key.now, rating: snapshot.rating(for: $0)) } }
        if key.source == "favorites" {
            values = values.filter {
                let favorite: LocalLibraryFavorite
                switch key.mode {
                case "歌手": favorite = .init(kind: .artist, key: $0.displayTrack.artistKey)
                case "专辑": favorite = .init(kind: .album, key: $0.displayTrack.albumKey)
                default: favorite = .init(kind: .song, key: $0.id.uuidString)
                }
                return snapshot.userContent.favorites.contains(favorite)
            }
        }
        result.columns = LocalLibraryBrowse.reconcile(key.columns, in: values)
        let searched = LocalLibraryBrowse.search(values, query: key.query)
        let decades = LocalLibraryBrowse.filter(searched, selections: result.columns.decades, field: .decade)
        let artists = LocalLibraryBrowse.filter(decades, selections: result.columns.artists, field: .albumArtist)
        if key.showBrowser {
            result.decades = LocalLibraryBrowse.facets(searched, field: .decade)
            result.albumArtists = LocalLibraryBrowse.facets(decades, field: .albumArtist)
            result.albumFacets = LocalLibraryBrowse.facets(artists, field: .album)
        }
        let positions = Dictionary((manual?.trackIDs ?? []).enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { a, _ in a })
        let filtered = LocalLibraryBrowse.filter(artists, selections: result.columns.albums, field: .album)
        if key.albumID == nil && key.artistID == nil {
            result.rows = filtered
        } else {
            result.rows = filtered.filter {
                (key.albumID == nil || $0.displayTrack.albumID == key.albumID) && (key.artistID == nil || $0.displayTrack.artistID == key.artistID)
            }
        }
        result.rows.sort { a, b in
            if manual != nil, key.playlistOrder, key.albumID == nil {
                return key.ascending ? (positions[a.id] ?? 0) < (positions[b.id] ?? 0) : (positions[a.id] ?? 0) > (positions[b.id] ?? 0)
            }
            let order: ComparisonResult
            if key.sorting == .rating {
                let first = snapshot.rating(for: a), second = snapshot.rating(for: b)
                order = first == second ? .orderedSame : first < second ? .orderedAscending : .orderedDescending
            } else { order = compare(a, b, sorting: key.sorting) }
            return order == .orderedSame ? a.playbackID < b.playbackID : (key.ascending ? order == .orderedAscending : order == .orderedDescending)
        }
        if key.songsOnly {
            result.songListRows = result.rows.indices.map { RowReference(id: result.rows[$0].id, index: $0) }
        }
        result.songIndex = result.rows.map { .init(id: "track:\($0.id)", title: $0.title) }
        guard !key.songsOnly else { return result }
        let display = result.rows.map(\.displayTrack)
        let albumValues = LocalMusicCatalog.albums(display), artistValues = LocalMusicCatalog.artists(display)
        result.albums = key.albumsAscending ? albumValues : Array(albumValues.reversed())
        result.artists = key.artistsAscending ? artistValues : Array(artistValues.reversed())
        result.rowIndexByPlaybackID = Dictionary(result.rows.indices.lazy.map { (Int(result.rows[$0].playbackID), $0) }, uniquingKeysWith: { first, _ in first })
        result.artistIndex = result.artists.map { .init(id: "artist:\($0.id)", title: $0.name) }
        result.albumIndex = result.albums.map { .init(id: "album:\($0.id)", title: $0.title) }

        return result
    }
    static func cell(_ track: LocalTrack, column: DesktopLibraryColumn) -> String {
        switch column {
        case .track: return track.trackNumber.map { "\(track.discNumber ?? 1)-\($0)" } ?? "—"
        case .title: return track.title
        case .artist: return track.artist ?? "未知艺术家"
        case .album: return track.album ?? "未知专辑"
        case .duration: return track.displayTrack.durationText
        case .genre: return track.genre ?? "—"
        case .quality:
            let bitrate = track.bitrate.flatMap { $0 > 0 ? String(format: "%.0f kbps", Double($0) / 1_000) : nil }
            return track.format + " · " + (bitrate ?? "—")
        case .rating: return track.rating == 0 ? "—" : String(repeating: "★", count: track.rating)
        case .plays: return String(track.playCount)
        }
    }
    static func compare(_ a: LocalTrack, _ b: LocalTrack, sorting: DesktopLibraryColumn) -> ComparisonResult {
        func numeric(_ a: Double, _ b: Double) -> ComparisonResult { a == b ? .orderedSame : a < b ? .orderedAscending : .orderedDescending }
        switch sorting {
        case .track:
            if (a.discNumber ?? 1) != (b.discNumber ?? 1) { return numeric(Double(a.discNumber ?? 1), Double(b.discNumber ?? 1)) }
            return numeric(Double(a.trackNumber ?? Int.max), Double(b.trackNumber ?? Int.max))
        case .duration: return numeric(a.duration, b.duration)
        case .rating: return numeric(Double(a.rating), Double(b.rating))
        case .plays: return numeric(Double(a.playCount), Double(b.playCount))
        default: return cell(a, column: sorting).localizedStandardCompare(cell(b, column: sorting))
        }
    }
}
