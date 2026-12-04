// A native, isolated preview of the production local-library UI for Macs without Xcode.
import AppKit
import Combine
import AVFoundation
import Observation
import SwiftUI

@MainActor @Observable
final class PreviewPlayer: NSObject, AVAudioPlayerDelegate {
    let library: LocalMusicLibrary
    var current: LocalMusicTrack?
    var playing = false
    var elapsed: Double = 0
    var errorMessage: String?
    private var queue: [LocalMusicTrack] = []
    private var requestID = UUID()
    private var audio: AVAudioPlayer?
    private var source: PlaybackSource?

    init(library: LocalMusicLibrary) { self.library = library }
    func play(_ tracks: [LocalMusicTrack], startingAt id: Int? = nil) {
        guard !tracks.isEmpty else { return }
        queue = tracks
        let target = tracks.first { $0.id == id } ?? tracks[0]
        let request = UUID()
        requestID = request
        audio?.stop()
        playing = false
        Task {
            do {
                let resolved = try await library.source(for: target.id)
                guard requestID == request else { return }
                let player = try AVAudioPlayer(contentsOf: resolved.url)
                player.delegate = self
                player.prepareToPlay()
                guard player.play() else { throw CocoaError(.fileReadUnknown) }
                source = resolved
                audio = player
                current = target
                playing = true
                elapsed = 0
            } catch { errorMessage = error.localizedDescription }
        }
    }
    func toggle() {
        guard let audio else { return }
        if playing { audio.pause() } else { audio.play() }
        playing = audio.isPlaying
    }
    func next(_ delta: Int = 1) {
        guard let current, let offset = queue.firstIndex(where: { $0.id == current.id }) else { return }
        let next = offset + delta
        if queue.indices.contains(next) { play(queue, startingAt: queue[next].id) }
        else { playing = false; audio?.stop(); elapsed = 0 }
    }
    func seek(_ seconds: Double) { audio?.currentTime = seconds; elapsed = seconds }
    func tick() { elapsed = audio?.currentTime ?? 0 }
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in next() }
    }
}

struct PreviewRoot: View {
    let library: LocalMusicLibrary
    @LocalMusicViewState private var player: PreviewPlayer

    init(library: LocalMusicLibrary) {
        self.library = library
        _player = LocalMusicViewState(initialValue: PreviewPlayer(library: library))
    }
    var body: some View {
        VStack(spacing: 0) {
            DesktopLocalMusicView(library: library, nowPlayingID: player.current?.id) { tracks, id in player.play(tracks, startingAt: id) }
            Divider()
            PreviewPlaybackBar(player: player)
        }
        .navigationSubtitle("本地音乐库独立预览")
        .tint(.red)
        .frame(minWidth: 860, minHeight: 620)
        .alert("无法播放", isPresented: Binding(get: { player.errorMessage != nil }, set: { if !$0 { player.errorMessage = nil } })) {
            Button("好") { player.errorMessage = nil }
        } message: { Text(player.errorMessage ?? "") }
    }
}

private struct PreviewPlaybackBar: View {
    let player: PreviewPlayer
    private let timer = Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()
    var body: some View {
            HStack(spacing: 18) {
                LocalMusicArtworkView(url: player.current?.artworkURL).frame(width: 52, height: 52)
                VStack(alignment: .leading, spacing: 5) {
                    Text(player.current?.title ?? "选择音乐开始播放").font(.headline).lineLimit(1)
                    Text(player.current?.artistName ?? "MeloX · 本地音乐库独立预览").font(.caption).foregroundStyle(.secondary)
                }
                .frame(width: 200, alignment: .leading)
                Button { player.next(-1) } label: { Image(systemName: "backward.end.fill") }
                Button { player.toggle() } label: { Image(systemName: player.playing ? "pause.fill" : "play.fill").font(.title2) }
                    .keyboardShortcut(.space, modifiers: [])
                Button { player.next() } label: { Image(systemName: "forward.end.fill") }
                VStack(spacing: 4) {
                    Slider(value: Binding(get: { player.elapsed }, set: { player.seek($0) }), in: 0...max(1, Double(player.current?.durationMS ?? 0) / 1000))
                        .accessibilityLabel("播放进度")
                    HStack {
                        Text(String(format: "%d:%02d", Int(player.elapsed) / 60, Int(player.elapsed) % 60))
                        Spacer()
                        Text(player.current?.durationText ?? "0:00")
                    }.font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                }
                .frame(maxWidth: 330)
                Spacer(minLength: 0)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 28).padding(.vertical, 14)
            .onReceive(timer) { _ in player.tick() }
    }
}

final class PreviewAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct LocalLibraryPreviewApp: App {
    @NSApplicationDelegateAdaptor(PreviewAppDelegate.self) private var delegate
    private let library: LocalMusicLibrary
    init() {
        let arguments = ProcessInfo.processInfo.arguments
        let root: URL
        if let offset = arguments.firstIndex(of: "--library"), arguments.indices.contains(offset + 1) {
            root = URL(fileURLWithPath: arguments[offset + 1])
        } else {
            root = URL.applicationSupportDirectory.appending(path: "MeloXLocalLibraryPreview/LocalMusic")
        }
        library = LocalMusicLibrary(root: root)
    }
    var body: some Scene {
        WindowGroup("MeloX · 本地音乐库预览") {
            NavigationStack { PreviewRoot(library: library) }
        }
        .defaultSize(width: 1120, height: 780)
        .windowToolbarStyle(.unified)
    }
}
