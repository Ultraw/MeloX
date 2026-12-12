import Foundation
import Observation

@MainActor @Observable final class DesktopCloudFavoriteController {
    private let store: LocalLibraryStore
    private let bridge: LocalCloudFavoriteBridge
    private let remote: any LocalCloudFavoriteRemote
    private let changed: () async -> Void
    private var lastAttempt = Date.distantPast
    private var lastAccount: LocalCloudAccount?
    private var lastAttemptedAccount: LocalCloudAccount?
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []
    private(set) var working = false
    private(set) var status = "网易云收藏待同步"
    private(set) var statusDetail = ""
    private(set) var latestReport: LocalLibraryRefreshReport.Cloud?
    init(store: LocalLibraryStore, remote: any LocalCloudFavoriteRemote, changed: @escaping () async -> Void) {
        self.store = store; self.remote = remote; self.changed = changed
        bridge = .init(store: store, remote: remote)
    }
    @discardableResult
    func sync(force: Bool = false, remoteChanged: Bool = false) async -> Bool {
        if force {
            while working { await withCheckedContinuation { idleWaiters.append($0) } }
        } else if working { return false }
        guard !Task.isCancelled else { return false }
        // Reserve before awaiting the remote port so callers cannot pass the idle check together.
        working = true
        defer { finishWork() }
        let account = await remote.account()
        let expired = Date().timeIntervalSince(lastAttempt) >= 60
        guard force || remoteChanged || expired || account != lastAttemptedAccount else { return lastAccount != nil }
        await store.beginFullCatalogJob()
        defer { Task { await store.endFullCatalogJob() } }
        lastAttempt = Date()
        lastAttemptedAccount = account
        do {
            let before = LocalLibraryRefreshReport.CloudCounts(await store.snapshot())
            let snapshot = try await bridge.refresh(force: force || expired || account != lastAccount)
            let after = LocalLibraryRefreshReport.CloudCounts(await store.snapshot())
            let report = LocalLibraryRefreshReport.cloudSummary(snapshot, before: before, after: after)
            latestReport = report
            try await store.saveCloudReport(report)
            lastAccount = snapshot.account
            status = "网易云收藏已同步"; statusDetail = "已关联曲目与当前账号的“我喜欢的音乐”一致；未关联曲目保留本地状态。"
            await changed()
            return true
        } catch is CancellationError { return false }
        catch {
            lastAccount = nil
            status = account == nil ? "登录后同步网易云收藏" : "网易云收藏同步待重试"
            statusDetail = error.localizedDescription
            let report = LocalLibraryRefreshReport.Cloud(completed: false, note: account == nil ? "未登录网易云，收藏仅保存在本地。" : nil,
                issues: account == nil ? [] : [.init(path: "网易云收藏", message: error.localizedDescription)])
            latestReport = report
            try? await store.saveCloudReport(report)
            await changed()
            return false
        }
    }
    private func finishWork() {
        working = false
        let waiters = idleWaiters
        idleWaiters = []
        for waiter in waiters { waiter.resume() }
    }
    /// Local persistence has already succeeded; association and cloud writes are optional.
    func syncLocalChoices(_ tracks: [LocalTrack], enabled: Bool) async {
        while working { await withCheckedContinuation { idleWaiters.append($0) } }
        guard !Task.isCancelled else { return }
        working = true
        defer { finishWork() }
        guard let account = await remote.account() else { return }
        await store.beginFullCatalogJob()
        defer { Task { await store.endFullCatalogJob() } }
        var skipped = false
        var failures: [LocalLibraryIssue] = []
        for track in tracks {
            do {
                let state = await store.snapshot()
                // Ignore queued choices superseded by a newer click.
                guard state.userContent.localFavoriteChoices[track.id] == enabled else { continue }
                let saved = state.userContent.cloudSongs[track.id].flatMap { $0.matches(track) ? $0.song : nil }
                let song: LocalCloudSong?
                if let saved { song = saved }
                else {
                    let candidates = try await bridge.candidates(for: track)
                    song = LocalCloudSongMatcher.uniqueMatch(track, candidates: candidates)
                }
                guard let song else { skipped = true; continue }
                let latest = await store.snapshot()
                guard latest.userContent.localFavoriteChoices[track.id] == enabled else { continue }
                try await bridge.set(song, for: track, enabled: enabled, account: account)
            } catch { failures.append(.init(path: [track.title, track.artist].compactMap { $0 }.joined(separator: " · "), message: error.localizedDescription)) }
        }
        if skipped || !failures.isEmpty {
            status = "本地收藏已保存"
            statusDetail = failures.isEmpty ? "没有确定匹配的曲目仅保存在本地，无需关联。" : "网易云暂未同步，本地收藏保留：" + failures.map { "\($0.path)：\($0.message)" }.joined(separator: "；")
        } else {
            lastAccount = account
            status = "网易云收藏已同步"
            statusDetail = "已匹配曲目已同步；无匹配的曲目只保存在本地。"
        }
        var report = latestReport ?? .init(completed: false)
        report.date = Date()
        report.issues = failures
        report.note = skipped ? "没有确定匹配的曲目仅保存在本地，无需手动关联。" : nil
        latestReport = report
        try? await store.saveCloudReport(report)
        await changed()
    }
    func hint(for track: LocalTrack, state: LocalLibraryState) -> String {
        guard let link = state.userContent.cloudSongs[track.id], link.matches(track) else {
            return "本地收藏；能自动匹配网易云时同步，无需手动关联。"
        }
        if state.userContent.localFavoriteChoices[track.id] != nil { return "本地已保存，网易云尚未同步" }
        return lastAccount == nil ? "本地收藏；网易云暂未同步" : "与网易云“我喜欢的音乐”同步"
    }
}
