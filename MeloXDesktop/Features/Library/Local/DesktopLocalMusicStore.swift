import Foundation
import Observation

@MainActor @Observable
final class DesktopLocalMusicStore {
    let library: LocalMusicLibrary
    private(set) var tracks: [LocalMusicTrack] = []
    private(set) var isBusy = false
    private(set) var activity = ""
    private(set) var scanIssues: [LocalMusicScanIssue] = []
    var errorMessage: String?

    init(library: LocalMusicLibrary = .shared) { self.library = library }

    func load() async {
        do {
            tracks = try await library.tracks()
            scanIssues = try await library.scanIssues()
        }
        catch { errorMessage = error.localizedDescription }
    }
    func importFiles(_ urls: [URL], folder: Bool) async {
        guard !isBusy else { return }
        isBusy = true
        var failures: [String] = []
        for (offset, url) in urls.enumerated() {
            activity = folder ? "正在扫描 \(url.lastPathComponent)…" : "正在导入 \(offset + 1) / \(urls.count)…"
            do {
                if folder {
                    try await library.scan(url, refreshMetadata: true) { count, name in
                        await MainActor.run { self.activity = "已扫描 \(count) 首 · \(name)" }
                    }
                }
                else { try await library.importFile(url) }
            } catch { failures.append("\(url.lastPathComponent)：\(error.localizedDescription)") }
        }
        await load()
        isBusy = false
        activity = ""
        if !failures.isEmpty { errorMessage = failures.prefix(5).joined(separator: "\n") }
    }
    func refresh() async {
        guard !isBusy else { return }
        isBusy = true
        activity = "正在更新标签与封面…"
        do { try await library.refresh() }
        catch { errorMessage = error.localizedDescription }
        await load()
        activity = ""
        isBusy = false
    }
    func setArtwork(_ url: URL, ids: Set<Int>) async {
        guard !isBusy else { return }
        isBusy = true
        activity = "正在保存封面…"
        do { try await library.setArtwork(url, for: ids) }
        catch { errorMessage = error.localizedDescription }
        await load()
        activity = ""
        isBusy = false
    }
    func importLyrics(_ url: URL, id: Int, handler: (URL, Int) async throws -> Void) async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        do { try await handler(url, id) }
        catch { errorMessage = error.localizedDescription }
    }
    func remove(_ ids: Set<Int>) async {
        guard !isBusy else { return }
        isBusy = true
        for id in ids {
            do { try await library.remove(id) }
            catch { errorMessage = error.localizedDescription }
        }
        await load()
        isBusy = false
    }
}
