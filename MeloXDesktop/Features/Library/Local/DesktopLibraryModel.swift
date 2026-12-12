import Foundation
import Observation
import AppKit

@MainActor @Observable
final class DesktopLibraryModel {
    enum LoadState { case loading, ready, failed }
    private(set) var loadState = LoadState.loading
    private(set) var loadFailure: String?
    private(set) var statisticsIssue: String?
    private(set) var generation = 0
    private(set) var snapshot = LocalLibraryState()
    private(set) var busy = false
    private(set) var activity = ""
    private(set) var refreshCompletionID = UUID()
    private var failedRefresh: LocalLibraryRefreshReport.Scan?
    var refreshReport: LocalLibraryRefreshReport {
        var report = snapshot.userContent.refreshReport
        if let failedRefresh { report.scan = failedRefresh }
        if let cloud = cloudFavorites?.latestReport { report.cloud = cloud }
        return report
    }
    @ObservationIgnored private var problemCache: ProblemCache?
    @ObservationIgnored private var albumCountCache: (generation: Int, count: Int)?
    private struct ProblemCache {
        let generation: Int
        let readOnlyReason: String?
        let report: LocalLibraryRefreshReport
        let statisticsIssue: String?
        let problems: [LocalLibraryRefreshReport.Problem]
    }
    var refreshProblems: [LocalLibraryRefreshReport.Problem] {
        let report = refreshReport
        if let cached = problemCache, cached.generation == generation,
           cached.readOnlyReason == snapshot.readOnlyReason, cached.report == report,
           cached.statisticsIssue == statisticsIssue { return cached.problems }
        let problems = report.problems(in: snapshot, statisticsIssue: statisticsIssue)
        problemCache = ProblemCache(generation: generation, readOnlyReason: snapshot.readOnlyReason,
                                    report: report, statisticsIssue: statisticsIssue, problems: problems)
        return problems
    }
    var albumCount: Int {
        if let cached = albumCountCache, cached.generation == generation { return cached.count }
        let count = Set(snapshot.tracks.map { $0.displayTrack.albumID }).count
        albumCountCache = (generation, count)
        return count
    }
    private(set) var now = Date()
    var error: String?
    var notice: String?
    private(set) var cloudFavorites: DesktopCloudFavoriteController?
    private var store: LocalLibraryStore?
    private var scanner: LocalLibraryScanner?
    private var scanTask: Task<Void, Never>?
    private var isCloudLoggedIn: () -> Bool = { false }
    @ObservationIgnored private var browsingVisible = true
    @ObservationIgnored private var requestGeneration: UInt64 = 0
    @ObservationIgnored private var feedbackSongID: Int?
    var isScanning: Bool { scanTask != nil }

    init() {
        if DesktopBackgroundPlaybackCheck.isEnabled {
            DesktopBackgroundPlaybackCheck.libraryModels.add(self)
        }
    }

    func setBrowsingVisible(_ visible: Bool) {
        guard browsingVisible != visible else { return }
        browsingVisible = visible
        requestGeneration &+= 1
        guard !visible else { return }
        snapshot.tracks = []
        generation = 0
        albumCountCache = nil
        problemCache = nil
    }

    func showFeedback(for songID: Int) {
        guard feedbackSongID != songID else { return }
        feedbackSongID = songID
        requestGeneration &+= 1
        generation = 0
    }

    func load() async {
        loadState = .loading; loadFailure = nil
        do {
            (store, scanner) = try await LocalLibraryRuntime.shared.open()
            loadState = .ready
            await reload()
            if feedbackSongID == nil, snapshot.tracks.contains(where: { $0.metadataVersion == 0 }) { scan() }
        } catch { loadState = .failed; loadFailure = error.localizedDescription }
    }
    func reload() async {
        guard browsingVisible, let store else { return }
        requestGeneration &+= 1
        let request = requestGeneration
        statisticsIssue = await LocalLibraryRuntime.shared.statisticsIssue
        guard browsingVisible, request == requestGeneration else { return }
        let state: LocalLibraryState
        if let feedbackSongID {
            do { state = try await store.feedbackSnapshot(feedbackSongID) }
            catch { return }
        } else { state = await store.snapshot() }
        guard browsingVisible, request == requestGeneration else {
            if !browsingVisible { await store.releaseInactiveCatalog() }
            return
        }
        if generation == 0 || state.revision != snapshot.revision || snapshot.folders.isEmpty || state.readOnlyReason != snapshot.readOnlyReason {
            snapshot = state; generation += 1
        }
        if Date().timeIntervalSince(now) >= 60 { now = Date() }
    }
    func addFolder(_ url: URL) async {
        guard !busy else { return }
        do {
            _ = try await LocalLibraryRuntime.shared.addFolder(url)
            (store, scanner) = try await LocalLibraryRuntime.shared.open()
            loadState = .ready; loadFailure = nil
            await reload()
            scan()
        } catch { self.error = error.localizedDescription }
    }
    func scan() {
        guard !busy, let scanner, let store else { return }
        busy = true
        activity = "正在检查音乐文件…"
        scanTask = Task {
            await store.beginFullCatalogJob()
            defer {
                busy = false; activity = ""; scanTask = nil; refreshCompletionID = UUID()
                Task { await store.endFullCatalogJob() }
            }
            let before = await store.snapshot()
            failedRefresh = nil
            do {
                let reports = try await scanner.scanAll { progress in
                    await MainActor.run { self.activity = "已检查 \(progress.completed) / \(progress.total) 首" }
                    await self.reload()
                }
                await reload()
                let report = LocalLibraryRefreshReport.summarize(reports, before: before, after: await store.snapshot())
                try await store.saveScanReport(report)
                if Task.isCancelled { return }
                if isCloudLoggedIn(), let cloudFavorites {
                    activity = "正在匹配网易云收藏…"
                    await cloudFavorites.sync(force: true)
                }
            } catch is CancellationError {
                let report = LocalLibraryRefreshReport.Scan(cancelled: true)
                try? await store.saveScanReport(report)
            } catch {
                let report = LocalLibraryRefreshReport.Scan(issues: [.init(path: "本地曲库", message: error.localizedDescription)])
                failedRefresh = report
                try? await store.saveScanReport(report)
            }
            await reload()
        }
    }
    func cancelScan() { scanTask?.cancel() }
    func save(_ playlist: LocalSmartPlaylist) async -> Bool {
        guard let store else { error = "曲库尚未就绪，请重试。"; return false }
        do { try await store.savePlaylist(playlist); await reload(); return true }
        catch { self.error = error.localizedDescription; return false }
    }
    @discardableResult func deletePlaylist(_ id: UUID) async -> Bool {
        guard let store else { error = "曲库尚未就绪，请重试打开曲库。"; return false }
        do { try await store.removePlaylist(id); await reload(); return true }
        catch { self.error = error.localizedDescription; return false }
    }
    func rate(_ rating: Int, ids: Set<UUID>) async {
        guard let store else { error = "曲库尚未就绪，请重试打开曲库。"; return }
        do { try await store.setRating(rating, tracks: ids); await reload() }
        catch { self.error = error.localizedDescription }
    }
    func favorite(_ selection: DesktopLibrarySelection) async {
        guard let store else { error = "曲库尚未就绪，请重试打开曲库。"; return }
        do {
            let enabled = !selection.favoriteKeys.isSubset(of: snapshot.userContent.favorites)
            if selection.scope == .songs {
                try await store.setLocalSongFavorites(selection.ids, enabled: enabled)
            } else { try await store.setFavorite(selection.favoriteKeys, enabled: enabled) }
            await reload()
            notice = enabled ? "已收藏\(selection.objectName)" : "已取消收藏\(selection.objectName)"
            if selection.scope == .songs, let cloudFavorites {
                Task { await cloudFavorites.syncLocalChoices(selection.tracks, enabled: enabled) }
            }
        } catch { self.error = error.localizedDescription }
    }
    func configureCloudFavorites(api: NeteaseAPI, library: LibraryStore, settings: AppSettings) {
        isCloudLoggedIn = { [weak library] in library?.isLoggedIn == true }
        guard cloudFavorites == nil, let store else { return }
        cloudFavorites = .init(store: store, remote: DesktopCloudFavoriteRemote(api: api, library: library, settings: settings)) { [weak self] in
            await self?.reload()
        }
    }
    func saveManual(_ playlist: LocalPlaylist) async -> Bool {
        guard let store else { error = "曲库尚未就绪，请重试打开曲库。"; return false }
        do {
            if snapshot.userContent.playlists.contains(where: { $0.id != playlist.id && LocalLibraryBrowse.normalized($0.name) == LocalLibraryBrowse.normalized(playlist.name) }) {
                error = "已有同名本地歌单，请换一个名称。"; return false
            }
            try await store.saveManualPlaylist(playlist); await reload(); return true
        } catch { self.error = error.localizedDescription; return false }
    }
    func add(_ tracks: [LocalTrack], to playlist: LocalPlaylist) async {
        guard let store else { error = "曲库尚未就绪，请重试打开曲库。"; return }
        do {
            let added = try await store.addToPlaylist(playlist.id, tracks: tracks.map(\.id))
            await reload()
            notice = "已向“\(playlist.name)”添加 \(added) 首，\(tracks.count - added) 首已存在"
        } catch { self.error = error.localizedDescription }
    }
    func removeFromManual(_ ids: Set<UUID>, playlist: LocalPlaylist) async {
        guard let store else { error = "曲库尚未就绪，请重试打开曲库。"; return }
        do { try await store.removeFromPlaylist(playlist.id, tracks: ids); await reload() }
        catch { self.error = error.localizedDescription }
    }
    func deleteManual(_ id: UUID) async {
        guard let store else { error = "曲库尚未就绪，请重试打开曲库。"; return }
        do { try await store.removeManualPlaylist(id); await reload() }
        catch { self.error = error.localizedDescription }
    }
    func restore(_ ids: Set<UUID>) async {
        guard let store else { error = "曲库尚未就绪，请重试打开曲库。"; return }
        do { try await store.restoreRemoved(ids); await reload() }
        catch { self.error = error.localizedDescription }
    }
    func remove(_ selection: DesktopLibrarySelection, trash: Bool) async -> Bool {
        guard !busy, let store else { error = "请等待当前曲库操作完成。"; return false }
        busy = true
        activity = "正在移除 \(selection.tracks.count) 首歌曲…"
        defer { busy = false; activity = "" }
        do {
            if trash {
                let folderIDs = Set(selection.tracks.map(\.folderID))
                for folder in snapshot.folders where folderIDs.contains(folder.id) && folder.kind == .referenced && folder.isReadOnly {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.allowsMultipleSelection = false
                    panel.directoryURL = folder.fileURL
                    panel.message = "要移到废纸篓，请选择音乐文件夹“\(folder.fileURL.lastPathComponent)”以允许修改其中的文件。"
                    panel.prompt = "允许访问此文件夹"
                    let response = await withCheckedContinuation { continuation in panel.begin { continuation.resume(returning: $0) } }
                    guard response == .OK, let url = panel.url else { return false }
                    try await LocalLibraryRuntime.shared.authorizeWriting(folderID: folder.id, url: url)
                }
                let result = await LocalLibraryTrashService.run(store: store, ids: selection.tracks.map(\.id), driver: LocalLibrarySystemTrash())
                await reload()
                notice = "已将 \(result.removed) 首歌曲移到废纸篓"
                if !result.failures.isEmpty { error = "已完成 \(result.removed) 首，其余文件保留：\n" + result.failures.joined(separator: "\n") }
                return result.removed > 0
            }
            try await store.removeFromLibrary(selection.ids)
            await reload()
            notice = "已从曲库移除 \(selection.tracks.count) 首，原文件保留"
            return true
        } catch { self.error = error.localizedDescription; return false }
    }
    func reveal(_ selection: DesktopLibrarySelection) {
        do {
            let accesses = try selection.tracks.map { track -> (LocalLibraryFolderAccess, URL) in
                guard let folder = snapshot.folders.first(where: { $0.id == track.folderID }) else { throw LocalLibraryError.invalidState }
                let access = try LocalLibraryFolderAccess.resolve(folder)
                return (access, access.url.appending(path: track.relativePath))
            }
            NSWorkspace.shared.activateFileViewerSelecting(accesses.map(\.1))
            withExtendedLifetime(accesses) {}
        } catch { self.error = error.localizedDescription }
    }
}
