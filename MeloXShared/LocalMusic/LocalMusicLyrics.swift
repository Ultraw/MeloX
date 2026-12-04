import AVFoundation
import Foundation

extension LocalMusicLibrary {
    func importLyrics(_ url: URL, for id: Int) async throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let document = try LocalLyricsDocument(contentsOf: url)
        _ = try await document.resolve()
        let destination = importedLyricsURL(id, forWriting: true)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(document).write(to: destination, options: .atomic)
    }

    func localLyrics(for id: Int, album: String? = nil) async throws -> ResolvedLyrics? {
        if let data = try? Data(contentsOf: importedLyricsURL(id)) {
            let document = try JSONDecoder().decode(LocalLyricsDocument.self, from: data)
            return try await document.resolve()
        }
        let audio = try await source(for: id)
        defer { withExtendedLifetime(audio) {} }
        #if os(macOS) && canImport(TagLibSwift)
        let track = try await LocalLibraryRuntime.shared.track(id)
        let album = album ?? track?.album
        #endif
        if audio.folderAccess != nil {
            // Direct lookups cover both same-stem and "Artist - Title - Album" lyrics
            // without enumerating a large directory on every track change.
            let direct = LocalLyricsSidecar.directCandidates(for: audio.url, album: album)
            for url in direct {
                try Task.checkCancellation()
                if let document = try? LocalLyricsDocument(contentsOf: url),
                   let lyrics = try? await document.resolve() { return lyrics }
            }
            let files = (try? FileManager.default.contentsOfDirectory(at: audio.url.deletingLastPathComponent(),
                includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
            let attempted = Set(direct.map(\.path))
            for url in LocalLyricsSidecar.matchingFiles(for: audio.url, album: album, in: files)
                where !attempted.contains(url.path) {
                try Task.checkCancellation()
                if let document = try? LocalLyricsDocument(contentsOf: url),
                   let lyrics = try? await document.resolve() { return lyrics }
            }
        }
        #if os(macOS) && canImport(TagLibSwift)
        if let embedded = track?.metadata.embeddedLyrics,
           let resolved = try? await LocalLyricsDocument(embedded: embedded).resolve() { return resolved }
        #endif
        if let embedded = try await AVURLAsset(url: audio.url).load(.lyrics) {
            return try await LocalLyricsDocument(embedded: embedded).resolve()
        }
        return nil
    }

    private func importedLyricsURL(_ id: Int, forWriting: Bool = false) -> URL {
        #if os(macOS) && canImport(TagLibSwift)
        let current = root.appending(path: ".lyrics-overrides/\(id).json")
        if forWriting || FileManager.default.fileExists(atPath: current.path) { return current }
        #endif
        return folder(id).appending(path: "lyrics.json")
    }
}
