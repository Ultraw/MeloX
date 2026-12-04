import Foundation
import Observation

@MainActor @Observable final class DesktopCloudFavoriteController {
    struct Match: Identifiable {
        let id = UUID()
        let track: LocalTrack
        let candidates: [LocalCloudSong]
        let enabled: Bool
        let account: LocalCloudAccount
    }
    private let store: LocalLibraryStore
    private let bridge: LocalCloudFavoriteBridge
    private let remote: any LocalCloudFavoriteRemote
    private let changed: () async -> Void
    private var lastAttempt = Date.distantPast
    private var lastAccount: LocalCloudAccount?
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []
    private(set) var working = false
    private(set) var matches: [Match] = []
    private(set) var status = "网易云收藏待同步"
    private(set) var statusDetail = ""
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
        guard force || remoteChanged || expired || account != lastAccount else { return lastAccount != nil }
        lastAttempt = Date()
        do {
            let snapshot = try await bridge.refresh(force: force || expired || account != lastAccount)
            lastAccount = snapshot.account
            status = "网易云收藏已同步"; statusDetail = "已关联曲目与当前账号的“我喜欢的音乐”一致；未关联曲目保留本地状态。"
            await changed()
            return true
        } catch is CancellationError { return false }
        catch {
            lastAccount = nil
            status = account == nil ? "登录后同步网易云收藏" : "网易云收藏同步待重试"
            statusDetail = error.localizedDescription
            return false
        }
    }
    private func finishWork() {
        working = false
        let waiters = idleWaiters
        idleWaiters = []
        for waiter in waiters { waiter.resume() }
    }
    func toggle(_ tracks: [LocalTrack], enabled: Bool) async throws {
        guard !working, matches.isEmpty else { throw LocalLibraryError.conflict }
        working = true
        defer { finishWork() }
        // Refresh first, so a newly selected account cannot inherit a stale heart.
        let snapshot = try await bridge.refresh(force: true)
        lastAccount = snapshot.account
        await changed()
        var unresolved: [Match] = []
        var failures: [String] = []
        for track in tracks {
            do {
                let state = await store.snapshot()
                let saved = state.userContent.cloudSongs[track.id].flatMap { $0.matches(track) ? $0.song : nil }
                let candidates = try await bridge.candidates(for: track)
                if let song = saved ?? LocalCloudSongMatcher.uniqueMatch(track, candidates: candidates) {
                    try await bridge.set(song, for: track, enabled: enabled, account: snapshot.account)
                } else {
                    unresolved.append(.init(track: track, candidates: candidates, enabled: enabled, account: snapshot.account))
                }
            } catch { failures.append(track.title + "：" + error.localizedDescription) }
        }
        matches = unresolved
        await changed()
        status = matches.isEmpty ? "网易云收藏已同步" : "选择网易云对应版本后同步"
        if !failures.isEmpty {
            status = "网易云收藏同步待重试"; statusDetail = failures.joined(separator: "\n")
            throw LocalCloudFavoriteError.operationFailed(statusDetail)
        }
    }
    func search(_ query: String, for match: Match) async throws -> [LocalCloudSong] {
        guard await remote.account() == match.account else { throw LocalCloudFavoriteError.accountChanged }
        return try await remote.search(query)
    }
    func confirm(_ song: LocalCloudSong, match: Match) async throws {
        guard !working, matches.first?.id == match.id else { throw LocalLibraryError.conflict }
        working = true; defer { finishWork() }
        try await bridge.set(song, for: match.track, enabled: match.enabled, account: match.account)
        matches.removeFirst()
        status = matches.isEmpty ? "网易云收藏已同步" : "选择网易云对应版本后同步"
        await changed()
    }
    func cancelMatching() { if !working { matches = [] } }
    func hint(for track: LocalTrack, state: LocalLibraryState) -> String {
        guard let link = state.userContent.cloudSongs[track.id], link.matches(track) else {
            return "未关联网易云版本，点击后匹配；已有本地收藏会保留到确认同步。"
        }
        return lastAccount == nil ? "网易云收藏待同步" : "与网易云“我喜欢的音乐”同步"
    }
}
