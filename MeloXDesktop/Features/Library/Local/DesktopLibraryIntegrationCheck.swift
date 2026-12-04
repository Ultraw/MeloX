#if DEBUG
import Foundation

/// Opt-in integration harness inside the real client. It exercises APIs, not UI acceptance.
@MainActor enum DesktopLibraryIntegrationCheck {
    static func run(model: DesktopAppModel) async {
        if CommandLine.arguments.contains("--verify-empty-local-queue"), Bundle.main.bundleIdentifier == "local.megatron.MeloX.phase2check" {
            await verifyEmptyQueue(model: model)
            return
        }
        guard let flag = CommandLine.arguments.firstIndex(of: "--verify-local-library"),
              CommandLine.arguments.indices.contains(flag + 1),
              Bundle.main.bundleIdentifier == "local.megatron.MeloX.phase2check" else { return }
        let root = LocalLibraryRuntime.shared.legacyRoot
        let reportURL = root.appending(path: "engine-verification.json")
        var report: [String: Any] = ["scope": "real client API integration; native UI not verified", "status": "running"]
        func save(_ stage: String) {
            report["stage"] = stage
            try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: reportURL, options: .atomic)
        }
        func require(_ condition: Bool, _ message: String) throws {
            guard condition else { throw NSError(domain: "LocalLibraryVerification", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
        }
        func wait(seconds: Double, until condition: () -> Bool) async -> Bool {
            let deadline = Date().addingTimeInterval(seconds)
            while Date() < deadline {
                if condition() { return true }
                try? await Task.sleep(for: .milliseconds(100))
            }
            return condition()
        }
        do {
            save("opening")
            let music = URL(fileURLWithPath: CommandLine.arguments[flag + 1])
            let folder = try await LocalLibraryRuntime.shared.addFolder(music)
            let (store, scanner) = try await LocalLibraryRuntime.shared.open()
            save("scanning")
            let scan = try await scanner.scan(folder.id)
            let state = await store.snapshot()
            report["tracks"] = state.tracks.count
            report["issues"] = scan.issues.count
            let album = state.tracks.filter { $0.format == "FLAC" && ($0.album ?? "").contains("范特西") && $0.metadata.isPlayable }
                .sorted { LocalMusicTrack.albumOrder($0.displayTrack, $1.displayTrack) }
            try require(album.count >= 3, "Real FLAC album fixture not found")
            let first = album[0]
            let songs = album.map { $0.displayTrack.song }
            await model.player.restore()
            model.player.setVolume(0.02)
            save("playing-flac")
            await model.player.play(songs[0], in: songs)
            let started = await wait(seconds: 20) { model.player.isPlaying && model.player.progress > 1 }
            try require(started, "FLAC failed to start: \(String(describing: model.player.playbackIssue))")
            report["flacPlaying"] = true
            let queue = model.player.queue.map(\.id)
            _ = LocalLibraryBrowse.search(state.tracks, query: "周杰伦")
            var selection = LocalLibraryColumnSelection(decades: [LocalLibraryBrowse.key(first, facet: .decade)])
            selection = LocalLibraryBrowse.reconcile(selection, in: state.tracks)
            _ = LocalLibraryBrowse.filter(state.tracks, selection: selection)
            let playlist = LocalSmartPlaylist(name: "测试·FLAC")
            try await store.savePlaylist(playlist)
            try await store.setRating(4, tracks: [first.id])
            let changed = await store.snapshot()
            try require(playlist.matches(first, now: Date()), "Smart playlist did not match real FLAC")
            try require(changed.tracks.first(where: { $0.id == first.id })?.rating == 4, "Rating not persisted")
            try require(queue == model.player.queue.map(\.id) && model.player.currentSong?.id == Int(first.playbackID), "Browsing changed playback queue")
            report["browsePreservedQueue"] = true
            try await store.setRating(first.rating, tracks: [first.id])
            // New overrides must not create legacy numeric record directories without track.json.
            do {
                let imported = root.appending(path: ".verify-lyrics.lrc")
                let override = root.appending(path: ".lyrics-overrides/\(first.playbackID).json")
                let previous = try? Data(contentsOf: override)
                defer {
                    if let previous { try? previous.write(to: override, options: .atomic) }
                    else { try? FileManager.default.removeItem(at: override) }
                    try? FileManager.default.removeItem(at: imported)
                }
                try Data("[00:00.00]本地导入验证".utf8).write(to: imported, options: .atomic)
                try await LocalMusicLibrary.shared.importLyrics(imported, for: Int(first.playbackID))
                let resolved = try await LocalMusicLibrary.shared.localLyrics(for: Int(first.playbackID))
                try require(resolved?.lines.first?.text == "本地导入验证", "Imported local lyric override failed")
                try require(FileManager.default.fileExists(atPath: override.path), "Override did not use the separate namespace")
                report["lyricsOverrideNamespace"] = true
            }
            await model.lyrics.load(for: songs[0])
            try require(model.lyrics.songID == songs[0].id && !model.lyrics.lyrics.isEmpty, "Local lyrics did not resolve")
            report["lyricLines"] = model.lyrics.lyrics.count
            model.settings.equalizer.isEnabled = true
            model.settings.equalizer.apply(.vocal)
            model.player.applyEqualizerSettings()
            let prior = model.player.progress
            let eqPlayed = await wait(seconds: 4) { model.player.isPlaying && model.player.progress > prior + 1 }
            try require(eqPlayed && model.settings.equalizer.bandGains.count == 10, "Playback stopped after EQ configuration")
            report["tenBandEQPlaybackContinued"] = true
            save("listening-statistics")
            let listened = await wait(seconds: 40) { model.player.progress >= 33 }
            try require(listened, "Playback clock did not advance")
            try? await Task.sleep(for: .seconds(1))
            let counted = await store.snapshot().tracks.first { $0.id == first.id }
            try require((counted?.playCount ?? 0) == first.playCount + 1, "Listening threshold was not recorded exactly once")
            report["playCountIncrement"] = 1
            model.player.seek(to: 60)
            let sought = await wait(seconds: 5) { model.player.progress >= 61 && model.player.isPlaying }
            try require(sought, "FLAC seek failed")
            report["seek60"] = true
            await model.player.next()
            let next = await wait(seconds: 15) { model.player.currentSong?.id == songs[1].id && model.player.isPlaying && model.player.progress > 1 }
            try require(next, "Original next-track path failed")
            report["nextTrack"] = true
            save("automix")
            model.player.setAutoMixEnabled(true)
            _ = await wait(seconds: 35) {
                if case .ready = model.player.beatAnalysisStatus { return true }
                if case .failed = model.player.beatAnalysisStatus { return true }
                return false
            }
            report["beatAnalysis"] = String(describing: model.player.beatAnalysisStatus)
            model.player.seek(to: max(0, model.player.duration - 20))
            let began = await wait(seconds: 25) { model.player.isAutoMixTransitioning }
            try require(began, "AutoMix transition was not observed")
            let promoted = await wait(seconds: 20) { model.player.currentSong?.id == songs[2].id && model.player.isPlaying }
            try require(promoted, "AutoMix incoming local source was not promoted")
            report["autoMixTransitionAndPromotion"] = true
            report["queueStableThroughAutoMix"] = model.player.queue.map(\.id) == queue
            report["status"] = "passed"
            model.player.setAutoMixEnabled(false)
            if model.player.isPlaying { model.player.togglePlayback() }
            save("complete")
        } catch {
            report["status"] = "failed"
            report["error"] = error.localizedDescription
            if model.player.isPlaying { model.player.togglePlayback() }
            save("failed")
        }
    }
    private static func verifyEmptyQueue(model: DesktopAppModel) async {
        let root = LocalLibraryRuntime.shared.legacyRoot
        let output = root.appending(path: "empty-queue-verification.json")
        var report: [String: Any] = ["status": "running", "scope": "isolated PlayerStore with real local FLAC"]
        let suite = "local.megatron.MeloX.queue-check." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite) else { return }
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        settings.playerVolumeControlMode = .independent
        let api = NeteaseAPI(settings: settings)
        let downloads = DownloadStore(api: api, settings: settings)
        let notifications = LyricsNotificationController(preferences: settings.lyricsNotifications)
        let player = PlayerStore(api: api, settings: settings, downloads: downloads,
                                 lyricsNotificationController: notifications, persistence: PlaybackPersistence(defaults: defaults))
        func save() { try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: output, options: .atomic) }
        save()
        do {
            let timed = try LocalLyricsDocument(embedded: "[offset:500]\n[00:01.00]First\n[00:01.00]Second").resolve()
            guard timed.lines.map(\.text) == ["First", "Second"], timed.lines.allSatisfy({ abs($0.time - 0.5) < 0.001 }) else { throw LocalLibraryError.invalidState }
            let plain = root.appending(path: "plain-fixture.lrc")
            try Data("[ar:Fixture]\nPlain local lyrics".utf8).write(to: plain, options: .atomic)
            let resolvedPlain = try LocalLyricsDocument(contentsOf: plain).resolve()
            guard resolvedPlain.plainText == "Plain local lyrics" else { throw LocalLibraryError.invalidState }
            report["localLRCOffsetTieOrderAndPlainFallback"] = true
            report["stage"] = "existing-player"; save()
            await model.player.restore()
            let previous = model.player.queue.map(\.id), previousSong = model.player.currentSong?.id
            report["stage"] = "opening-library"; save()
            let (store, _) = try await LocalLibraryRuntime.shared.open()
            let tracks = await store.snapshot().tracks.filter { $0.format == "FLAC" && $0.metadata.isPlayable && $0.availability == .available }
            guard tracks.count >= 2 else { throw LocalLibraryError.invalidState }
            let songs = Array(tracks.prefix(2).map { $0.displayTrack.song })
            player.setVolume(0.02)
            guard player.currentSong == nil, player.queue.isEmpty else { throw LocalLibraryError.invalidState }
            report["stage"] = "appending"; save()
            await player.addLocalSongsToQueue(songs, playNext: false)
            guard player.currentSong?.id == songs[0].id, player.queue.map(\.id) == songs.map(\.id), !player.isPlaying else {
                throw NSError(domain: "EmptyQueueCheck", code: 1, userInfo: [NSLocalizedDescriptionKey: "Empty append did not prepare a paused current song"])
            }
            report["emptyAppendPreparesPausedSong"] = true
            report["stage"] = "playing"; save()
            player.togglePlayback()
            let deadline = Date().addingTimeInterval(15)
            while Date() < deadline, !(player.isPlaying && player.progress > 0.5) { try await Task.sleep(for: .milliseconds(100)) }
            guard player.isPlaying, player.progress > 0.5 else {
                throw NSError(domain: "EmptyQueueCheck", code: 2, userInfo: [NSLocalizedDescriptionKey: "Playback toggle failed after empty append"])
            }
            report["playButtonStartsRealFLAC"] = true
            player.togglePlayback()
            guard model.player.queue.map(\.id) == previous, model.player.currentSong?.id == previousSong else { throw LocalLibraryError.conflict }
            report["existingQueuePreserved"] = true
            report["stage"] = "complete"
            report["status"] = "passed"
        } catch { report["status"] = "failed"; report["error"] = error.localizedDescription }
        if player.isPlaying { player.togglePlayback() }
        save()
    }

}
#endif
