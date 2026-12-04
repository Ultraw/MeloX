import Foundation
import Observation
import SwiftUI

@MainActor final class DesktopCloudFavoriteRemote: LocalCloudFavoriteRemote {
    private let api: NeteaseAPI
    private let library: LibraryStore
    private let settings: AppSettings
    private var cookie = ""
    private var session = UUID()
    private var songs: [Int: Song] = [:]
    init(api: NeteaseAPI, library: LibraryStore, settings: AppSettings) {
        self.api = api; self.library = library; self.settings = settings
    }
    @MainActor func account() async -> LocalCloudAccount? {
        let current = settings.cookie.trimmingCharacters(in: .whitespacesAndNewlines)
        if current != cookie { cookie = current; session = UUID(); songs = [:] }
        guard let userID = library.cloudFavoriteAccountID else { return nil }
        return .init(userID: userID, session: session)
    }
    @MainActor func favorites(refresh: Bool) async throws -> LocalCloudFavoriteSnapshot {
        let startingCookie = settings.cookie
        let (userID, ids, favorites) = try await library.cloudSongFavorites(refresh: refresh)
        guard startingCookie == settings.cookie, let account = await account(), account.userID == userID else {
            throw LocalCloudFavoriteError.accountChanged
        }
        for song in favorites { songs[song.id] = song }
        return .init(account: account, likedIDs: ids, songs: favorites.filter { $0.id > 0 }.map(Self.summary))
    }
    @MainActor func search(_ query: String) async throws -> [LocalCloudSong] {
        guard let initial = await account() else { throw LocalCloudFavoriteError.loginRequired }
        let result = try await api.search(query, kind: .songs, limit: 40)
        guard await account() == initial else { throw LocalCloudFavoriteError.accountChanged }
        let found = (result.songs ?? []).filter { $0.id > 0 && !$0.isPodcastProgram }
        for song in found { songs[song.id] = song }
        return found.map(Self.summary)
    }
    @MainActor func setFavorite(_ song: LocalCloudSong, enabled: Bool, account expected: LocalCloudAccount) async throws {
        guard await account() == expected else { throw LocalCloudFavoriteError.accountChanged }
        let target: Song
        if let cached = songs[song.id] { target = cached }
        else {
            guard let found = try await api.songDetails(ids: [song.id]).first(where: { $0.id == song.id }) else {
                throw LocalCloudFavoriteError.invalidSong
            }
            target = found
        }
        guard await account() == expected else { throw LocalCloudFavoriteError.accountChanged }
        try await library.setCloudSongFavorite(target, enabled: enabled)
    }
    private static func summary(_ song: Song) -> LocalCloudSong {
        .init(id: song.id, title: song.name, artists: song.artists.map(\.name), album: song.album?.name, durationMS: song.durationMS)
    }
}


struct DesktopCloudSongMatchSheet: View {
    let controller: DesktopCloudFavoriteController
    let match: DesktopCloudFavoriteController.Match
    @State private var query: String
    @State private var candidates: [LocalCloudSong]
    @State private var selectedID: Int?
    @State private var searching = false
    @State private var error: String?
    init(controller: DesktopCloudFavoriteController, match: DesktopCloudFavoriteController.Match) {
        self.controller = controller; self.match = match
        _query = State(initialValue: [match.track.title, match.track.artist].compactMap { $0 }.joined(separator: " "))
        _candidates = State(initialValue: match.candidates)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("选择网易云对应版本").font(.title2.bold())
            Text("本地：\(match.track.title) · \(match.track.artist ?? "未知歌手") · \(match.track.album ?? "未知专辑")")
                .font(.callout).foregroundStyle(.secondary)
            Text("选定后\(match.enabled ? "收藏到" : "取消")网易云“我喜欢的音乐”，并保存关联。")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                TextField("搜索歌名和歌手", text: $query).onSubmit { search() }
                Button("搜索") { search() }.disabled(searching || query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            List(candidates, selection: $selectedID) { song in
                VStack(alignment: .leading, spacing: 4) {
                    Text(song.title).font(.headline)
                    Text([song.artists.joined(separator: " / "), song.album,
                          String(format: "%d:%02d", song.durationMS / 60000, song.durationMS / 1000 % 60)]
                        .compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                }.padding(.vertical, 4).tag(song.id)
            }.overlay { if candidates.isEmpty && !searching { Text("没有找到对应版本，请调整关键词搜索。").foregroundStyle(.secondary) } }
            if let error { Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled) }
            HStack {
                Button("取消") { controller.cancelMatching() }.keyboardShortcut(.cancelAction)
                Spacer()
                if searching || controller.working { ProgressView().controlSize(.small) }
                Button("关联并同步收藏") {
                    guard let song = candidates.first(where: { $0.id == selectedID }) else { return }
                    Task { do { try await controller.confirm(song, match: match) } catch { self.error = error.localizedDescription } }
                }.keyboardShortcut(.defaultAction).disabled(selectedID == nil || searching || controller.working)
            }
        }.padding(24).frame(width: 600, height: 470)
            .interactiveDismissDisabled(controller.working)
    }
    private func search() {
        guard !searching else { return }
        searching = true; error = nil; selectedID = nil
        Task {
            defer { searching = false }
            do { candidates = try await controller.search(query, for: match) }
            catch { self.error = error.localizedDescription }
        }
    }
}
