import Foundation

nonisolated struct DownloadFilePreferences: Equatable, Sendable {
    static let defaultTemplate = "{Artist} - {Title}"
    var organizesByAlbum = false
    var filenameTemplate = defaultTemplate
}

nonisolated enum DownloadFileNaming {
    struct Metadata: Sendable {
        var id: Int
        var title: String
        var artist: String
        var album: String
        var track: Int? = nil
        var disc: String? = nil
    }

    private static let placeholders = try! NSRegularExpression(pattern: #"\{([^{}]+)\}"#)
    private static let aliases = [
        "artist": "artist", "作者": "artist", "歌手": "artist",
        "title": "title", "歌名": "title", "歌曲名": "title",
        "album": "album", "专辑": "album",
        "id": "id", "编号": "id", "歌曲id": "id",
        "track": "track", "曲序": "track", "音轨号": "track",
        "disc": "disc", "碟号": "disc", "碟片号": "disc",
    ]

    static func unsupportedTokens(in template: String) -> [String] {
        let text = template as NSString
        let range = NSRange(location: 0, length: text.length)
        var unknown = placeholders.matches(in: template, range: range).compactMap {
            let token = text.substring(with: $0.range(at: 1))
            return aliases[token.lowercased()] == nil ? "{" + token + "}" : nil
        }
        let remaining = placeholders.stringByReplacingMatches(in: template, range: range, withTemplate: "")
        if remaining.contains("{") || remaining.contains("}") { unknown.append("{…}") }
        return unknown
    }

    static func relativePath(metadata: Metadata, preferences: DownloadFilePreferences, extension ext: String) -> String {
        let title = metadata.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let artist = metadata.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let album = metadata.album.trimmingCharacters(in: .whitespacesAndNewlines)
        let values = ["title": title.isEmpty ? "Song \(metadata.id)" : title,
                      "artist": artist.isEmpty ? "Unknown Artist" : artist,
                      "album": album.isEmpty ? "Unknown Album" : album,
                      "id": String(metadata.id), "track": metadata.track.map { String(format: "%02d", $0) } ?? "",
                      "disc": metadata.disc ?? ""]
        let requested = preferences.filenameTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
        let template = requested.isEmpty || !unsupportedTokens(in: requested).isEmpty
            ? DownloadFilePreferences.defaultTemplate : requested
        let source = template as NSString
        let result = NSMutableString(string: template)
        // Replace only tokens in the original template, never tokens inside tag values.
        for match in placeholders.matches(in: template, range: NSRange(location: 0, length: source.length)).reversed() {
            let name = source.substring(with: match.range(at: 1)).lowercased()
            if let key = aliases[name] { result.replaceCharacters(in: match.range, with: values[key] ?? "") }
        }
        let name = component(result as String, fallback: "Song \(metadata.id)") + "." + ext
        return preferences.organizesByAlbum
            ? component(values["album"]!, fallback: "Unknown Album") + "/" + name : name
    }

    static func component(_ text: String, fallback: String) -> String {
        let illegal = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
        var value = text.components(separatedBy: illegal).joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        var result = ""
        for character in value {
            guard result.utf8.count + String(character).utf8.count <= 180 else { break }
            result.append(character)
        }
        value = result.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? fallback : value
    }
}
