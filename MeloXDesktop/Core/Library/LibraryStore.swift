import Foundation
import Observation

@MainActor
@Observable
final class LibraryStore {
    private(set) var profile: AccountProfile?
    private(set) var accountDetail: AccountDetail?
    private(set) var favoriteSongs: [Song] = []
    private(set) var favoritePlaylists: [Playlist] = []
    private(set) var favoriteAlbums: [Album] = []
    private(set) var favoriteArtists: [Artist] = []
    private(set) var subscribedPodcasts: [Podcast] = []
    private(set) var recentSongs: [Song] = []
    private(set) var likedPlaylistID: Int?
    private(set) var favoriteSongTotalCount = 0
    private(set) var favoriteSongsNextOffset = 0
    private(set) var isLoadingMoreFavoriteSongs = false
    private(set) var favoriteSongsLoadMoreError: String?
    private(set) var subscribedPodcastTotalCount = 0
    private(set) var subscribedPodcastsNextOffset = 0
    private(set) var hasMoreSubscribedPodcasts = false
    private(set) var isLoadingMoreSubscribedPodcasts = false
    private(set) var subscribedPodcastsLoadMoreError: String?
    private(set) var phase: LoadingPhase = .loaded
    private(set) var errorMessage: String?
    private(set) var operationErrorMessage: String?
    private(set) var songFavoritesRevision = 0
    private var hasLoadedSongFavorites = false
    private var songFavoriteWrites: [Int: UUID] = [:]

    @ObservationIgnored
    private let api: NeteaseAPI

    @ObservationIgnored
    private let settings: AppSettings

    @ObservationIgnored
    private var loadedCookie: String?

    @ObservationIgnored
    private var accountCookie: String?
    @ObservationIgnored private var accountGeneration = UUID()
    @ObservationIgnored private var activeLoads: [AccountCollection: Task<Void, Never>] = [:]
    @ObservationIgnored private var loadedCollections: Set<AccountCollection> = []
    @ObservationIgnored private var collectionFailures: [AccountCollection: String] = [:]
    @ObservationIgnored private var refreshingCallers = 0

    nonisolated enum AccountCollection: CaseIterable, Hashable, Sendable {
        case profile, playlists, songs, albums, artists, podcasts, history, accountDetail
        static let basics: Set<Self> = [.profile, .playlists, .songs]
    }

    @ObservationIgnored
    private var favoriteSongIDs: [Int] = []

    @ObservationIgnored
    private var additionalFavoriteSummaries: [Int: LocalCloudSong] = [:]

    private var favoriteSongIDSet: Set<Int> = []

    @ObservationIgnored
    private let favoriteSongPageSize = 100

    @ObservationIgnored
    private var favoriteSongPageLoadTask: Task<Void, Never>?

    @ObservationIgnored
    private var favoriteSongPageLoadID: UUID?

    @ObservationIgnored
    private let subscribedPodcastPageSize = 50

    @ObservationIgnored
    private var subscribedPodcastPageLoadTask: Task<Void, Never>?

    @ObservationIgnored
    private var subscribedPodcastPageLoadID: UUID?

    init(api: NeteaseAPI, settings: AppSettings) {
        self.api = api
        self.settings = settings
    }

    var isLoggedIn: Bool {
        !settings.cookie.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var ownedPlaylists: [Playlist] {
        guard let userID = profile?.id else { return [] }
        return favoritePlaylists.filter { $0.creator?.userID == userID }
    }

    var hasMoreFavoriteSongs: Bool {
        favoriteSongsNextOffset < favoriteSongTotalCount
    }

    var canStartHeartMode: Bool {
        likedPlaylistID != nil && favoriteSongTotalCount > 0
    }

    func randomHeartModeSeedSongID() -> Int? {
        favoriteSongIDs.randomElement()
    }

    func contains(song: Song) -> Bool {
        favoriteSongIDSet.contains(song.id)
    }

    var cloudFavoriteAccountID: Int? {
        let cookie = settings.cookie.trimmingCharacters(in: .whitespacesAndNewlines)
        return !cookie.isEmpty && loadedCookie == cookie ? profile?.id : nil
    }

    /// Local matching needs only names and durations. The favorites browser owns its pages of full songs.
    func cloudSongFavorites(refresh shouldRefresh: Bool) async throws -> (Int, Set<Int>, [LocalCloudSong]) {
        guard isLoggedIn else { throw LocalCloudFavoriteError.loginRequired }
        if cloudFavoriteAccountID == nil || !hasLoadedSongFavorites { await refresh(including: []) }
        let cookie = settings.cookie.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let userID = cloudFavoriteAccountID else { throw LocalCloudFavoriteError.loginRequired }
        func validate(revision: Int) throws {
            try Task.checkCancellation()
            guard cloudFavoriteAccountID == userID,
                  settings.cookie.trimmingCharacters(in: .whitespacesAndNewlines) == cookie else {
                throw LocalCloudFavoriteError.accountChanged
            }
            guard songFavoritesRevision == revision else { throw LocalLibraryError.conflict }
        }
        if shouldRefresh || !hasLoadedSongFavorites {
            let revision = songFavoritesRevision
            let ids = try await api.likedSongIDs(userID: userID, likedPlaylistID: likedPlaylistID)
            try validate(revision: revision)
            if ids != favoriteSongIDs {
                let page = try await api.songDetailsPage(ids: ids, offset: 0, limit: favoriteSongPageSize)
                try validate(revision: revision)
                favoriteSongIDs = ids; favoriteSongIDSet = Set(ids)
                additionalFavoriteSummaries = additionalFavoriteSummaries.filter { favoriteSongIDSet.contains($0.key) }
                favoriteSongTotalCount = ids.count; favoriteSongs = page.songs
                favoriteSongsNextOffset = page.nextOffset
                songFavoritesRevision += 1
            }
            hasLoadedSongFavorites = true
        }
        let revision = songFavoritesRevision
        if let favoriteSongPageLoadTask { await favoriteSongPageLoadTask.value }
        try validate(revision: revision)
        let ids = favoriteSongIDs
        var summaries = additionalFavoriteSummaries
        for song in favoriteSongs where song.id > 0 {
            summaries[song.id] = LocalCloudSong(song: song)
        }
        let missingIDs = ids.filter { $0 > 0 && summaries[$0] == nil }
        for offset in stride(from: 0, to: missingIDs.count, by: favoriteSongPageSize) {
            let page = try await api.songDetailsPage(ids: missingIDs, offset: offset, limit: favoriteSongPageSize)
            try validate(revision: revision)
            for song in page.songs {
                summaries[song.id] = LocalCloudSong(song: song)
            }
        }
        try validate(revision: revision)
        let result = ids.compactMap { summaries[$0] }
        // Subsequent syncs can reuse the summaries outside the loaded browser pages.
        for song in favoriteSongs { summaries.removeValue(forKey: song.id) }
        additionalFavoriteSummaries = summaries
        return (userID, favoriteSongIDSet, result)
    }

    func setCloudSongFavorite(_ song: Song, enabled: Bool) async throws {
        guard isLoggedIn, song.id > 0 else { throw LocalCloudFavoriteError.loginRequired }
        guard songFavoriteWrites[song.id] == nil else { throw LocalLibraryError.conflict }
        let token = UUID()
        songFavoriteWrites[song.id] = token
        defer { if songFavoriteWrites[song.id] == token { songFavoriteWrites[song.id] = nil } }
        let cookie = settings.cookie.trimmingCharacters(in: .whitespacesAndNewlines)
        try await api.setSongLiked(id: song.id, isLiked: enabled)
        guard settings.cookie.trimmingCharacters(in: .whitespacesAndNewlines) == cookie else {
            throw LocalCloudFavoriteError.accountChanged
        }
        setLocalSong(song, isLiked: enabled)
        songFavoritesRevision += 1
    }

    func contains(playlist: Playlist) -> Bool {
        favoritePlaylists.contains { $0.id == playlist.id }
    }

    func contains(album: Album) -> Bool {
        favoriteAlbums.contains { $0.id == album.id }
    }

    func contains(artist: Artist) -> Bool {
        favoriteArtists.contains { $0.id == artist.id }
    }

    func contains(podcast: Podcast) -> Bool {
        subscribedPodcasts.contains { $0.id == podcast.id }
    }

    func recordRecentlyPlayed(_ song: Song) {
        guard settings.isContentFeatureEnabled(.listeningHistory) else {
            return
        }
        recentSongs.removeAll { $0.id == song.id }
        recentSongs.insert(song, at: 0)
        if recentSongs.count > 100 {
            recentSongs.removeLast(recentSongs.count - 100)
        }
    }

    func canUnsubscribe(_ playlist: Playlist) -> Bool {
        playlist.creator?.userID != profile?.id
    }

    func refresh(force: Bool = false,
                 including collections: Set<AccountCollection> = Set(AccountCollection.allCases)) async {
        let cookie = settings.cookie.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cookie.isEmpty else {
            if accountCookie != nil { clearAccountData() }
            return
        }
        if cookie != accountCookie {
            clearAccountData()
            accountCookie = cookie
        }
        var requested = AccountCollection.basics.union(collections)
        if !settings.isContentFeatureEnabled(.podcasts) { requested.remove(.podcasts) }
        if !settings.isContentFeatureEnabled(.listeningHistory) { requested.remove(.history) }
        guard force || !requested.isSubset(of: loadedCollections) || !activeLoads.isEmpty else { return }

        let generation = accountGeneration
        refreshingCallers += 1
        phase = .loading
        defer {
            if accountGeneration == generation {
                refreshingCallers -= 1
                if refreshingCallers == 0 { finishRefresh() }
            }
        }
        // Every consumer waits for its own collections. Overlapping calls share each in-flight request.
        for collection in AccountCollection.allCases where requested.contains(collection) {
            guard accountGeneration == generation, !Task.isCancelled else { return }
            if let active = activeLoads[collection] {
                await active.value
            } else if force || !loadedCollections.contains(collection) {
                let task = Task {
                    await load(collection, cookie: cookie, generation: generation)
                }
                activeLoads[collection] = task
                await task.value
            }
            if collection == .profile && profile == nil { return }
        }
    }

    private func load(_ collection: AccountCollection, cookie: String, generation: UUID) async {
        func validate() throws {
            try Task.checkCancellation()
            guard accountGeneration == generation,
                  settings.cookie.trimmingCharacters(in: .whitespacesAndNewlines) == cookie else {
                throw CancellationError()
            }
        }
        defer {
            if accountGeneration == generation { activeLoads[collection] = nil }
        }
        do {
            try validate()
            switch collection {
            case .profile:
                let result = try await api.accountProfile()
                try validate()
                profile = result
                loadedCookie = cookie
            case .playlists:
                guard let userID = profile?.id else { return }
                let playlists = try await api.userPlaylists(userID: userID)
                try validate()
                likedPlaylistID = playlists.first?.id
                favoritePlaylists = Array(playlists.dropFirst())
            case .songs:
                guard let userID = profile?.id else { return }
                let revision = songFavoritesRevision
                let ids = try await api.likedSongIDs(userID: userID, likedPlaylistID: likedPlaylistID)
                try validate()
                let page = try await api.songDetailsPage(ids: ids, offset: 0, limit: favoriteSongPageSize)
                try validate()
                guard songFavoritesRevision == revision else { return }
                favoriteSongIDs = ids
                favoriteSongIDSet = Set(ids)
                additionalFavoriteSummaries = [:]
                favoriteSongTotalCount = ids.count
                favoriteSongs = page.songs
                favoriteSongsNextOffset = page.nextOffset
                favoriteSongsLoadMoreError = nil
                songFavoritesRevision += 1
                hasLoadedSongFavorites = true
            case .albums:
                let albums = try await api.subscribedAlbums()
                try validate()
                favoriteAlbums = albums
            case .artists:
                let artists = try await api.subscribedArtists()
                try validate()
                favoriteArtists = artists
            case .podcasts:
                let page = try await api.subscribedPodcasts(limit: subscribedPodcastPageSize)
                try validate()
                subscribedPodcasts = normalizedSubscribedPodcasts(page.podcasts)
                subscribedPodcastTotalCount = max(page.totalCount ?? subscribedPodcasts.count, subscribedPodcasts.count)
                subscribedPodcastsNextOffset = page.podcasts.count
                hasMoreSubscribedPodcasts = page.hasMore
                subscribedPodcastsLoadMoreError = nil
            case .history:
                let remote = try await api.recentSongs()
                try validate()
                if loadedCollections.contains(.history) {
                    recentSongs = remote
                } else {
                    // Local playback may have progressed before the first visit to history.
                    let localIDs = Set(recentSongs.map(\.id))
                    recentSongs = Array((recentSongs + remote.filter { !localIDs.contains($0.id) }).prefix(100))
                }
            case .accountDetail:
                guard let userID = profile?.id else { return }
                let detail = try await api.userDetail(userID: userID)
                try validate()
                accountDetail = detail
                profile = detail.profile
            }
            collectionFailures[collection] = nil
            loadedCollections.insert(collection)
        } catch {
            guard (try? validate()) != nil, !(error is CancellationError) else { return }
            if collection == .profile, case APIError.notLoggedIn = error {
                settings.clearAccount()
                clearAccountData()
                return
            }
            let key: String
            switch collection {
            case .profile: key = "ui.library.error.account_refresh"
            case .playlists: key = "ui.library.error.playlists"
            case .songs: key = "ui.library.error.favorite_songs"
            case .albums: key = "ui.desktop.library.error.favorite_albums"
            case .artists: key = "ui.desktop.library.error.favorite_artists"
            case .podcasts: key = "ui.library.error.subscribed_podcasts"
            case .history: key = "ui.library.error.history"
            case .accountDetail: return // The basic profile remains available.
            }
            collectionFailures[collection] = L10n.format(key, error.localizedDescription)
        }
    }

    private func finishRefresh() {
        if profile == nil, let failure = collectionFailures[.profile] {
            phase = .failed(failure)
            errorMessage = failure
            return
        }
        phase = .loaded
        let failures = AccountCollection.allCases.compactMap { collectionFailures[$0] }
        errorMessage = failures.isEmpty ? nil : L10n.format("ui.library.error.partial", failures.joined(separator: "\n"))
    }

    @ObservationIgnored private var browsingVisible = true

    func setBrowsingVisible(_ visible: Bool) {
        browsingVisible = visible
        guard !visible, favoriteSongsNextOffset > favoriteSongPageSize else { return }
        let firstPage = Set(favoriteSongIDs.prefix(favoriteSongPageSize))
        favoriteSongs = favoriteSongs.filter { firstPage.contains($0.id) }
        favoriteSongsNextOffset = firstPage.count
    }

    func loadMoreFavoriteSongs() async {
        guard browsingVisible else { return }
        if let favoriteSongPageLoadTask {
            await favoriteSongPageLoadTask.value
            return
        }

        guard hasMoreFavoriteSongs else { return }

        let requestedOffset = favoriteSongsNextOffset
        let requestedIDs = favoriteSongIDs
        let loadID = UUID()
        let loadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.loadFavoriteSongsPage(
                ids: requestedIDs,
                offset: requestedOffset
            )
        }
        favoriteSongPageLoadID = loadID
        favoriteSongPageLoadTask = loadTask

        await loadTask.value

        guard favoriteSongPageLoadID == loadID else { return }
        favoriteSongPageLoadTask = nil
        favoriteSongPageLoadID = nil
    }

    func loadFavoriteSongForLocation(_ songID: Int) async -> Bool {
        if favoriteSongs.contains(where: { $0.id == songID }) { return true }
        let requestedIDs = favoriteSongIDs
        guard let index = requestedIDs.firstIndex(of: songID) else { return false }

        while favoriteSongsNextOffset <= index, hasMoreFavoriteSongs {
            guard !Task.isCancelled else { return false }
            let previousOffset = favoriteSongsNextOffset
            await loadMoreFavoriteSongs()
            guard !Task.isCancelled,
                  favoriteSongIDs == requestedIDs,
                  favoriteSongsNextOffset > previousOffset else { return false }
        }
        return favoriteSongs.contains(where: { $0.id == songID })
    }

    func loadRemainingFavoriteSongs() async {
        while hasMoreFavoriteSongs {
            guard !Task.isCancelled else { return }
            let previousOffset = favoriteSongsNextOffset
            await loadMoreFavoriteSongs()
            guard favoriteSongsNextOffset > previousOffset else { return }
        }
    }

    func favoriteSongsForPlayback() async throws -> [Song] {
        if let favoriteSongPageLoadTask {
            await favoriteSongPageLoadTask.value
        }

        let requestedIDs = favoriteSongIDs
        let songs = try await api.songDetailsCollection(
            ids: requestedIDs,
            prefetched: favoriteSongs
        )
        try Task.checkCancellation()

        if browsingVisible, favoriteSongIDs == requestedIDs {
            favoriteSongs = songs
            additionalFavoriteSummaries = [:]
            favoriteSongsNextOffset = requestedIDs.count
            favoriteSongsLoadMoreError = nil
        }
        return songs
    }

    private func loadFavoriteSongsPage(
        ids requestedIDs: [Int],
        offset requestedOffset: Int
    ) async {
        isLoadingMoreFavoriteSongs = true
        favoriteSongsLoadMoreError = nil
        defer { isLoadingMoreFavoriteSongs = false }

        do {
            let page = try await api.songDetailsPage(
                ids: requestedIDs,
                offset: requestedOffset,
                limit: favoriteSongPageSize
            )
            try Task.checkCancellation()
            guard browsingVisible, favoriteSongIDs == requestedIDs,
                  favoriteSongsNextOffset == requestedOffset else {
                return
            }

            var loadedIDs = Set(favoriteSongs.map(\.id))
            favoriteSongs.append(
                contentsOf: page.songs.filter {
                    loadedIDs.insert($0.id).inserted
                }
            )
            for song in page.songs { additionalFavoriteSummaries.removeValue(forKey: song.id) }
            favoriteSongsNextOffset = page.nextOffset
        } catch is CancellationError {
            return
        } catch {
            favoriteSongsLoadMoreError = error.localizedDescription
        }
    }

    func loadMoreSubscribedPodcasts() async {
        guard settings.isContentFeatureEnabled(.podcasts) else { return }
        if let subscribedPodcastPageLoadTask {
            await subscribedPodcastPageLoadTask.value
            return
        }

        guard hasMoreSubscribedPodcasts else { return }

        let requestedOffset = subscribedPodcastsNextOffset
        let loadID = UUID()
        let loadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.loadSubscribedPodcastPage(
                offset: requestedOffset
            )
        }
        subscribedPodcastPageLoadID = loadID
        subscribedPodcastPageLoadTask = loadTask

        await loadTask.value

        guard subscribedPodcastPageLoadID == loadID else { return }
        subscribedPodcastPageLoadTask = nil
        subscribedPodcastPageLoadID = nil
    }

    func loadRemainingSubscribedPodcasts() async {
        while hasMoreSubscribedPodcasts {
            guard !Task.isCancelled else { return }
            let previousOffset = subscribedPodcastsNextOffset
            await loadMoreSubscribedPodcasts()
            guard subscribedPodcastsNextOffset > previousOffset else {
                return
            }
        }
    }

    private func loadSubscribedPodcastPage(
        offset requestedOffset: Int
    ) async {
        isLoadingMoreSubscribedPodcasts = true
        subscribedPodcastsLoadMoreError = nil
        defer { isLoadingMoreSubscribedPodcasts = false }

        do {
            let page = try await api.subscribedPodcasts(
                offset: requestedOffset,
                limit: subscribedPodcastPageSize
            )
            try Task.checkCancellation()
            guard subscribedPodcastsNextOffset == requestedOffset else {
                return
            }

            var loadedIDs = Set(subscribedPodcasts.map(\.id))
            subscribedPodcasts.append(
                contentsOf: normalizedSubscribedPodcasts(
                    page.podcasts
                ).filter {
                    loadedIDs.insert($0.id).inserted
                }
            )
            subscribedPodcastsNextOffset =
                requestedOffset + page.podcasts.count
            subscribedPodcastTotalCount = max(
                page.totalCount ?? subscribedPodcastTotalCount,
                subscribedPodcasts.count
            )
            hasMoreSubscribedPodcasts =
                page.hasMore && !page.podcasts.isEmpty
        } catch is CancellationError {
            return
        } catch {
            subscribedPodcastsLoadMoreError =
                error.localizedDescription
        }
    }

    func toggle(song: Song) {
        guard isLoggedIn else {
            operationErrorMessage = APIError.notLoggedIn.localizedDescription
            return
        }
        guard song.id > 0 else {
            operationErrorMessage = "请在本地曲库中关联网易云对应版本后同步收藏。"
            return
        }

        let wasLiked = contains(song: song)

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.setCloudSongFavorite(song, enabled: !wasLiked)
            } catch {
                self.operationErrorMessage = error.localizedDescription
            }
        }
    }

    func toggle(playlist: Playlist) {
        guard isLoggedIn else {
            operationErrorMessage = APIError.notLoggedIn.localizedDescription
            return
        }

        let wasSubscribed = contains(playlist: playlist)
        guard !wasSubscribed || canUnsubscribe(playlist) else { return }
        if wasSubscribed {
            favoritePlaylists.removeAll { $0.id == playlist.id }
        } else {
            var summary = playlist
            summary.tracks = []
            favoritePlaylists.insert(summary, at: 0)
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.api.setPlaylistSubscribed(
                    id: playlist.id,
                    isSubscribed: !wasSubscribed
                )
            } catch {
                if wasSubscribed {
                    self.favoritePlaylists.insert(playlist, at: 0)
                } else {
                    self.favoritePlaylists.removeAll { $0.id == playlist.id }
                }
                self.operationErrorMessage = error.localizedDescription
            }
        }
    }

    func setAlbumSubscribed(
        _ album: Album,
        isSubscribed: Bool
    ) async throws {
        guard isLoggedIn else { throw APIError.notLoggedIn }

        let previousAlbums = favoriteAlbums
        setLocalAlbum(album, isSubscribed: isSubscribed)
        do {
            try await api.setAlbumSubscribed(
                id: album.id,
                isSubscribed: isSubscribed
            )
        } catch {
            favoriteAlbums = previousAlbums
            throw error
        }
    }

    func setArtistFollowed(_ artist: Artist, isFollowed: Bool) async throws {
        guard isLoggedIn else { throw APIError.notLoggedIn }
        try await api.setArtistFollowed(id: artist.id, isFollowed: isFollowed)
        favoriteArtists.removeAll { $0.id == artist.id }
        if isFollowed {
            favoriteArtists.insert(artist, at: 0)
        }
    }

    func toggle(podcast: Podcast) {
        guard isLoggedIn else {
            operationErrorMessage = APIError.notLoggedIn.localizedDescription
            return
        }

        let desiredState = !contains(podcast: podcast)
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.setPodcastSubscribed(
                    podcast,
                    isSubscribed: desiredState
                )
            } catch is CancellationError {
                return
            } catch {
                self.operationErrorMessage = error.localizedDescription
            }
        }
    }

    func setPodcastSubscribed(
        _ podcast: Podcast,
        isSubscribed: Bool
    ) async throws {
        guard isLoggedIn else { throw APIError.notLoggedIn }

        let previousPodcasts = subscribedPodcasts
        let previousTotalCount = subscribedPodcastTotalCount
        let previousNextOffset = subscribedPodcastsNextOffset
        let previousHasMore = hasMoreSubscribedPodcasts
        setLocalPodcast(podcast, isSubscribed: isSubscribed)

        do {
            try await api.setPodcastSubscribed(
                id: podcast.id,
                isSubscribed: isSubscribed
            )
        } catch {
            subscribedPodcasts = previousPodcasts
            subscribedPodcastTotalCount = previousTotalCount
            subscribedPodcastsNextOffset = previousNextOffset
            hasMoreSubscribedPodcasts = previousHasMore
            throw error
        }
    }

    @ObservationIgnored var isSavingPlaylistOrder = false

    var playlistOrderUserID: Int? {
        guard isLoggedIn, loadedCookie == settings.cookie.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        return profile?.id
    }

    func applyPlaylistOrder(_ playlists: [Playlist]) async {
        favoritePlaylists = playlists
    }

    func canDelete(_ playlist: Playlist) -> Bool {
        guard isLoggedIn, let userID = profile?.id else { return false }
        return playlist.creator?.userID == userID && playlist.id != likedPlaylistID
    }

    func deletePlaylist(_ playlist: Playlist) async throws {
        guard isLoggedIn else { throw APIError.notLoggedIn }
        guard canDelete(playlist) else { throw LibraryOperationError.playlistIsNotOwned }
        try await api.deletePlaylist(id: playlist.id)
        favoritePlaylists.removeAll { $0.id == playlist.id }
    }

    func createPlaylist(name: String, isPrivate: Bool) async throws {
        guard isLoggedIn, let profile else { throw APIError.notLoggedIn }
        let created = try await api.createPlaylist(name: name, isPrivate: isPrivate)
        let summary = Playlist(
            id: created.id,
            name: created.name,
            coverURLString: created.coverURLString,
            creator: UserSummary(userID: profile.id, nickname: profile.nickname)
        )
        favoritePlaylists.insert(summary, at: 0)
    }

    func remove(song: Song, from playlist: Playlist) async throws {
        guard isLoggedIn else { throw APIError.notLoggedIn }
        guard canDelete(playlist) else { throw LibraryOperationError.playlistIsNotOwned }
        try await api.removeSong(id: song.id, fromPlaylistID: playlist.id)
        if let index = favoritePlaylists.firstIndex(where: { $0.id == playlist.id }) {
            favoritePlaylists[index].removeSong(id: song.id)
        }
    }

    func add(song: Song, to playlist: Playlist) async throws {
        guard isLoggedIn else { throw APIError.notLoggedIn }
        guard playlist.creator?.userID == profile?.id else {
            throw LibraryOperationError.playlistIsNotOwned
        }
        try await api.addSong(id: song.id, toPlaylistID: playlist.id)
    }

    func clearAccountData() {
        for task in activeLoads.values { task.cancel() }
        activeLoads = [:]
        loadedCollections = []
        collectionFailures = [:]
        refreshingCallers = 0
        accountCookie = nil
        accountGeneration = UUID()
        loadedCookie = nil
        clearRemoteContent()
        phase = .loaded
        errorMessage = nil
        operationErrorMessage = nil
    }

    func clearError() {
        errorMessage = nil
    }

    func clearOperationError() {
        operationErrorMessage = nil
    }

    private func clearRemoteContent() {
        favoriteSongPageLoadTask?.cancel()
        favoriteSongPageLoadTask = nil
        favoriteSongPageLoadID = nil
        subscribedPodcastPageLoadTask?.cancel()
        subscribedPodcastPageLoadTask = nil
        subscribedPodcastPageLoadID = nil
        profile = nil
        accountDetail = nil
        favoriteSongs = []
        favoritePlaylists = []
        favoriteAlbums = []
        favoriteArtists = []
        subscribedPodcasts = []
        recentSongs = []
        likedPlaylistID = nil
        favoriteSongIDs = []
        favoriteSongIDSet = []
        additionalFavoriteSummaries = [:]
        songFavoriteWrites = [:]
        songFavoritesRevision += 1
        hasLoadedSongFavorites = false
        favoriteSongTotalCount = 0
        favoriteSongsNextOffset = 0
        isLoadingMoreFavoriteSongs = false
        favoriteSongsLoadMoreError = nil
        subscribedPodcastTotalCount = 0
        subscribedPodcastsNextOffset = 0
        hasMoreSubscribedPodcasts = false
        isLoadingMoreSubscribedPodcasts = false
        subscribedPodcastsLoadMoreError = nil
    }

    private func setLocalSong(
        _ song: Song,
        isLiked: Bool
    ) {
        if let index = favoriteSongIDs.firstIndex(of: song.id) {
            favoriteSongIDs.remove(at: index)
            if index < favoriteSongsNextOffset {
                favoriteSongsNextOffset -= 1
            }
        }
        favoriteSongIDSet.remove(song.id)
        additionalFavoriteSummaries.removeValue(forKey: song.id)
        favoriteSongs.removeAll { $0.id == song.id }

        if isLiked {
            favoriteSongIDs.insert(song.id, at: 0)
            favoriteSongIDSet.insert(song.id)
            favoriteSongs.insert(song, at: 0)
            favoriteSongsNextOffset += 1
        }
        favoriteSongTotalCount = favoriteSongIDs.count
    }

    private func setLocalAlbum(
        _ album: Album,
        isSubscribed: Bool
    ) {
        favoriteAlbums.removeAll { $0.id == album.id }
        if isSubscribed {
            favoriteAlbums.insert(album, at: 0)
        }
    }

    private func setLocalPodcast(
        _ podcast: Podcast,
        isSubscribed: Bool
    ) {
        let wasSubscribed =
            contains(podcast: podcast) || podcast.isSubscribed
        subscribedPodcasts.removeAll { $0.id == podcast.id }

        if isSubscribed {
            var summary = podcast
            summary.isSubscribed = true
            subscribedPodcasts.insert(summary, at: 0)
        }

        if wasSubscribed != isSubscribed {
            subscribedPodcastTotalCount += isSubscribed ? 1 : -1
        }
        subscribedPodcastTotalCount = max(
            subscribedPodcastTotalCount,
            subscribedPodcasts.count
        )
        subscribedPodcastsNextOffset = subscribedPodcasts.count
        hasMoreSubscribedPodcasts =
            subscribedPodcastsNextOffset < subscribedPodcastTotalCount
    }

    private func normalizedSubscribedPodcasts(
        _ podcasts: [Podcast]
    ) -> [Podcast] {
        var identifiers = Set<Int>()
        return podcasts.compactMap { podcast in
            guard podcast.id > 0,
                  identifiers.insert(podcast.id).inserted else {
                return nil
            }
            var subscribedPodcast = podcast
            subscribedPodcast.isSubscribed = true
            return subscribedPodcast
        }
    }
}

private enum LibraryOperationError: LocalizedError {
    case playlistIsNotOwned

    var errorDescription: String? {
        switch self {
        case .playlistIsNotOwned:
            L10n.string("ui.library.error.owned_playlist_only")
        }
    }
}
