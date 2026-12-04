import Foundation

/// AVFoundation exposes FLAC comments but omits PICTURE blocks on some macOS releases.
/// Read only bounded metadata blocks, following RFC 9639 §8.8, without decoding audio.
nonisolated enum LocalMusicFLACArtwork {
    static func read(from url: URL) -> Data? {
        guard url.pathExtension.lowercased() == "flac", let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        do {
            guard try file.read(upToCount: 4) == Data("fLaC".utf8) else { return nil }
            var fallback: Data?
            var traversed = 4
            while traversed <= 64 * 1024 * 1024 {
                guard let header = try file.read(upToCount: 4), header.count == 4 else { return fallback }
                let length = Int(header[1]) << 16 | Int(header[2]) << 8 | Int(header[3])
                traversed += length + 4
                guard traversed <= 64 * 1024 * 1024 else { return fallback }
                if header[0] & 0x7f == 6 {
                    guard let block = try file.read(upToCount: length), block.count == length else { return fallback }
                    if let picture = picture(in: block) {
                        if picture.front { return picture.data }
                        if fallback == nil { fallback = picture.data }
                    }
                } else {
                    try file.seek(toOffset: file.offset() + UInt64(length))
                }
                if header[0] & 0x80 != 0 { return fallback }
            }
            return fallback
        } catch { return nil }
    }

    private static func picture(in block: Data) -> (data: Data, front: Bool)? {
        var offset = 0
        func number() -> Int? {
            guard offset <= block.count - 4 else { return nil }
            defer { offset += 4 }
            return block[offset..<offset+4].reduce(0) { ($0 << 8) | Int($1) }
        }
        func skip(_ count: Int) -> Bool {
            guard count >= 0, count <= block.count - offset else { return false }
            offset += count
            return true
        }
        guard let type = number(), let mimeLength = number(), mimeLength <= block.count - offset else { return nil }
        let mime = String(data: block[offset..<offset+mimeLength], encoding: .utf8)
        guard mime != "-->", skip(mimeLength), let descriptionLength = number(), skip(descriptionLength),
              skip(16), let imageLength = number(), imageLength > 0, imageLength <= block.count - offset else { return nil }
        let data = block.subdata(in: offset..<offset+imageLength)
        guard LocalMusicArtworkCache.isImage(data) else { return nil }
        return (data, type == 3)
    }
}
