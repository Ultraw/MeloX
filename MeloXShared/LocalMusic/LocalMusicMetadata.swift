import AVFoundation
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

extension LocalMusicLibrary {
    static func readMetadata(at url: URL, fallbackTitle: String, id: Int,
                             location: LocalMusicLocation?, artworkDirectory: URL? = nil,
                             sidecarDirectory: URL? = nil) async throws -> LocalMusicTrack {
        let asset = AVURLAsset(url: url)
        guard try await !asset.loadTracks(withMediaType: .audio).isEmpty else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let metadata = try await asset.load(.metadata)
        let common = try await asset.load(.commonMetadata)
        let items = common + metadata
        func value(_ identifiers: [AVMetadataIdentifier]) async -> String? {
            for identifier in identifiers {
                for item in AVMetadataItem.metadataItems(from: items, filteredByIdentifier: identifier) {
                    if let text = try? await item.load(.stringValue), let text = LocalMusicTrack.clean(text) { return text }
                }
            }
            return nil
        }
        func ordinal(_ identifiers: [AVMetadataIdentifier], binary: Bool = false) async -> Int? {
            if let text = await value(identifiers), let first = text.split(separator: "/").first,
               let number = Int(first.trimmingCharacters(in: .whitespaces)), number > 0 { return number }
            for identifier in identifiers {
                for item in AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: identifier) {
                    if let number = try? await item.load(.numberValue), number.intValue > 0 { return number.intValue }
                    if binary, identifier == .iTunesMetadataTrackNumber || identifier == .iTunesMetadataDiscNumber,
                       let data = try? await item.load(.dataValue), data.count >= 6, data.prefix(2).allSatisfy({ $0 == 0 }) {
                        let number = Int(data[data.startIndex + 2]) * 256 + Int(data[data.startIndex + 3])
                        if number > 0 { return number }
                    }
                }
            }
            return nil
        }
        let duration = try await asset.load(.duration).seconds
        var track = LocalMusicTrack(id: id, title: await value([.commonIdentifierTitle, .iTunesMetadataSongName, .id3MetadataTitleDescription]) ?? fallbackTitle,
            artist: await value([.commonIdentifierArtist, .iTunesMetadataArtist, .id3MetadataLeadPerformer]),
            album: await value([.commonIdentifierAlbumName, .iTunesMetadataAlbum, .id3MetadataAlbumTitle]),
            durationMS: duration.isFinite ? max(0, Int(duration * 1_000)) : 0,
            fileExtension: url.pathExtension.lowercased(), location: location)
        track.albumArtist = await value([.iTunesMetadataAlbumArtist, .id3MetadataBand, AVMetadataIdentifier(rawValue: "vorb/ALBUMARTIST"), AVMetadataIdentifier(rawValue: "vorb/ALBUM ARTIST")])
        track.trackNumber = await ordinal([.id3MetadataTrackNumber, .iTunesMetadataTrackNumber, AVMetadataIdentifier(rawValue: "vorb/TRACKNUMBER")], binary: true)
        track.discNumber = await ordinal([.id3MetadataPartOfASet, .iTunesMetadataDiscNumber, AVMetadataIdentifier(rawValue: "vorb/DISCNUMBER")], binary: true)
        if let date = await value([.iTunesMetadataReleaseDate, .id3MetadataYear, .id3MetadataRecordingTime, .commonIdentifierCreationDate, .quickTimeMetadataYear, AVMetadataIdentifier(rawValue: "vorb/DATE"), AVMetadataIdentifier(rawValue: "vorb/YEAR")]),
           let year = LocalLibraryTagValues.year(date) { track.year = year }
        track.genre = await value([.iTunesMetadataUserGenre, .id3MetadataContentType, .quickTimeMetadataGenre, AVMetadataIdentifier(rawValue: "vorb/GENRE")])
        track.addedAt = Date()
        track.metadataVersion = LocalMusicTrack.currentMetadataVersion
        if let artworkDirectory {
            var data: Data?
            for item in AVMetadataItem.metadataItems(from: items, filteredByIdentifier: .commonIdentifierArtwork) {
                if let candidate = try? await item.load(.dataValue), LocalMusicArtworkCache.isImage(candidate) {
                    data = candidate; break
                }
            }
            if data == nil {
                for identifier in [AVMetadataIdentifier.iTunesMetadataCoverArt, .id3MetadataAttachedPicture] {
                    for item in AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: identifier) {
                        if let candidate = try? await item.load(.dataValue), LocalMusicArtworkCache.isImage(candidate) {
                            data = candidate; break
                        }
                    }
                    if data != nil { break }
                }
            }
            if data == nil { data = LocalMusicFLACArtwork.read(from: url) }
            if data == nil { data = LocalMusicArtworkCache.sidecar(in: sidecarDirectory ?? url.deletingLastPathComponent(), basename: fallbackTitle) }
            if let data { track.artworkPath = try LocalMusicArtworkCache.save(data, in: artworkDirectory).path }
        }
        return track
    }
}

nonisolated enum LocalMusicArtworkCache {
    static func isImage(_ data: Data) -> Bool { CGImageSourceCreateWithData(data as CFData, nil) != nil }

    static func sidecar(in directory: URL, basename: String? = nil) -> Data? {
        var names = basename.map { name in ["jpg", "jpeg", "png"].map { name + "." + $0 } } ?? []
        names += ["cover.jpg", "cover.jpeg", "cover.png", "folder.jpg", "folder.jpeg", "folder.png", "front.jpg", "front.png"]
        // Most Mac music folders are case-insensitive: direct lookups avoid N directory listings for N tracks.
        let caseSensitive = (try? directory.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]))?.volumeSupportsCaseSensitiveNames == true
        let files = caseSensitive ? ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])) ?? []) : []
        for name in names {
            let file = caseSensitive
                ? files.first { $0.lastPathComponent.lowercased() == name.lowercased() }
                : directory.appending(path: name)
            if let file, let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 32_000_000,
               let data = try? Data(contentsOf: file), isImage(data) { return data }
        }
        return nil
    }

    @discardableResult
    static func save(_ data: Data, in directory: URL) throws -> URL {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 800,
                kCGImageSourceCreateThumbnailWithTransform: true
              ] as CFDictionary) else { throw CocoaError(.fileReadCorruptFile) }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
        let digest = SHA256.hash(data: output as Data).prefix(12).map { String(format: "%02x", $0) }.joined()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: "artwork-\(digest).jpg")
        if !FileManager.default.fileExists(atPath: url.path) {
            try (output as Data).write(to: url, options: .atomic)
        }
        return url
    }
}
