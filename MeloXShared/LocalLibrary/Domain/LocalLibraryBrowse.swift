import Foundation

nonisolated struct LocalLibraryFacet: Identifiable, Equatable, Sendable {
    var id: String
    var label: String
    var count: Int
}
nonisolated struct LocalLibraryColumnSelection: Equatable, Sendable {
    var decades = Set<String>()
    var artists = Set<String>()
    var albums = Set<String>()
}
nonisolated enum LocalLibraryBrowse {
    enum Facet: Equatable, Sendable { case decade, genre, albumArtist, album }
    static func normalized(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private static func value(_ text: String?) -> String? {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }
    private static func decade(_ track: LocalTrack) -> Int? {
        guard let year = track.year, (1000...9999).contains(year) else { return nil }
        return year / 10 * 10
    }
    static func key(_ track: LocalTrack, facet: Facet) -> String {
        switch facet {
        case .decade: return decade(track).map { "decade:\($0)" } ?? "unknown:decade"
        case .genre: return value(track.genre).map { "v:" + normalized($0) } ?? "unknown:genre"
        case .albumArtist: return (value(track.albumArtist) ?? value(track.artist)).map { "v:" + normalized($0) } ?? "unknown:artist"
        case .album:
            let artist = key(track, facet: .albumArtist)
            let album = value(track.album).map(normalized) ?? "unknown:" + track.folderID.uuidString + "/" + (track.relativePath as NSString).deletingLastPathComponent
            return "\(artist.utf8.count):\(artist)\(album.utf8.count):\(album)"
        }
    }
    static func facets(_ tracks: [LocalTrack], field: Facet) -> [LocalLibraryFacet] {
        var groups: [String: (representative: Int, count: Int)] = [:]
        for index in tracks.indices {
            let id = key(tracks[index], facet: field)
            var group = groups[id] ?? (representative: index, count: 0)
            group.count += 1
            if tracks[index].playbackID < tracks[group.representative].playbackID { group.representative = index }
            groups[id] = group
        }
        return groups.map { id, group in
            let track = tracks[group.representative]
            let label: String
            switch field {
            case .decade: label = decade(track).map { "\($0)年代" } ?? "未知年代"
            case .genre: label = value(track.genre) ?? "未知流派"
            case .albumArtist: label = (value(track.albumArtist) ?? value(track.artist)) ?? "未知专辑艺术家"
            case .album: label = (value(track.album) ?? "未知专辑") + " · " + ((value(track.albumArtist) ?? value(track.artist)) ?? "未知艺人")
            }
            return LocalLibraryFacet(id: id, label: label, count: group.count)
        }.sorted {
            if field == .decade {
                if $0.id == "unknown:decade" { return false }
                if $1.id == "unknown:decade" { return true }
            }
            return $0.label.localizedStandardCompare($1.label) == .orderedAscending
        }
    }
    static func search(_ tracks: [LocalTrack], query: String) -> [LocalTrack] {
        let words = normalized(query).split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return tracks }
        return tracks.filter { track in
            let text = normalized([track.title, track.artist ?? "", track.albumArtist ?? "", track.album ?? "", track.genre ?? "", track.format, track.year.map(String.init) ?? ""].joined(separator: " "))
            return words.allSatisfy { text.contains($0) }
        }
    }
    static func filter(_ tracks: [LocalTrack], selections: Set<String>, field: Facet) -> [LocalTrack] {
        selections.isEmpty ? tracks : tracks.filter { selections.contains(key($0, facet: field)) }
    }
    static func filter(_ tracks: [LocalTrack], selection: LocalLibraryColumnSelection) -> [LocalTrack] {
        filter(filter(filter(tracks, selections: selection.decades, field: .decade), selections: selection.artists, field: .albumArtist), selections: selection.albums, field: .album)
    }
    static func reconcile(_ selection: LocalLibraryColumnSelection, in tracks: [LocalTrack]) -> LocalLibraryColumnSelection {
        func present(_ selected: Set<String>, in rows: [LocalTrack], field: Facet) -> Set<String> {
            guard !selected.isEmpty else { return selected }
            var found = Set<String>()
            for track in rows {
                let id = key(track, facet: field)
                if selected.contains(id) { found.insert(id) }
                if found.count == selected.count { break }
            }
            return found
        }
        var result = selection
        result.decades = present(selection.decades, in: tracks, field: .decade)
        guard !selection.artists.isEmpty || !selection.albums.isEmpty else { return result }
        let decades = filter(tracks, selections: result.decades, field: .decade)
        result.artists = present(selection.artists, in: decades, field: .albumArtist)
        guard !selection.albums.isEmpty else { return result }
        let artists = filter(decades, selections: result.artists, field: .albumArtist)
        result.albums = present(selection.albums, in: artists, field: .album)
        return result
    }
}
