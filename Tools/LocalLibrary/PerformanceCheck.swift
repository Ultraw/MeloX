import Foundation

@main
struct PerformanceCheck {
    static func main() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appending(path: "MeloX-Perf-" + UUID().uuidString)
        let folderID = UUID()

        func tracks(_ count: Int) -> [LocalTrack] {
            (0..<count).map { i in
                LocalTrack(id: UUID(), playbackID: LocalLibraryStore.playbackIDs.lowerBound + Int64(i), folderID: folderID,
                           relativePath: "\(i).flac", fileURL: root.appending(path: "\(i).flac"),
                           fingerprint: .init(size: 100, modifiedAt: .distantPast),
                           metadata: .init(title: "Song \(i)", artist: "Artist \(i / 100)", album: "Album \(i / 10)",
                                           year: 2000 + (i / 1000), duration: 180, format: "FLAC", containerFormat: "FLAC", isPlayable: true),
                           dateAdded: .distantPast)
            }
        }

        print("=== A. 视图派生链（DesktopLibraryProjection.make，单次冷计算）===")
        for count in [1_000, 10_000, 50_000, 100_000] {
            let values = tracks(count)
            var snapshot = LocalLibraryState()
            snapshot.folders = [.init(id: folderID, fileURL: root, kind: .managed)]
            snapshot.tracks = values
            var key = DesktopLibraryProjection.Key(revision: 1, now: Date(), source: "all", mode: "歌手", query: "",
                        columns: .init(), sorting: .title, ascending: true,
                        artistsAscending: true, albumsAscending: true, playlistOrder: true)
            let start = Date()
            let full = DesktopLibraryProjection.make(snapshot: snapshot, key: key)
            let cold = Date().timeIntervalSince(start)
            precondition(full.rows.count == count && full.albums.count == count / 10)

            key.query = "Song 9"
            let searchStart = Date()
            let searched = DesktopLibraryProjection.make(snapshot: snapshot, key: key)
            let searchTime = Date().timeIntervalSince(searchStart)
            precondition(!searched.rows.isEmpty)

            key.query = ""
            key.columns.decades = ["decade:2000"]
            let facetStart = Date()
            let faceted = DesktopLibraryProjection.make(snapshot: snapshot, key: key)
            let facetTime = Date().timeIntervalSince(facetStart)
            precondition(!faceted.rows.isEmpty)

            print(String(format: "  %7d 首: 全量 %.3fs | 搜索 %.3fs | 分面 %.3fs | 专辑 %d",
                         count, cold, searchTime, facetTime, full.albums.count))
        }

        print("=== B. 全库约束校验（validate）===")
        for count in [1_000, 10_000, 100_000] {
            let values = tracks(count)
            var state = LocalLibraryState()
            state.folders = [.init(id: folderID, fileURL: root, kind: .managed)]
            state.tracks = values
            let start = Date()
            try LocalLibraryStore.validate(state)
            print(String(format: "  %7d 首: %.3fs", count, Date().timeIntervalSince(start)))
        }
    }
}
