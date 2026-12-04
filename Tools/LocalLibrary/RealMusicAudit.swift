// Read-only scan of an explicitly selected real music directory into an isolated library.
import AVFoundation
import Foundation

@main struct RealMusicAudit {
    static func main() async throws {
        let source = URL(fileURLWithPath: CommandLine.arguments[1])
        let destination = URL(fileURLWithPath: CommandLine.arguments[2])
        let started = Date()
        let library = LocalMusicLibrary(root:destination)
        var scanError: String?
        do {
            try await library.scan(source) { count, name in
                if count == 1 || count % 100 == 0 { print("Scanned \(count): \(name)"); fflush(stdout) }
            }
        } catch { scanError = error.localizedDescription; print("Scan report: \(error.localizedDescription)") }
        let tracks = try await library.tracks()
        let albums = LocalMusicCatalog.albums(tracks)
        let artists = LocalMusicCatalog.artists(tracks)
        var output: [String:Any] = [
            "source":source.path,"library":destination.path,"seconds":Date().timeIntervalSince(started),
            "trackCount":tracks.count,"albumCount":albums.count,"artistCount":artists.count,
            "withArtwork":tracks.filter { $0.artworkURL != nil }.count,
            "withTrackNumber":tracks.filter { $0.trackNumber != nil }.count,
            "withYear":tracks.filter { $0.year != nil }.count,
            "withGenre":tracks.filter { $0.genre != nil }.count,
            "unknownArtist":tracks.filter { LocalMusicTrack.clean($0.artist) == nil }.count,
            "unknownAlbum":tracks.filter { LocalMusicTrack.clean($0.album) == nil }.count,
            "formatCounts":Dictionary(grouping:tracks,by: \.fileExtension).mapValues(\.count),
            "albums":albums.map { ["name":$0.title,"artist":$0.artist,"count":$0.tracks.count,"year":$0.year as Any,"artwork":$0.artworkURL?.path as Any] }
        ]
        if let scanError { output["scanError"] = scanError }
        output["issues"] = try await library.scanIssues().map { ["path": $0.path, "message": $0.message] }
        let encoder = JSONEncoder();encoder.outputFormatting = [.prettyPrinted,.sortedKeys]
        try encoder.encode(tracks).write(to:destination.deletingLastPathComponent().appending(path:"tracks.json"))
        // Optional values are expressed explicitly to keep the audit valid JSON.
        output["albums"] = albums.map { ["name":$0.title,"artist":$0.artist,"count":$0.tracks.count,"year":$0.year.map { $0 as Any } ?? NSNull(),"artwork":$0.artworkURL?.path as Any? ?? NSNull()] as [String:Any] }
        try JSONSerialization.data(withJSONObject:output,options:[.prettyPrinted,.sortedKeys]).write(to:destination.deletingLastPathComponent().appending(path:"audit.json"))
        print("REAL LIBRARY: \(tracks.count) tracks / \(albums.count) albums / \(artists.count) artists / \(tracks.filter { $0.artworkURL != nil }.count) covers / \(Int(Date().timeIntervalSince(started)))s")
    }
}
