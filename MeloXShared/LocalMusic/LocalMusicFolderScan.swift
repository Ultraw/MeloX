import Foundation
import UniformTypeIdentifiers

nonisolated struct LocalMusicScanIssue: Codable, Identifiable {
    let path: String
    let message: String
    var id: String { path }
}

nonisolated struct LocalMusicScanFailure: LocalizedError {
    let processed: Int
    let issues: [LocalMusicScanIssue]
    var errorDescription: String? {
        let details = issues.prefix(5).map { "\(URL(fileURLWithPath: $0.path).lastPathComponent)：\($0.message)" }.joined(separator: "\n")
        return "已扫描 \(processed) 个音频文件，\(issues.count) 项未完成。有效歌曲已保存在曲库。\n\n" + details
    }
}

extension LocalMusicLibrary {
    func scanIssues() throws -> [LocalMusicScanIssue] {
        let url = root.appending(path: ".last-scan-issues.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try JSONDecoder().decode([LocalMusicScanIssue].self, from: Data(contentsOf: url))
    }

    // A rescan refreshes changed metadata and keeps queue references to existing files valid.
    func scan(_ selectedFolder: URL, refreshMetadata: Bool = false,
              progress: (@Sendable (Int, String) async -> Void)? = nil) async throws {
        guard !scanInProgress else { throw CocoaError(.fileLocking) }
        scanInProgress = true
        defer { scanInProgress = false }

        let access = LocalMusicFolderAccess(selectedFolder)
        defer { withExtendedLifetime(access) {} }
        let base = selectedFolder.resolvingSymlinksInPath().standardizedFileURL
        var roots = try folders.urls()
        let folderID = roots.first { $0.value.resolvingSymlinksInPath().standardizedFileURL.path == base.path }?.key ?? UUID()
        try folders.save(selectedFolder, id: folderID)
        roots[folderID] = base

        var indexed: [String: LocalMusicTrack] = [:]
        for track in try tracks() {
            if let location = track.location, let root = roots[location.folderID] {
                indexed[root.resolvingSymlinksInPath().appending(path: location.relativePath).standardizedFileURL.path] = track
            }
        }

        let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentTypeKey, .contentModificationDateKey, .fileSizeKey]
        var firstError: Error?
        var issues: [LocalMusicScanIssue] = []
        guard let files = FileManager.default.enumerator(
            at: base, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles, .skipsPackageDescendants],
            errorHandler: { url, error in
                if firstError == nil { firstError = error }
                issues.append(LocalMusicScanIssue(path: url.path, message: error.localizedDescription))
                return true
            }
        ) else { throw CocoaError(.fileReadNoPermission) }

        var processed = 0
        while let url = files.nextObject() as? URL {
            try Task.checkCancellation()
            do {
                let values = try url.resourceValues(forKeys: keys)
                guard values.isRegularFile == true, values.contentType?.conforms(to: .audio) == true else { continue }
                processed += 1
                if processed == 1 || processed % 10 == 0 { await progress?(processed, url.lastPathComponent) }
                let file = url.resolvingSymlinksInPath().standardizedFileURL
                let existing = indexed.removeValue(forKey: file.path)
                let relativePath = file.pathComponents.dropFirst(base.pathComponents.count).joined(separator: "/")
                let location = LocalMusicLocation(folderID: folderID, relativePath: relativePath,
                                                  modified: values.contentModificationDate, byteCount: values.fileSize)
                if !refreshMetadata, existing?.location == location, existing?.metadataVersion == LocalMusicTrack.currentMetadataVersion { continue }
                let id = existing?.id ?? newID()
                var track = try await Self.readMetadata(
                    at: url, fallbackTitle: url.deletingPathExtension().lastPathComponent,
                    id: id, location: location, artworkDirectory: root.appending(path: ".artwork")
                )
                track.addedAt = existing.map { $0.addedAt ?? .distantPast } ?? track.addedAt
                track.customArtworkPath = existing?.customArtworkPath
                let directory = folder(track.id)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                do { try save(track, in: directory) }
                catch {
                    if existing == nil { try? FileManager.default.removeItem(at: directory) }
                    throw error
                }
            } catch {
                if firstError == nil { firstError = error }
                issues.append(LocalMusicScanIssue(path: url.path, message: error.localizedDescription))
            }
        }
        await progress?(processed, "扫描完成")
        // A partially unreadable directory must not make its tracks disappear.
        try JSONEncoder().encode(issues).write(to: root.appending(path: ".last-scan-issues.json"), options: .atomic)
        if firstError != nil { throw LocalMusicScanFailure(processed: processed, issues: issues) }
        for track in indexed.values where track.location?.folderID == folderID {
            try remove(track.id)
        }
    }
}
