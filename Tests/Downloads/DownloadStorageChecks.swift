import Foundation

@main
struct DownloadStorageChecks {
    static var checks = 0
    static func expect(_ condition: Bool, _ message: String) {
        checks += 1
        guard condition else { fatalError("CHECK FAILED: " + message) }
    }
    static func rejects(_ message: String, _ body: () throws -> Void) {
        do { try body(); expect(false, message) } catch { expect(true, message) }
    }
    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: "MeloX-DownloadCheck-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let directory = root.appending(path: "Downloads")
        let storage = DownloadStorage(directoryURL: directory)
        let source = root.appending(path: "source.audio")
        let bytes = Data(repeating: 0x2a, count: 128)
        try bytes.write(to: source)
        let song = DownloadFileNaming.Metadata(id: 42, title: "Song", artist: "Artist", album: "Album", track: 3, disc: "2")
        let defaults = DownloadFilePreferences()
        let grouped = DownloadFilePreferences(organizesByAlbum: true, filenameTemplate: "{作者} - {歌名}")
        func path(_ metadata: DownloadFileNaming.Metadata = song, _ prefs: DownloadFilePreferences = defaults) -> String {
            DownloadFileNaming.relativePath(metadata: metadata, preferences: prefs, extension: "flac")
        }
        expect(path() == "Artist - Song.flac", "default is a flat readable filename")
        expect(path(song, grouped) == "Album/Artist - Song.flac", "album folder and Chinese placeholders")
        expect(path(song, .init(filenameTemplate: "{曲序} {Title} - {Disc} - {ID}")) == "03 Song - 2 - 42.flac", "track/disc/ID tokens")
        expect(path(song, .init(filenameTemplate: "")) == path(), "empty template falls back")
        expect(path(song, .init(filenameTemplate: "{Unsupported}")) == path(), "unknown template falls back")
        expect(path(song, .init(filenameTemplate: "{Title")) == path(), "incomplete template falls back")
        expect(!DownloadFileNaming.unsupportedTokens(in: "{Missing}").isEmpty, "invalid template can be surfaced by settings")
        var tokenTitle = song; tokenTitle.title = "{Artist}"
        expect(path(tokenTitle) == "Artist - {Artist}.flac", "tag contents are not recursively substituted")
        var hostile = song; hostile.artist = "../../A/B"; hostile.title = "S\\:*?\"<>|\n"; hostile.album = "../Album/Other"
        let safe = path(hostile, grouped)
        expect(safe.split(separator: "/").count == 2, "tags cannot introduce nested paths")
        expect(!safe.contains("\\") && !safe.contains("\n"), "illegal characters are sanitized")
        var long = song; long.title = String(repeating: "音乐🎵", count: 200)
        expect(path(long).utf8.count <= 185, "long Unicode names remain within filesystem limits")
        expect(String(data: Data(path(long).utf8), encoding: .utf8) != nil, "truncation preserves Unicode")
        var missing = song; missing.artist = ""; missing.album = ""; missing.title = ""
        expect(path(missing, grouped).hasPrefix("Unknown Album/Unknown Artist - Song 42"), "missing tags have stable fallbacks")

        func install(_ metadata: DownloadFileNaming.Metadata = song, _ prefs: DownloadFilePreferences = defaults, _ input: URL = source) throws -> String {
            try storage.installDownloadedFile(from: input, songID: metadata.id, format: "FLAC",
                sourceURL: URL(string: "https://example.invalid/source.flac")!, metadata: metadata, preferences: prefs).fileName
        }
        let first = try install()
        expect(first == "Artist - Song.flac", "storage uses naming preferences")
        expect(try Data(contentsOf: storage.fileURL(fileName: first)) == bytes, "installed bytes preserved")
        expect(fm.fileExists(atPath: source.path), "staging source remains available to caller")
        let second = try install()
        let third = try install()
        expect(second == "Artist - Song [42].flac" && third == "Artist - Song [42-2].flac", "collisions get unique ID suffixes")
        expect(try Data(contentsOf: storage.fileURL(fileName: first)) == bytes, "collision never overwrites an existing file")
        let nested = try install(song, grouped)
        expect(nested == "Album/Artist - Song.flac" && storage.containsFile(named: nested), "nested download is addressable by its relative path")
        try bytes.write(to: directory.appending(path: "123.mp3"))
        expect(storage.containsFile(named: "123.mp3"), "legacy numeric filenames remain playable")
        let empty = root.appending(path: "empty"); try Data().write(to: empty)
        rejects("empty transfer rejected") { _ = try install(song, defaults, empty) }
        expect(try Data(contentsOf: storage.fileURL(fileName: first)) == bytes, "failed transfer preserves existing files")
        rejects("parent traversal rejected") { _ = try storage.fileURL(fileName: "../outside") }
        rejects("absolute paths rejected") { _ = try storage.fileURL(fileName: "/tmp/outside") }
        rejects("empty path components rejected") { _ = try storage.fileURL(fileName: "Album//Song.flac") }
        expect(!storage.containsFile(named: "../outside"), "invalid records are treated as unavailable")

        let outside = root.appending(path: "Outside")
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        let sentinel = outside.appending(path: "keep.flac"); try bytes.write(to: sentinel)
        try fm.createSymbolicLink(at: directory.appending(path: "Link"), withDestinationURL: outside)
        rejects("symlink escape rejected") { _ = try storage.fileURL(fileName: "Link/keep.flac") }
        var linked = song; linked.album = "Link"
        rejects("install cannot write through an escaping album symlink") { _ = try install(linked, grouped) }
        let extra = directory.appending(path: "Album/untracked.flac"); try bytes.write(to: extra)
        let unused = directory.appending(path: "Unused")
        try fm.createDirectory(at: unused, withIntermediateDirectories: true)
        try bytes.write(to: unused.appending(path: "orphan.flac"))
        let hidden = directory.appending(path: ".melox-download-active"); try bytes.write(to: hidden)
        let keep: Set<String> = [first, second, third, nested, "123.mp3"]
        _ = try storage.removeUntrackedFiles(keeping: keep)
        if !keep.allSatisfy({ storage.containsFile(named: $0) }) {
            FileHandle.standardError.write(Data(("Missing after repair: " + keep.filter { !storage.containsFile(named: $0) }.sorted().joined(separator: ", ") + "\nRoot: " + directory.path + "\nStandard: " + directory.standardizedFileURL.path + "\n").utf8))
        }
        expect(keep.allSatisfy { storage.containsFile(named: $0) }, "repair preserves tracked files inside album folders")
        expect(!fm.fileExists(atPath: extra.path) && !fm.fileExists(atPath: unused.path), "repair cleans untracked nested files and empty albums")
        expect(fm.fileExists(atPath: hidden.path), "repair leaves active hidden staging files alone")
        expect(try Data(contentsOf: sentinel) == bytes, "repair does not follow symbolic links outside Downloads")
        try storage.removeFile(named: nested)
        expect(!fm.fileExists(atPath: directory.appending(path: "Album").path), "removing last album song prunes its empty folder")
        expect(storage.containsFile(named: first), "other flat downloads survive nested removal")
        print("Download storage: \(checks) checks passed")
    }
}
