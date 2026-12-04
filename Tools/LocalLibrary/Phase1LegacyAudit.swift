import Foundation

// Verification driver only. This does not exercise or replace the production SwiftData driver.
actor LegacyAuditMemory: LocalLibraryPersistence {
    var state = LocalLibraryState()
    func load() -> LocalLibraryState { state }
    func save(_ state: LocalLibraryState) { self.state = state }
}
@main struct Phase1LegacyAudit {
    static func main() async throws {
        let source = URL(fileURLWithPath: CommandLine.arguments[1])
        let output = URL(fileURLWithPath: CommandLine.arguments[2])
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let store = try await LocalLibraryStore.open(persistence: LegacyAuditMemory())
        var authorizations: [UUID: LocalLibraryFolder] = [:]
        // A CLI audit has a different identity from the preview. An explicit user-authorized root
        // grants this process read access without rewriting the preview's original bookmarks.
        if CommandLine.arguments.count > 3 {
            let root = URL(fileURLWithPath: CommandLine.arguments[3])
            let access = LocalLibraryFolderAccess(root)
            let bookmark = try LocalLibraryFolderAccess.bookmark(root)
            let bookmarkFiles = try FileManager.default.contentsOfDirectory(at:source.appending(path:".folders"),includingPropertiesForKeys:nil)
            guard bookmarkFiles.filter({ UUID(uuidString:$0.lastPathComponent) != nil }).count == 1 else { throw LocalLibraryError.invalidState }
            for file in bookmarkFiles {
                if let id = UUID(uuidString:file.lastPathComponent) {
                    authorizations[id] = LocalLibraryFolder(id:id,fileURL:root,bookmarkData:bookmark)
                }
            }
            withExtendedLifetime(access) {}
        }
        let count = try await LocalLibraryLegacyMigration.migrate(from:source, into:store, backupDirectory:output.appending(path:"MetadataBackup"),authorizedFolders:authorizations)
        let state = await store.snapshot()
        var checked = 0
        for track in state.tracks {
            let record = source.appending(path:"\(track.playbackID)/track.json")
            let json = try JSONSerialization.jsonObject(with:Data(contentsOf:record)) as! [String:Any]
            precondition(track.title == json["title"] as? String)
            precondition(track.artist == json["artist"] as? String)
            precondition(track.album == json["album"] as? String)
            if let date = json["addedAt"] as? Double { precondition(track.dateAdded == Date(timeIntervalSinceReferenceDate:date)) }
            precondition(track.customArtworkURL?.path == json["customArtworkPath"] as? String)
            precondition(track.metadataVersion == 0)
            checked += 1
        }
        let repeated = try await LocalLibraryLegacyMigration.migrate(from:source, into:store, backupDirectory:output.appending(path:"MetadataBackup"),authorizedFolders:authorizations)
        precondition(count == checked && repeated == 0)
        let data: [String:Any] = ["migrated":count,"checked":checked,"repeatImported":repeated,
            "folders":state.folders.count,"uniquePlaybackIDs":Set(state.tracks.map(\.playbackID)).count,
            "driver":"in-memory verification; SwiftData persistence NOT tested","audioWritten":false]
        try JSONSerialization.data(withJSONObject:data,options:[.prettyPrinted,.sortedKeys]).write(to:output.appending(path:"migration-audit.json"))
        print("Real legacy migration: \(checked) records verified; repeated import \(repeated); no source audio writes")
    }
}
