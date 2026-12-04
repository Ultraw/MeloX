import Foundation

final class DownloadStorage {
    private let fileManager: FileManager
    private let directoryURL: URL

    init(fileManager: FileManager = .default, directoryURL: URL? = nil) {
        self.fileManager = fileManager
        self.directoryURL = directoryURL ?? AppStorageLocations.downloadsDirectory(fileManager: fileManager)
    }

    func installDownloadedFile(
        from temporaryURL: URL, songID: Int, format: String?, sourceURL: URL,
        metadata: DownloadFileNaming.Metadata, preferences: DownloadFilePreferences
    ) throws -> (fileName: String, byteCount: Int64) {
        try prepareDirectory()
        let relative = DownloadFileNaming.relativePath(metadata: metadata, preferences: preferences,
            extension: fileExtension(format: format, sourceURL: sourceURL))
        let preferred = try fileURL(fileName: relative)
        let parent = preferred.deletingLastPathComponent()
        try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
        let staged = parent.appendingPathComponent(".melox-download-" + UUID().uuidString)
        defer { try? fileManager.removeItem(at: staged) }
        // Same-volume staging: an empty/failed transfer never replaces an existing download.
        try fileManager.copyItem(at: temporaryURL, to: staged)
        let byteCount = Int64(try staged.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        guard byteCount > 0 else { throw DownloadError.emptyFile }
        let stem = preferred.deletingPathExtension().lastPathComponent
        let ext = preferred.pathExtension
        for index in 0..<10_000 {
            let suffix = index == 0 ? "" : (index == 1 ? " [\(songID)]" : " [\(songID)-\(index)]")
            let candidate = parent.appendingPathComponent(stem + suffix).appendingPathExtension(ext)
            guard !fileManager.fileExists(atPath: candidate.path) else { continue }
            do { try fileManager.moveItem(at: staged, to: candidate) }
            catch let error as CocoaError where error.code == .fileWriteFileExists { continue }
            let name = try relativeName(of: candidate)
            return (name, byteCount)
        }
        throw DownloadError.fileNameCollision
    }

    func removeFile(named fileName: String) throws {
        let url = try fileURL(fileName: fileName)
        guard fileManager.fileExists(atPath: url.path) else { return }
        try fileManager.removeItem(at: url)
        try removeEmptyDirectories(startingAt: url.deletingLastPathComponent())
    }

    func removeAllFiles() throws {
        guard fileManager.fileExists(atPath: directoryURL.path) else { return }
        try fileManager.removeItem(at: directoryURL)
    }

    @discardableResult
    func removeUntrackedFiles(keeping fileNames: Set<String>) throws -> Int64 {
        guard fileManager.fileExists(atPath: directoryURL.path) else { return 0 }
        var removed: Int64 = 0
        func clean(_ directory: URL) throws {
            let contents = try fileManager.contentsOfDirectory(at: directory,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .totalFileAllocatedSizeKey],
                options: [.skipsHiddenFiles])
            for url in contents {
                let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .totalFileAllocatedSizeKey])
                if values.isDirectory == true && values.isSymbolicLink != true {
                    try clean(url)
                    if try fileManager.contentsOfDirectory(atPath: url.path).isEmpty { try fileManager.removeItem(at: url) }
                } else {
                    let relative = try relativeName(of: url)
                    if !fileNames.contains(relative) {
                        removed += Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
                        try fileManager.removeItem(at: url)
                    }
                }
            }
        }
        try clean(directoryURL)
        return removed
    }

    func containsFile(named fileName: String) -> Bool {
        guard let url = try? fileURL(fileName: fileName) else { return false }
        return (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
    }

    func fileURL(fileName: String) throws -> URL {
        let parts = fileName.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.isEmpty, !fileName.contains("\\"), !fileName.contains("\0"),
              parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { throw DownloadError.invalidFileName }
        let url = directoryURL.appending(path: fileName, directoryHint: .notDirectory)
        let root = directoryURL.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        // A nonexistent leaf may not resolve its symlinked parent on Foundation.
        // Check every existing ancestor before creating a new album file.
        var cursor = directoryURL
        for part in parts {
            cursor.appendPathComponent(String(part))
            let resolved = cursor.resolvingSymlinksInPath().standardizedFileURL.pathComponents
            guard resolved.count > root.count, resolved.starts(with: root) else { throw DownloadError.invalidFileName }
        }
        return url
    }

    private func relativeName(of url: URL) throws -> String {
        // Directory enumeration may return /private/var where the stored root uses /var.
        // Resolve the parent (not an untracked symlink leaf) before comparing components.
        let root = directoryURL.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        let parent = url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.pathComponents
        guard parent.count >= root.count, parent.starts(with: root) else { throw DownloadError.invalidFileName }
        return (Array(parent.dropFirst(root.count)) + [url.lastPathComponent]).joined(separator: "/")
    }

    private func removeEmptyDirectories(startingAt url: URL) throws {
        var current = url
        while current.standardizedFileURL.pathComponents.count > directoryURL.standardizedFileURL.pathComponents.count {
            guard try fileManager.contentsOfDirectory(atPath: current.path).isEmpty else { return }
            try fileManager.removeItem(at: current)
            current.deleteLastPathComponent()
        }
    }

    private func prepareDirectory() throws {
        try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        var mutableDirectoryURL = directoryURL
        try? mutableDirectoryURL.setResourceValues(resourceValues)
    }

    private func fileExtension(format: String?, sourceURL: URL) -> String {
        let proposed = format?.lowercased() ?? sourceURL.pathExtension.lowercased()
        let normalized = proposed.unicodeScalars.filter(CharacterSet.alphanumerics.contains).map(String.init).joined()
        return normalized.isEmpty ? "audio" : String(normalized.prefix(10))
    }
}

enum DownloadError: LocalizedError {
    case invalidResponse, emptyFile, invalidFileName, fileNameCollision
    var errorDescription: String? {
        switch self {
        case .invalidResponse: L10n.string("ui.error.download.invalid_response")
        case .emptyFile: L10n.string("ui.error.download.empty_file")
        case .invalidFileName: L10n.string("ui.error.download.invalid_file_name")
        case .fileNameCollision: L10n.string("ui.error.download.file_name_collision")
        }
    }
}
