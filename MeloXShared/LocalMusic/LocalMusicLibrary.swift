import AVFoundation
import Foundation

extension LocalMusicTrack {
    var song: Song {
        Song(id: id, name: title,
             artists: artist.map { [Artist(id: artistID, name: $0)] } ?? [],
             album: album.map { Album(id: albumID, name: $0, picURL: artworkURL?.absoluteString) },
             durationMS: durationMS, trackNumber: trackNumber, disc: discNumber.map(String.init))
    }
}

actor LocalMusicLibrary {
    static let shared = LocalMusicLibrary()
    // Reserve a separate identity range for app-managed files in persisted queues.
    nonisolated static let identifiers = Int.min / 2 ..< Int.min / 4
    let root: URL
    var scanInProgress = false
    private var cachedIndex: LocalMusicIndex?

    init(root: URL? = nil) {
        #if os(macOS) && canImport(TagLibSwift)
        self.root = root ?? LocalLibraryRuntime.shared.legacyRoot
        #else
        self.root = root ?? URL.applicationSupportDirectory.appending(path: "LocalMusic")
        #endif
    }

    var folders: LocalMusicFolders {
        LocalMusicFolders(directory: root.appending(path: ".folders"))
    }

    func tracks() throws -> [LocalMusicTrack] {
        if cachedIndex == nil {
            let index = try LocalMusicIndex(directory: root)
            try index.synchronize(root: root)
            cachedIndex = index
        }
        return try cachedIndex!.tracks()
    }

    func importFile(_ url: URL) async throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let manager = FileManager.default
        let staging = root.appending(path: ".import-" + UUID().uuidString)
        try manager.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: staging) }
        let ext = url.pathExtension.lowercased()
        let audio = staging.appending(path: "audio").appendingPathExtension(ext)
        try manager.copyItem(at: url, to: audio)
        let id = newID()
        var track = try await Self.readMetadata(
            at: audio, fallbackTitle: url.deletingPathExtension().lastPathComponent,
            id: id, location: nil, artworkDirectory: staging,
            sidecarDirectory: url.deletingLastPathComponent()
        )
        if let artwork = track.artworkPath {
            track.artworkPath = folder(id).appending(path: URL(fileURLWithPath: artwork).lastPathComponent).path
        }
        try save(track, in: staging)
        try manager.moveItem(at: staging, to: folder(track.id))
        cachedIndex = nil
    }

    func save(_ track: LocalMusicTrack, in directory: URL) throws {
        let data = try JSONEncoder().encode(track)
        let record = directory.appending(path: "track.json")
        if let previous = try? Data(contentsOf: record), previous != data {
            let backup = root.appending(path: ".backups/\(track.id)")
            try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: true)
            try previous.write(to: backup.appending(path: UUID().uuidString + ".json"), options: .atomic)
        }
        try data.write(to: record, options: .atomic)
        if directory.standardizedFileURL == folder(track.id).standardizedFileURL {
            do {
                let date = try record.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                try cachedIndex?.save(track, modified: date?.timeIntervalSince1970 ?? 0)
            } catch { cachedIndex = nil; throw error }
        }
    }

    /// Move managed copies and their metadata to a recoverable archive; referenced originals are untouched.
    func remove(_ id: Int) throws {
        let archive = root.appending(path: ".removed")
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: folder(id), to: archive.appending(path: "\(id)-\(UUID().uuidString)"))
        do { try cachedIndex?.remove(id) }
        catch { cachedIndex = nil; throw error }
    }

    func newID() -> Int {
        var id = Int.random(in: Self.identifiers)
        while FileManager.default.fileExists(atPath: folder(id).path) { id = Int.random(in: Self.identifiers) }
        return id
    }

    func setArtwork(_ url: URL, for ids: Set<Int>) throws {
        guard !scanInProgress else { throw CocoaError(.fileLocking) }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        let artwork = try LocalMusicArtworkCache.save(data, in: root.appending(path: ".artwork"))
        for var track in try tracks() where ids.contains(track.id) {
            track.customArtworkPath = artwork.path
            try save(track, in: folder(track.id))
        }
    }

    func refresh() async throws {
        var firstError: Error?
        let roots = try folders.urls()
        for url in roots.values {
            do { try await scan(url, refreshMetadata: true) }
            catch { if firstError == nil { firstError = error } }
        }
        for existing in try tracks() where existing.location == nil {
            do {
                let audio = folder(existing.id).appending(path: "audio").appendingPathExtension(existing.fileExtension)
                var updated = try await Self.readMetadata(at: audio, fallbackTitle: existing.title, id: existing.id,
                    location: nil, artworkDirectory: folder(existing.id))
                updated.addedAt = existing.addedAt ?? .distantPast
                updated.customArtworkPath = existing.customArtworkPath
                try save(updated, in: folder(existing.id))
            } catch { if firstError == nil { firstError = error } }
        }
        if let firstError { throw firstError }
    }

    func source(for id: Int) async throws -> PlaybackSource {
        #if os(macOS) && canImport(TagLibSwift)
        if let source = try await LocalLibraryRuntime.shared.source(id) { return source }
        #endif
        let directory = folder(id)
        let track = try readTrack(in: directory)
        let ext = track.fileExtension
        if let location = track.location {
            let access = LocalMusicFolderAccess(try folders.resolve(location.folderID))
            return PlaybackSource(url: access.url.appending(path: location.relativePath),
                                  bitrate: nil, format: ext, folderAccess: access)
        }
        let url = directory.appending(path: "audio").appendingPathExtension(ext)
        return PlaybackSource(url: url, bitrate: nil, format: ext)
    }

    private func readTrack(in directory: URL) throws -> LocalMusicTrack {
        try JSONDecoder().decode(LocalMusicTrack.self, from: Data(contentsOf: directory.appending(path: "track.json")))
    }

    func folder(_ id: Int) -> URL {
        root.appending(path: String(id))
    }
}
