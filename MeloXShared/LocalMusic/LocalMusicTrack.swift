import CryptoKit
import Foundation

/// Stored tags are library metadata; importing never rewrites the user's audio file.
nonisolated struct LocalMusicTrack: Codable, Identifiable, Hashable, Sendable {
    let id: Int
    let title: String
    let artist: String?
    let album: String?
    let durationMS: Int
    let fileExtension: String
    let location: LocalMusicLocation?
    var albumArtist: String? = nil
    var trackNumber: Int? = nil
    var discNumber: Int? = nil
    var year: Int? = nil
    var genre: String? = nil
    var artworkPath: String? = nil
    var customArtworkPath: String? = nil
    var addedAt: Date? = nil
    var metadataVersion: Int? = nil

    static let currentMetadataVersion = 2
    static let entityIdentifiers = (-3 * (1 << 56) + 1)...(-2 * (1 << 56))
    var artistName: String { Self.clean(artist) ?? "未知歌手" }
    var albumName: String { Self.clean(album) ?? "未知专辑" }
    var albumArtistName: String { Self.clean(albumArtist) ?? artistName }
    var artworkURL: URL? { (customArtworkPath ?? artworkPath).map { URL(fileURLWithPath: $0) } }
    var isReferenced: Bool { location != nil }
    var durationText: String { String(format: "%d:%02d", durationMS / 60_000, durationMS / 1_000 % 60) }

    // A missing album is scoped to its source directory, rather than merging every untagged file.
    var albumKey: String {
        let scope: String
        if Self.clean(album) == nil {
            scope = location.map { $0.folderID.uuidString + "/" + ($0.relativePath as NSString).deletingLastPathComponent } ?? String(id)
        } else { scope = "" }
        return Self.key([albumName, albumArtistName, scope])
    }
    var artistKey: String { Self.key([artistName]) }
    var albumID: Int { Self.entityID(albumKey) }
    var artistID: Int { Self.entityID(artistKey) }

    static func clean(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }
    static func normalized(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private static func key(_ parts: [String]) -> String {
        parts.map { let part = normalized($0); return "\(part.utf8.count):\(part)" }.joined()
    }
    static func entityID(_ key: String) -> Int {
        let digest = SHA256.hash(data: Data(key.utf8))
        let value = digest.prefix(7).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        return -2 * (1 << 56) - Int(value)
    }
    static func albumOrder(_ lhs: Self, _ rhs: Self) -> Bool {
        if (lhs.discNumber ?? 1) != (rhs.discNumber ?? 1) { return (lhs.discNumber ?? 1) < (rhs.discNumber ?? 1) }
        if (lhs.trackNumber ?? Int.max) != (rhs.trackNumber ?? Int.max) { return (lhs.trackNumber ?? Int.max) < (rhs.trackNumber ?? Int.max) }
        let comparison = lhs.title.localizedStandardCompare(rhs.title)
        return comparison == .orderedSame ? lhs.id < rhs.id : comparison == .orderedAscending
    }
}

nonisolated struct LocalMusicAlbum: Identifiable, Sendable {
    let id: Int
    let title: String
    let artist: String
    let tracks: [LocalMusicTrack]
    var artworkURL: URL? { tracks.compactMap(\.artworkURL).first }
    var year: Int? { tracks.compactMap(\.year).min() }
    var addedAt: Date { tracks.compactMap(\.addedAt).max() ?? .distantPast }
}

nonisolated struct LocalMusicArtist: Identifiable, Sendable {
    let id: Int
    let name: String
    let tracks: [LocalMusicTrack]
    var albums: [LocalMusicAlbum] { LocalMusicCatalog.albums(tracks) }
}

nonisolated enum LocalMusicSort: String, CaseIterable {
    case title = "名称", artist = "歌手", year = "年份", added = "最近添加"
}

nonisolated struct LocalMusicFilter: Equatable {
    var query = ""
    var artistID: Int? = nil
    var year: Int? = nil
    var genre: String? = nil
    var referenced: Bool? = nil

    var isActive: Bool { !query.isEmpty || artistID != nil || year != nil || genre != nil || referenced != nil }
    func matches(_ track: LocalMusicTrack) -> Bool {
        if let artistID, artistID != track.artistID { return false }
        if let year, year != track.year { return false }
        if let genre, LocalMusicTrack.normalized(genre) != LocalMusicTrack.normalized(track.genre ?? "") { return false }
        if let referenced, referenced != track.isReferenced { return false }
        let text = LocalMusicTrack.normalized([track.title, track.artistName, track.albumName, track.albumArtistName, track.genre ?? "", track.year.map(String.init) ?? ""].joined(separator: " "))
        return LocalMusicTrack.normalized(query).split(whereSeparator: \.isWhitespace).allSatisfy { text.contains($0) }
    }
}

nonisolated enum LocalMusicCatalog {
    static func albums(_ tracks: [LocalMusicTrack], sort: LocalMusicSort = .title) -> [LocalMusicAlbum] {
        Dictionary(grouping: tracks, by: \.albumKey).values.map { tracks in
            let ordered = tracks.sorted(by: LocalMusicTrack.albumOrder)
            let first = ordered[0]
            return LocalMusicAlbum(id: first.albumID, title: first.albumName, artist: first.albumArtistName, tracks: ordered)
        }.sorted { lhs, rhs in
            switch sort {
            case .artist:
                if lhs.artist != rhs.artist { return lhs.artist.localizedStandardCompare(rhs.artist) == .orderedAscending }
            case .year:
                if lhs.year != rhs.year { return (lhs.year ?? 0) > (rhs.year ?? 0) }
            case .added:
                if lhs.addedAt != rhs.addedAt { return lhs.addedAt > rhs.addedAt }
            case .title: break
            }
            let order = lhs.title.localizedStandardCompare(rhs.title)
            return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
        }
    }
    static func artists(_ tracks: [LocalMusicTrack]) -> [LocalMusicArtist] {
        Dictionary(grouping: tracks, by: \.artistKey).values.map { tracks in
            let ordered = albums(tracks, sort: .year).flatMap(\.tracks)
            return LocalMusicArtist(id: ordered[0].artistID, name: ordered[0].artistName, tracks: ordered)
        }.sorted {
            let comparison = $0.name.localizedStandardCompare($1.name)
            return comparison == .orderedSame ? $0.id < $1.id : comparison == .orderedAscending
        }
    }
    static func tracks(_ tracks: [LocalMusicTrack], filter: LocalMusicFilter, sort: LocalMusicSort) -> [LocalMusicTrack] {
        tracks.filter(filter.matches).sorted { lhs, rhs in
            switch sort {
            case .artist:
                if lhs.artistName != rhs.artistName { return lhs.artistName.localizedStandardCompare(rhs.artistName) == .orderedAscending }
            case .year:
                if lhs.year != rhs.year { return (lhs.year ?? 0) > (rhs.year ?? 0) }
            case .added:
                if lhs.addedAt != rhs.addedAt { return (lhs.addedAt ?? .distantPast) > (rhs.addedAt ?? .distantPast) }
            case .title: break
            }
            return lhs.title == rhs.title ? lhs.id < rhs.id : lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }
    }
}
