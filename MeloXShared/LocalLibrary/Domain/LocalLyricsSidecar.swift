import Foundation

/// Filename matches only: never choose an arbitrary lyric by a partial song title.
nonisolated enum LocalLyricsSidecar {
    private static let formats = ["lrc", "ttml", "txt"]

    static func directCandidates(for audio: URL, album: String?) -> [URL] {
        let directory = audio.deletingLastPathComponent()
        return stems(for: audio, album: album).flatMap { stem in
            formats.map { directory.appendingPathComponent(stem).appendingPathExtension($0) }
        }
    }

    /// Fallback for case-sensitive volumes and Unicode/width differences.
    /// Keep exact-stem files ahead of album-suffixed files, then LRC/TTML/text.
    static func matchingFiles(for audio: URL, album: String?, in files: [URL]) -> [URL] {
        var result: [URL] = []
        for stem in stems(for: audio, album: album) {
            for format in formats {
                let expected = stem + "." + format
                let matches = files.filter { normalized($0.lastPathComponent) == normalized(expected) }
                if let exact = matches.first(where: { $0.lastPathComponent == expected }) {
                    result.append(exact)
                } else if matches.count == 1, let only = matches.first {
                    result.append(only)
                }
                // Ambiguous normalized names are not safe to select by directory order.
            }
        }
        return result
    }

    private static func stems(for audio: URL, album: String?) -> [String] {
        let stem = audio.deletingPathExtension().lastPathComponent
        guard let album = album?.trimmingCharacters(in: .whitespacesAndNewlines), !album.isEmpty,
              !album.contains("/"), !album.contains("\0") else { return [stem] }
        return [stem, stem + " - " + album]
    }

    private static func normalized(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping.folding(options: [.caseInsensitive, .widthInsensitive],
                                                           locale: Locale(identifier: "en_US_POSIX"))
    }
}
