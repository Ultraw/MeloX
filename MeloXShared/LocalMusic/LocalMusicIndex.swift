import Foundation
import SQLite3

/// A rebuildable index. track.json remains authoritative and can be opened by older MeloX builds.
/// Owned exclusively by LocalMusicLibrary's actor; statements never escape this class.
nonisolated final class LocalMusicIndex {
    private var cachedTracks: [LocalMusicTrack]?
    private var database: OpaquePointer?
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard sqlite3_open(directory.appending(path: ".library-index.sqlite").path, &database) == SQLITE_OK else {
            let message = database.map { String(cString: sqlite3_errmsg($0)) } ?? "无法打开音乐库索引"
            if let database { sqlite3_close(database) }
            database = nil
            throw NSError(domain: "LocalMusicIndex", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
        }
        do {
            try execute("PRAGMA journal_mode=WAL")
            try execute("CREATE TABLE IF NOT EXISTS tracks (id INTEGER PRIMARY KEY, modified REAL NOT NULL, payload BLOB NOT NULL)")
        } catch {
            sqlite3_close(database)
            database = nil
            throw error
        }
    }
    deinit { if let database { sqlite3_close(database) } }

    func synchronize(root: URL) throws {
        let manager = FileManager.default
        let directories = try manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
        var indexed: [Int: Double] = [:]
        try statement("SELECT id, modified FROM tracks") { statement in
            while sqlite3_step(statement) == SQLITE_ROW {
                indexed[Int(sqlite3_column_int64(statement, 0))] = sqlite3_column_double(statement, 1)
            }
        }
        // Decode changed records before committing so a failed reconciliation preserves the existing index.
        var updates: [(LocalMusicTrack, Double)] = []
        for directory in directories {
            guard let id = Int(directory.lastPathComponent) else { continue }
            let record = directory.appending(path: "track.json")
            let modified = try record.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate?.timeIntervalSince1970 ?? 0
            let old = indexed.removeValue(forKey: id)
            if old != modified {
                let track = try JSONDecoder().decode(LocalMusicTrack.self, from: Data(contentsOf: record))
                guard track.id == id else { throw CocoaError(.fileReadCorruptFile) }
                updates.append((track, modified))
            }
        }
        try execute("BEGIN IMMEDIATE")
        do {
            for (track, modified) in updates { try save(track, modified: modified) }
            for id in indexed.keys { try remove(id) }
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }
    func tracks() throws -> [LocalMusicTrack] {
        if let cachedTracks { return cachedTracks }
        var tracks: [LocalMusicTrack] = []
        try statement("SELECT payload FROM tracks") { statement in
            var status = sqlite3_step(statement)
            while status == SQLITE_ROW {
                guard let bytes = sqlite3_column_blob(statement, 0) else { throw failure() }
                let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0)))
                tracks.append(try JSONDecoder().decode(LocalMusicTrack.self, from: data))
                status = sqlite3_step(statement)
            }
            guard status == SQLITE_DONE else { throw failure() }
        }
        let sorted = tracks.sorted {
            let order = $0.title.localizedStandardCompare($1.title)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
        cachedTracks = sorted
        return sorted
    }
    func save(_ track: LocalMusicTrack, modified: Double) throws {
        cachedTracks = nil
        let data = try JSONEncoder().encode(track)
        try statement("INSERT INTO tracks (id, modified, payload) VALUES (?, ?, ?) ON CONFLICT(id) DO UPDATE SET modified=excluded.modified, payload=excluded.payload") { statement in
            sqlite3_bind_int64(statement, 1, Int64(track.id))
            sqlite3_bind_double(statement, 2, modified)
            _ = data.withUnsafeBytes { sqlite3_bind_blob(statement, 3, $0.baseAddress, Int32(data.count), transient) }
            guard sqlite3_step(statement) == SQLITE_DONE else { throw failure() }
        }
    }
    func remove(_ id: Int) throws {
        cachedTracks = nil
        try statement("DELETE FROM tracks WHERE id=?") { statement in
            sqlite3_bind_int64(statement, 1, Int64(id))
            guard sqlite3_step(statement) == SQLITE_DONE else { throw failure() }
        }
    }
    private func execute(_ sql: String) throws {
        guard sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK else { throw failure() }
    }
    private func statement(_ sql: String, _ body: (OpaquePointer) throws -> Void) throws {
        var handle: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &handle, nil) == SQLITE_OK, let handle else { throw failure() }
        defer { sqlite3_finalize(handle) }
        try body(handle)
    }
    private func failure() -> NSError {
        NSError(domain: "LocalMusicIndex", code: Int(sqlite3_errcode(database)), userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(database))])
    }
}
