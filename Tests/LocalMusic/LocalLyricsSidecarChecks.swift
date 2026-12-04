import CryptoKit
import Foundation

/// Real audio/LRC copies exercise the production local-lyrics entry point and parsers.
@main
struct LocalLyricsSidecarChecks {
    static func main() async throws {
        let audio = URL(fileURLWithPath: CommandLine.arguments[1])
        let lyric = URL(fileURLWithPath: CommandLine.arguments[2])
        let audioDigest = SHA256.hash(data: try Data(contentsOf: audio))
        let lyricDigest = SHA256.hash(data: try Data(contentsOf: lyric))
        let root = FileManager.default.temporaryDirectory.appending(path: "MeloX-LyricCheck-" + UUID().uuidString)
        let music = root.appending(path: "Music")
        try FileManager.default.createDirectory(at: music, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let copiedAudio = music.appendingPathComponent(audio.lastPathComponent)
        try FileManager.default.copyItem(at: audio, to: copiedAudio)
        try FileManager.default.copyItem(at: lyric, to: music.appendingPathComponent(lyric.lastPathComponent))
        let library = LocalMusicLibrary(root: root.appending(path: "Library"))
        try await library.scan(music)
        let track = try await library.tracks().first!
        guard let resolved = try await library.localLyrics(for: track.id, album: track.album),
              resolved.source == .local, resolved.quality == .localSynchronized, resolved.lines.count > 20 else {
            fatalError("Real album-suffixed sidecar was not loaded as synchronized local lyrics")
        }
        precondition(Set(resolved.lines.map(\.id)).count == resolved.lines.count, "Animation identities must be unique")
        let duplicate = try await LocalLyricsDocument(embedded:
            "[00:01.00]Original\n[00:01.00]Original\n[00:01.00]Translation\n[00:02.00]Original").resolve()
        precondition(duplicate.lines.map(\.text) == ["Original", "Translation", "Original"],
                     "Remove identical timestamp/text pairs, preserve bilingual ties and later repetitions")
        let exact = copiedAudio.deletingPathExtension().appendingPathExtension("lrc")
        try Data("[00:01.00]Exact sidecar".utf8).write(to: exact)
        let preferred = try await library.localLyrics(for: track.id, album: track.album)
        precondition(preferred?.lines.first?.text == "Exact sidecar", "Same-stem lyrics must take priority")
        let imported = root.appending(path: "override.lrc")
        try Data("[00:02.00]Imported override".utf8).write(to: imported)
        try await library.importLyrics(imported, for: track.id)
        let overridden = try await library.localLyrics(for: track.id, album: track.album)
        precondition(overridden?.lines.first?.text == "Imported override", "Explicit imports must keep priority")
        let finalAudioDigest = SHA256.hash(data: try Data(contentsOf: audio))
        let finalLyricDigest = SHA256.hash(data: try Data(contentsOf: lyric))
        precondition(finalAudioDigest == audioDigest)
        precondition(finalLyricDigest == lyricDigest)
        let report: [String: Any] = ["timedLines": resolved.lines.count,
            "firstTimestamp": resolved.lines.first!.time, "lastTimestamp": resolved.lines.last!.time,
            "exactStemPriority": true, "importedOverridePriority": true, "uniqueAnimationIDs": true,
            "bilingualTiesPreserved": true, "originalAudioAndLRCUnchanged": true]
        let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        if CommandLine.arguments.count > 3 { try data.write(to: URL(fileURLWithPath: CommandLine.arguments[3]), options: .atomic) }
        print(String(decoding: data, as: UTF8.self))
    }
}
