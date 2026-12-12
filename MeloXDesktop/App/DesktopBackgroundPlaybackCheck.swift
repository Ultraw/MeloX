import AppKit
import Darwin

/// Opt-in Release-build acceptance runner. It is unreachable in the shipping
/// bundle. Test libraries and playback state are isolated by bundle identifier.
@MainActor enum DesktopBackgroundPlaybackCheck {
    static var isEnabled: Bool {
        ["local.megatron.MeloX.memorycheck", "local.megatron.MeloX.realcheck"].contains(Bundle.main.bundleIdentifier ?? "")
            && CommandLine.arguments.contains("--verify-background-playback")
    }
    static let libraryModels = NSHashTable<AnyObject>.weakObjects()
    static var cyclesLibrary: Bool { isEnabled && CommandLine.arguments.contains("--cycle-library") }
    static var audioOnly: Bool {
        isEnabled && (CommandLine.arguments.contains("--audio-only") || CommandLine.arguments.contains("--prepare-real-container"))
    }
    static var runsRealMeasurement: Bool {
        isEnabled && Bundle.main.bundleIdentifier == "local.megatron.MeloX.realcheck" && !audioOnly
    }
    static var exercisesAccessibility: Bool {
        runsRealMeasurement && CommandLine.arguments.contains("--accessibility-browse")
    }
    static var completedRealBootstrap = false
    static func run(model: DesktopAppModel) async {
        guard isEnabled else { return }
        if Bundle.main.bundleIdentifier == "local.megatron.MeloX.realcheck" {
            await runRealLibrary(model)
            return
        }
        let reportURL = URL.applicationSupportDirectory.appending(path: "background-playback-report.json")
        var report: [String: Any] = ["status": "running", "audioOnly": audioOnly, "cyclesLibrary": cyclesLibrary, "pid": ProcessInfo.processInfo.processIdentifier]
        func save() {
            try? FileManager.default.createDirectory(at: reportURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                .write(to: reportURL, options: .atomic)
        }
        func require(_ value: Bool, _ message: String) throws {
            if !value {
                report["failureWindowState"] = NSApp.windows.filter { !$0.isSheet }.map {
                    ["identifier": $0.identifier?.rawValue ?? "", "visible": $0.isVisible,
                     "occluded": !$0.occlusionState.contains(.visible), "key": $0.isKeyWindow,
                     "miniaturized": $0.isMiniaturized, "level": $0.level.rawValue] as [String: Any]
                }
                report["failureAppActive"] = NSApp.isActive
                report["failureAppHidden"] = NSApp.isHidden
                throw NSError(domain: "BackgroundPlaybackCheck", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: message])
            }
        }
        func queueSignature() -> [Int] { model.player.queue.map(\.id) }
        save()
        do {
            model.settings.hasCompletedOnboarding = true
            model.settings.playerVolumeControlMode = .independent
            model.ui.sheet = nil
            UserDefaults.standard.set("歌曲", forKey: "localLibrary.v2.mode")
            UserDefaults.standard.set("list", forKey: "localLibrary.v2.songs.layout")
            let fixtures = Bundle.main.resourceURL!.appending(path: "MemoryFixtures")
            let folder = try await LocalLibraryRuntime.shared.addFolder(fixtures)
            let (store, scanner) = try await LocalLibraryRuntime.shared.open()
            _ = try await scanner.scan(folder.id)
            let state = await store.snapshot()
            report["trackCount"] = state.tracks.count
            let songs = state.tracks.filter { $0.title.hasPrefix("Playback") }.sorted { $0.title < $1.title }.map(\.displayTrack.song)
            try require(songs.count == 2, "Expected two synthetic playback fixtures")
            model.player.setVolume(0)
            await model.player.play(songs[0], in: songs)
            model.player.setRepeatMode(.all)
            model.ui.selection = .localMusic
            try await Task.sleep(for: .seconds(10))
            try require(model.player.isPlaying && model.player.progress > 1, "Silent fixture did not start")
            try require(mainWindow != nil, "Acceptance main window was not found")
            let window = mainWindow!
            let originalLevel = window.level
            // Prevent another app covering the automated library step from
            // legitimately triggering the production occlusion policy.
            window.level = .floating
            defer { window.level = originalLevel }
            func settleTrackTransition() async throws {
                let deadline = Date().addingTimeInterval(3)
                while !model.player.isPlaying && Date() < deadline {
                    try await Task.sleep(for: .milliseconds(100))
                }
            }
            func restoreWindow() async throws {
                var stableSince: Date?
                NSApp.unhideWithoutActivation()
                NSApp.activate(ignoringOtherApps: true)
                // AppKit may still be completing a Dock animation. Only ask to
                // deminiaturize a minimized window, and confirm actual visibility.
                for _ in 0..<30 {
                    if window.isMiniaturized { window.deminiaturize(nil) }
                    window.makeKeyAndOrderFront(nil)
                    window.orderFrontRegardless()
                    try await Task.sleep(for: .milliseconds(200))
                    if !window.isMiniaturized && window.isVisible
                        && window.occlusionState.contains(.visible)
                        && model.ui.isMainWindowContentVisible {
                        if let stableSince, Date().timeIntervalSince(stableSince) >= 1 { return }
                        if stableSince == nil { stableSince = Date() }
                    } else { stableSince = nil }
                }
                try require(false, "Window did not finish restoring from the Dock")
            }
            let originalQueue = queueSignature()
            let originalPlayer = ObjectIdentifier(model.player)
            var measurements: [[String: Any]] = []
            func measure(_ phase: String) {
                measurements.append(["phase": phase, "footprintBytes": physicalFootprint(),
                    "progress": model.player.progress, "playing": model.player.isPlaying,
                    "songID": model.player.currentSong?.id ?? 0,
                    "windowContentVisible": model.ui.isMainWindowContentVisible,
                    "appHidden": NSApp.isHidden,
                    "windows": NSApp.windows.filter { !$0.isSheet }.map {
                        ["miniaturized": $0.isMiniaturized, "visible": $0.isVisible,
                         "occluded": !$0.occlusionState.contains(.visible)]
                    },
                    "libraryModelsAlive": libraryModels.allObjects.count,
                    "loadedLibraryModels": libraryModels.allObjects.compactMap { $0 as? DesktopLibraryModel }
                        .filter { !$0.snapshot.tracks.isEmpty }.count])
                report["measurements"] = measurements
                save()
            }
            measure("visible")
            for cycle in 1...(cyclesLibrary ? 5 : 3) {
                if cyclesLibrary {
                    try await restoreWindow()
                    try await Task.sleep(for: .seconds(4))
                    try await restoreWindow()
                    try require(model.ui.isMainWindowContentVisible, "Foreground library content was not restored")
                    measure("library-\(cycle)")
                }
                let songID = model.player.currentSong?.id
                let before = model.player.progress
                if cyclesLibrary && cycle.isMultiple(of: 2) {
                    mainWindow?.miniaturize(nil)
                } else {
                    NSApp.hide(nil)
                }
                try await Task.sleep(for: .seconds(10))
                try await settleTrackTransition()
                measure("hidden-\(cycle)")
                if cyclesLibrary { try require(!model.ui.isMainWindowContentVisible, "Background library rendering was not suspended") }
                try require(queueSignature() == originalQueue, "Hiding changed queue order")
                try require(model.player.isPlaying, "Hiding stopped playback")
                try require(model.player.currentSong?.id != songID || model.player.progress > before + 5,
                            "Background audio clock stopped")
                try await restoreWindow()
                try await Task.sleep(for: .seconds(4))
                try await restoreWindow()
                try await settleTrackTransition()
                measure("restored-\(cycle)")
                try require(model.ui.isMainWindowContentVisible && !window.isMiniaturized
                    && window.isVisible, "Full library did not automatically return to the foreground")
                try require(queueSignature() == originalQueue, "Restoring window changed queue order")
            }
            NSApp.hide(nil)
            try await Task.sleep(for: .seconds(30))
            try await settleTrackTransition()
            measure("final-background")
            try require(model.player.isPlaying, "Final background playback stopped")
            report["automaticTrackTransitionObserved"] = Set(measurements.compactMap { $0["songID"] as? Int }).count == 2
            try require(report["automaticTrackTransitionObserved"] as? Bool == true, "Automatic queue advance was not observed")
            report["queuePreserved"] = queueSignature() == originalQueue
            report["samePlayerInstance"] = ObjectIdentifier(model.player) == originalPlayer
            try require(report["samePlayerInstance"] as? Bool == true, "Player instance changed")
            report["foregroundLibraryRestored"] = true
            report["status"] = "passed"
        } catch {
            report["status"] = "failed"
            report["error"] = error.localizedDescription
        }
        save()
        if CommandLine.arguments.contains("--review-ui") {
            NSApp.unhideWithoutActivation()
            mainWindow?.deminiaturize(nil)
            mainWindow?.orderFrontRegardless()
            return
        }
        NSApp.terminate(nil)
    }

    private static func runRealLibrary(_ model: DesktopAppModel) async {
        let support = URL.applicationSupportDirectory
        let reportURL = support.appending(path: "actual-library-report.json")
        var report: [String: Any] = ["pid": ProcessInfo.processInfo.processIdentifier, "status": "running"]
        func publish() throws {
            try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                .write(to: reportURL, options: .atomic)
        }
        func check(_ condition: Bool, _ message: String) throws {
            if !condition {
                throw NSError(domain: "ActualLibraryAcceptance", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: message])
            }
        }
        do {
            try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
            try publish()
            let resource = Bundle.main.resourceURL!.appending(path: "ActualLibraryCheck")
            let snapshotData = try Data(contentsOf: resource.appending(path: "queue.json"))
            let input = try JSONDecoder().decode(PlaybackSnapshot.self, from: snapshotData)
            try check(!input.queue.isEmpty && input.volume == 0, "Missing muted isolated queue")
            if CommandLine.arguments.contains("--prepare-real-container") {
                // Seed only our test preferences in this process so the measured
                // launch restores a session through its ordinary window bootstrap.
                let defaults = UserDefaults.standard
                let settingsData = try Data(contentsOf: resource.appending(path: "browse-settings.plist"))
                let settings = try PropertyListSerialization.propertyList(from: settingsData, options: 0, format: nil) as? [String: Any]
                let keys = ["localLibrary.v2.columnBrowser", "localLibrary.v2.columns", "localLibrary.v2.songs.ascending",
                            "musicQuality", "spatialAudioMode", "systemNowPlayingLyricsEnabled"]
                for key in keys { defaults.set(settings?[key], forKey: key) }
                defaults.set(snapshotData, forKey: "player.playbackSnapshot")
                defaults.set("歌曲", forKey: "localLibrary.v2.mode")
                defaults.set("list", forKey: "localLibrary.v2.songs.layout")
                defaults.set("all", forKey: "localLibrary.v3.source")
                model.settings.hasCompletedOnboarding = true
                model.settings.playerVolumeControlMode = .independent
                try check(defaults.synchronize(), "Could not save private test preferences")
                report["status"] = "prepared"
                try publish()
                NSApp.terminate(nil)
                return
            }
            NSApp.unhideWithoutActivation()
            NSApp.activate(ignoringOtherApps: true)
            let deadline = SuspendingClock.now.advanced(by: .seconds(45))
            var requestedMainWindow = false
            while !completedRealBootstrap && SuspendingClock.now < deadline {
                if !requestedMainWindow, let window = mainWindow {
                    if window.isMiniaturized { window.deminiaturize(nil) }
                    window.makeKeyAndOrderFront(nil)
                    requestedMainWindow = true
                }
                try await Task.sleep(for: .milliseconds(100))
            }
            report["windowBootstrapStarted"] = model.hasBootstrapped
            report["bootstrapWindowAvailable"] = mainWindow != nil
            report["bootstrapWindowVisible"] = mainWindow?.isVisible == true
            report["bootstrapQueueRestored"] = !model.player.queue.isEmpty
            try check(completedRealBootstrap, "Window bootstrap did not complete")
            report["windowBootstrapCompleted"] = true
            try check(model.player.currentIndex == input.currentIndex && model.player.volume == 0 &&
                      model.settings.playerVolumeControlMode == .independent,
                      "Copied playback session was not restored muted")
            let ids = input.queue.map(\.id)
            try check(model.player.queue.map(\.id) == ids, "Copied queue did not restore")
            try check(input.shuffledOrder.allSatisfy(ids.indices.contains), "Invalid shuffle snapshot")
            let playOrder = input.isShuffled ? input.shuffledOrder.map { ids[$0] } : ids
            func playbackOrderPreserved() -> Bool {
                model.player.queue.map(\.id) == ids && model.player.isShuffled == input.isShuffled &&
                    model.player.listenTogetherRandomSongIDs == playOrder && model.player.repeatMode.rawValue == input.repeatMode
            }
            try check(playbackOrderPreserved(), "Copied playback order did not restore")
            let originalPlayer = ObjectIdentifier(model.player)
            let initialSystemVolume = DesktopSystemVolumeController.volume()
            model.player.togglePlayback()
            let expected = try Int(String(contentsOf: resource.appending(path: "track-count"), encoding: .utf8)) ?? 0
            let measuredDimensions = try JSONDecoder().decode([Double].self,
                from: Data(contentsOf: resource.appending(path: "window-size.json")))
            try check(measuredDimensions.count == 2, "Missing original main window size")
            let size = NSSize(width: measuredDimensions[0], height: measuredDimensions[1])
            let browse = try await browseActualLibrary(expected: expected, windowSize: size)
            report["trackCount"] = expected
            report["foregroundTableRowCount"] = browse.count
            report["browsedTableRows"] = browse.rows
            report["accessibilitySamples"] = browse.accessibility
            report["visibleTableRanges"] = browse.ranges
            report["windowFrameSize"] = [browse.frame.width, browse.frame.height]
            report["scrollFractions"] = [0, 0.24, 0.78]
            try check(model.player.isPlaying, "Local audio playback failed")
            report["foregroundFootprint"] = physicalFootprint()
            report["phase"] = "hiding"
            try publish()
            let clock = ContinuousClock()
            let hideStart = clock.now
            let hideUptime = ProcessInfo.processInfo.systemUptime
            NSApp.hide(nil)
            var transitionSamples: [[String: Any]] = []
            for index in 0...6 {
                try await clock.sleep(until: hideStart.advanced(by: .seconds(index)))
                transitionSamples.append(["secondsAfterHide": ProcessInfo.processInfo.systemUptime - hideUptime,
                    "footprintBytes": physicalFootprint(), "windowContentVisible": model.ui.isMainWindowContentVisible,
                    "appHidden": NSApp.isHidden, "playing": model.player.isPlaying, "progress": model.player.progress])
            }
            report["hideTransition"] = transitionSamples
            try check(NSApp.isHidden && !model.ui.isMainWindowContentVisible, "Window did not suspend")
            guard let hiddenTableCounts = (mainWindow?.contentView).map({ attachedTableRowCounts(in: $0) }) else {
                throw NSError(domain: "ActualLibraryAcceptance", code: 4,
                              userInfo: [NSLocalizedDescriptionKey: "Background main window was lost"])
            }
            report["backgroundAttachedTableRowCounts"] = hiddenTableCounts
            try check(!hiddenTableCounts.contains { $0 >= expected }, "Full catalog table is still attached")
            let archived = await LocalLibraryRuntime.shared.openStoreHasArchivedTracks()
            report["backgroundCatalogArchivedAtStart"] = archived
            try check(archived, "Full catalog is still held by the open playback store")
            let csv = support.appending(path: "actual-library-samples.csv")
            try Data("offset_s,footprint_bytes,song_id,progress_s,playing,hidden,artwork_song_id\n".utf8).write(to: csv)
            let file = try FileHandle(forWritingTo: csv)
            defer { try? file.close() }
            try file.seekToEnd()
            let start = clock.now
            let uptime = ProcessInfo.processInfo.systemUptime
            var maximum: UInt64 = 0
            var previousSampleUptime = uptime
            var largestSampleGap = 0.0
            var transitions = 0
            var artworkSamples = 0
            var totalAdvanced = 0.0
            var lastID = model.player.currentSong?.id
            var lastPosition = model.player.progress
            var lastDuration = model.player.duration
            var lastClockChange = uptime
            let length = CommandLine.arguments.contains("--smoke") ? 20 : 600
            report["phase"] = "background"
            report["sampleStartsAfterHideSeconds"] = uptime - hideUptime
            try publish()
            for index in 0...length {
                try await clock.sleep(until: start.advanced(by: .seconds(index)))
                let now = ProcessInfo.processInfo.systemUptime
                largestSampleGap = max(largestSampleGap, now - previousSampleUptime)
                previousSampleUptime = now
                let memory = physicalFootprint()
                let id = model.player.currentSong?.id
                let position = model.player.progress
                let hidden = NSApp.isHidden && !model.ui.isMainWindowContentVisible
                let artworkID = model.player.systemArtworkSongID
                if artworkID != nil && artworkID == id { artworkSamples += 1 }
                let line = "\(now - uptime),\(memory),\(id ?? 0),\(position),\(model.player.isPlaying),\(hidden),\(artworkID ?? 0)\n"
                try file.write(contentsOf: Data(line.utf8))
                try check(memory > 0 && hidden, "Invalid memory read or player left background")
                try check(model.player.queue.map(\.id) == ids, "Queue changed while hidden")
                if id != lastID {
                    transitions += 1
                    totalAdvanced += max(0, lastDuration - lastPosition) + position
                    lastClockChange = now
                } else {
                    // A natural transition can reset progress before song-id observation.
                    totalAdvanced += position - lastPosition
                    if position > lastPosition { lastClockChange = now }
                }
                try check(now - lastClockChange < 6, "Audio clock stopped")
                maximum = max(maximum, memory)
                lastID = id
                lastPosition = position
                lastDuration = model.player.duration
            }
            report["seconds"] = length
            report["clockAdvancedSeconds"] = totalAdvanced
            report["samples"] = length + 1
            report["largestSampleGapSeconds"] = largestSampleGap
            let remainedArchived = await LocalLibraryRuntime.shared.openStoreHasArchivedTracks()
            report["backgroundCatalogArchivedAtEnd"] = remainedArchived
            try check(remainedArchived, "Background playback rematerialized the full catalog")
            report["naturalTransitions"] = transitions
            report["matchingArtworkSamples"] = artworkSamples
            try check(artworkSamples > 0, "Actual local album artwork was never loaded")
            report["maximumBackgroundBytes"] = maximum
            report["queuePreserved"] = model.player.queue.map(\.id) == ids
            report["playbackOrderPreserved"] = playbackOrderPreserved()
            try check(largestSampleGap < 3 && previousSampleUptime - uptime >= Double(length) - 1,
                      "Background sampling was interrupted or compressed")
            try check(totalAdvanced >= Double(length) - 5 && (length < 600 || transitions > 0),
                      "Playback did not advance continuously")
            try check(playbackOrderPreserved(), "Background playback order changed")
            if length == 600 {
                // Foreground allocations are deliberately outside the finished background sample.
                try file.synchronize()
                let beforeRestore = ProcessInfo.processInfo.systemUptime
                let beforeVolume = DesktopSystemVolumeController.volume()
                let restored = try await browseActualLibrary(expected: expected, windowSize: size)
                let endedOnSameSong = lastID == model.player.currentSong?.id
                let clockDelta = endedOnSameSong ? model.player.progress - lastPosition
                    : lastDuration - lastPosition + model.player.progress
                let elapsed = ProcessInfo.processInfo.systemUptime - beforeRestore
                let afterVolume = DesktopSystemVolumeController.volume()
                report["restoredTableRowCount"] = restored.count
                report["restoredTableRows"] = restored.rows
                report["restoredAccessibilitySamples"] = restored.accessibility
                report["restoredVisibleTableRanges"] = restored.ranges
                report["restoredForegroundFootprint"] = physicalFootprint()
                report["restoreElapsedSeconds"] = elapsed
                report["restoreClockAdvancedSeconds"] = clockDelta
                report["restoredPlaybackOrderPreserved"] = playbackOrderPreserved()
                report["samePlayerAfterRestore"] = ObjectIdentifier(model.player) == originalPlayer
                report["independentMuteAfterRestore"] = model.settings.playerVolumeControlMode == .independent && model.player.volume == 0
                if let beforeVolume, let afterVolume {
                    report["systemVolumeUnchangedOnRestore"] = abs(beforeVolume - afterVolume) < 0.001
                    try check(abs(beforeVolume - afterVolume) < 0.001, "System output volume changed on restore")
                }
                if let initialSystemVolume, let afterVolume {
                    report["systemVolumeUnchangedDuringTest"] = abs(initialSystemVolume - afterVolume) < 0.001
                }
                try check(!NSApp.isHidden && model.ui.isMainWindowContentVisible &&
                          mainWindow?.occlusionState.contains(.visible) == true, "Main library window did not restore")
                try check(playbackOrderPreserved() && ObjectIdentifier(model.player) == originalPlayer,
                          "Bringing the window forward changed the player or playback order")
                try check(model.player.isPlaying && clockDelta >= max(1, elapsed - 3),
                          "Playback was interrupted on restoring the full library")
                try check(model.settings.playerVolumeControlMode == .independent && model.player.volume == 0,
                          "Restoring the window changed the muted app output")
            }
            try check(maximum < 100_000_000, "Background physical footprint exceeded 100 MB")
            report["status"] = "passed"
        } catch {
            report["status"] = "failed"
            report["error"] = error.localizedDescription
        }
        try? publish()
        NSApp.terminate(nil)
    }

    private static func attachedTableRowCounts(in view: NSView) -> [Int] {
        var counts = view.subviews.flatMap { attachedTableRowCounts(in: $0) }
        if let table = view as? NSTableView { counts.append(table.numberOfRows) }
        return counts
    }

    private static func accessibilitySample(window: NSWindow, table: NSTableView) -> [String: Int] {
        // Exercise the same public accessibility properties used by a client,
        // while restricting traversal to this process's visible song rows.
        // AppKit sometimes returns private NSTableRow objects that implement
        // the accessibility getters without formally adopting NSAccessibilityRow.
        // Keep public ObjC collection getters untyped at this boundary.
        func attribute(_ object: NSObject, _ name: String) -> NSObject? {
            let selector = NSSelectorFromString(name)
            guard object.responds(to: selector) else { return nil }
            return object.perform(selector)?.takeUnretainedValue() as? NSObject
        }
        let windowChildren = (attribute(window, "accessibilityChildren") as? NSArray)?.count ?? 0
        let availableRows = (attribute(table, "accessibilityRows") as? NSArray)?.count ?? 0
        let visibleRows = (attribute(table, "accessibilityVisibleRows") as? NSArray) ?? NSArray()
        var visited = Set<ObjectIdentifier>()
        var labels = 0
        var values = 0
        func read(_ object: Any, depth: Int) {
            guard depth <= 12, visited.count < 600, let item = object as? NSObject,
                  visited.insert(ObjectIdentifier(item)).inserted else { return }
            _ = attribute(item, "accessibilityRole")
            if let typed = item as? any NSAccessibilityProtocol { _ = typed.accessibilityFrame() }
            if let label = attribute(item, "accessibilityLabel") as? NSString, label.length > 0 { labels += 1 }
            if let value = attribute(item, "accessibilityValue") as? NSString, value.length > 0 { values += 1 }
            if let children = attribute(item, "accessibilityChildren") as? NSArray {
                for index in 0..<min(children.count, 64) { read(children.object(at: index), depth: depth + 1) }
            }
        }
        for index in 0..<min(visibleRows.count, 64) { read(visibleRows.object(at: index), depth: 0) }
        // Some native tables vend row proxies and provide their content from
        // the actual cells. Query those mounted cells as well.
        let visible = table.rows(in: table.visibleRect)
        for row in visible.location..<NSMaxRange(visible) {
            if let view = table.view(atColumn: 0, row: row, makeIfNecessary: false) { read(view, depth: 0) }
        }
        return ["windowChildren": windowChildren, "availableRows": availableRows, "visibleRows": visibleRows.count,
                "elements": visited.count, "labels": labels, "stringValues": values]
    }

    private static func browseActualLibrary(expected: Int, windowSize: NSSize) async throws
        -> (count: Int, rows: [Int], accessibility: [[String: Int]], frame: NSSize, ranges: [[String: Int]]) {
        func songTable(in view: NSView) -> NSTableView? {
            if let table = view as? NSTableView, table.numberOfRows >= expected { return table }
            for child in view.subviews {
                if let match = songTable(in: child) { return match }
            }
            return nil
        }
        guard expected > 0 else { throw CocoaError(.fileReadCorruptFile) }
        let deadline = ContinuousClock.now.advanced(by: .seconds(45))
        while ContinuousClock.now < deadline {
            if let window = mainWindow {
                if window.frame.size != windowSize {
                    window.setFrame(NSRect(origin: window.frame.origin, size: windowSize), display: true)
                }
                NSApp.unhideWithoutActivation()
                NSApp.activate(ignoringOtherApps: true)
                if window.isMiniaturized { window.deminiaturize(nil) }
                window.makeKeyAndOrderFront(nil)
                if window.isVisible && window.occlusionState.contains(.visible),
                   let root = window.contentView, let firstTable = songTable(in: root) {
                    let tableRowCount = firstTable.numberOfRows
                    var rows: [Int] = []
                    var ranges: [[String: Int]] = []
                    var accessibility: [[String: Int]] = []
                    for fraction: CGFloat in [0, 0.24, 0.78] {
                        let target = Int((fraction * CGFloat(tableRowCount - 1)).rounded())
                        var details = "Requested song table was detached"
                        var visibleTable: NSTableView?
                        for _ in 0..<2 {
                            guard let table = window.contentView.flatMap(songTable(in:)), table.window === window else { break }
                            table.layoutSubtreeIfNeeded()
                            table.scrollRowToVisible(target)
                            try await Task.sleep(for: .seconds(3))
                            guard table.window === window, let clip = table.enclosingScrollView?.contentView else { continue }
                            let viewport = table.visibleRect.intersection(table.convert(clip.bounds, from: clip))
                            let range = viewport.isNull || viewport.isEmpty
                                ? NSRange(location: NSNotFound, length: 0) : table.rows(in: viewport)
                            let targetRect = table.rect(ofRow: target)
                            let travel = max(0, table.bounds.height - clip.bounds.height)
                            details = "fraction=\(fraction) target=\(target) range=\(NSStringFromRange(range)) viewport=\(NSStringFromRect(viewport)) targetRect=\(NSStringFromRect(targetRect)) travel=\(travel) clipOrigin=\(NSStringFromPoint(clip.bounds.origin))"
                            if range.location != NSNotFound && range.length > 0 && range.length < 120 &&
                               NSLocationInRange(target, range) && viewport.intersects(targetRect) {
                                visibleTable = table
                                ranges.append(["target": target, "first": range.location, "last": NSMaxRange(range) - 1])
                                break
                            }
                        }
                        guard let visibleTable else {
                            throw NSError(domain: "ActualLibraryAcceptance", code: 2,
                                          userInfo: [NSLocalizedDescriptionKey: "Song table did not display requested row. " + details])
                        }
                        rows.append(target)
                        if exercisesAccessibility {
                            let sample = accessibilitySample(window: window, table: visibleTable)
                            guard sample["elements", default: 0] > 0 &&
                                  (sample["labels", default: 0] + sample["stringValues", default: 0] > 0) else {
                                throw NSError(domain: "ActualLibraryAcceptance", code: 5,
                                    userInfo: [NSLocalizedDescriptionKey: "Mounted song rows produced no accessible text: \(sample)"])
                            }
                            accessibility.append(sample)
                        }
                    }
                    return (tableRowCount, rows, accessibility, window.frame.size, ranges)
                }
            }
            try await Task.sleep(for: .milliseconds(500))
        }
        throw NSError(domain: "ActualLibraryAcceptance", code: 3,
                      userInfo: [NSLocalizedDescriptionKey: "Real library song table did not load"])
    }

    // Address the known scene; eligibility to become main can change while hidden.
    private static var mainWindow: NSWindow? {
        NSApp.windows.first { !$0.isSheet && ($0.identifier?.rawValue == "main" || $0.title == "MeloX") }
    }

    private static func physicalFootprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : 0
    }
}
