import Foundation

nonisolated struct LocalLibraryRefreshReport: Codable, Equatable, Sendable {
    struct Scan: Codable, Equatable, Sendable {
        var date = Date()
        var discovered = 0
        var added = 0
        var updated = 0
        var unchanged = 0
        var cancelled = false
        var issues: [LocalLibraryIssue] = []
    }
    struct Cloud: Codable, Equatable, Sendable {
        var date = Date()
        var completed = true
        var favorites = 0
        var matched = 0
        var newlyMatched = 0
        var added = 0
        var removed = 0
        var localOnly = 0
        var note: String?
        var issues: [LocalLibraryIssue] = []
    }
    struct PlaybackFailure: Codable, Equatable, Sendable {
        var trackID: UUID
        var title: String
        var path: String
        var message: String
        var date = Date()
    }
    struct Problem: Hashable, Identifiable, Sendable {
        enum Kind: String, Sendable { case scan = "扫描", playback = "播放", cloud = "收藏同步", statistics = "播放记录" }
        var kind: Kind
        var title: String
        var detail: String
        var path: String = ""
        var id: String { kind.rawValue + ":" + path + ":" + title + ":" + detail }
    }
    var scan: Scan?
    var cloud: Cloud?
    var playback: [PlaybackFailure] = []

    func problems(in state: LocalLibraryState, statisticsIssue: String? = nil) -> [Problem] {
        var result: [Problem] = []
        if let reason = state.readOnlyReason { result.append(.init(kind: .scan, title: "曲库只读", detail: reason)) }
        let tracksByPath = Dictionary(state.tracks.map { ($0.fileURL.path, $0) }, uniquingKeysWith: { first, _ in first })
        let removedPaths = Set(state.userContent.removals.map { $0.track.fileURL.path }).subtracting(tracksByPath.keys)
        for issue in state.issues + (scan?.issues ?? []) where !removedPaths.contains(issue.path) {
            result.append(.init(kind: .scan, title: tracksByPath[issue.path]?.title ?? URL(fileURLWithPath: issue.path).lastPathComponent,
                                detail: issue.message, path: issue.path))
        }
        for track in state.tracks where !track.metadata.isPlayable || track.availability != .available {
            let reason: String
            switch track.availability {
            case .missing: reason = "找不到音频文件，请检查文件位置后刷新。"
            case .offline: reason = "音乐文件夹离线或无法访问，请检查挂载与授权。"
            case .available: reason = "音频格式或编码暂不支持播放。"
            }
            result.append(.init(kind: .playback, title: track.title, detail: reason, path: track.fileURL.path))
        }
        let trackIDs = Set(state.tracks.map(\.id))
        for failure in playback where trackIDs.contains(failure.trackID) {
            result.append(.init(kind: .playback, title: failure.title, detail: failure.message, path: failure.path))
        }
        for issue in cloud?.issues ?? [] {
            result.append(.init(kind: .cloud, title: issue.path, detail: issue.message))
        }
        if let statisticsIssue { result.append(.init(kind: .statistics, title: "播放记录待保存", detail: statisticsIssue)) }
        var seen = Set<String>()
        return result.filter { seen.insert($0.id).inserted }
    }
    static func removableTracks(for problems: [Problem], in state: LocalLibraryState) -> [LocalTrack] {
        let paths = Set(problems.filter { ($0.kind == .scan || $0.kind == .playback) && !$0.path.isEmpty }.map(\.path))
        return state.tracks.filter { paths.contains($0.fileURL.path) }
    }
    static func summarize(_ reports: [LocalLibraryScanReport], before: LocalLibraryState, after: LocalLibraryState) -> Scan {
        let previous = Set(before.tracks.map(\.id))
        let added = after.tracks.filter { !previous.contains($0.id) }.count
        return Scan(discovered: reports.reduce(0) { $0 + $1.discovered }, added: added,
                    updated: max(0, reports.reduce(0) { $0 + $1.updated } - added),
                    unchanged: reports.reduce(0) { $0 + $1.unchanged }, cancelled: reports.contains { $0.cancelled },
                    issues: reports.flatMap(\.issues))
    }
    struct CloudCounts {
        let tracks: Int
        let matched: Set<UUID>
        let favorites: Set<LocalLibraryFavorite>
        init(_ state: LocalLibraryState) {
            tracks = state.tracks.count
            matched = Set(state.tracks.lazy.filter { state.userContent.cloudSongs[$0.id]?.matches($0) == true }.map(\.id))
            favorites = state.userContent.favorites.filter { $0.kind == .song }
        }
    }

    static func cloudSummary(_ remote: LocalCloudFavoriteSnapshot, before: CloudCounts, after: CloudCounts) -> Cloud {
        Cloud(favorites: remote.likedIDs.count, matched: after.matched.count,
              newlyMatched: after.matched.subtracting(before.matched).count,
              added: after.favorites.subtracting(before.favorites).count, removed: before.favorites.subtracting(after.favorites).count,
              localOnly: after.tracks - after.matched.count)
    }
}
