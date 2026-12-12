import SwiftUI

/// Stable scene ownership keeps launch and deep-link handling independent of
/// the heavy page content's visibility lifecycle.
struct DesktopMainWindowContent: View {
    @Environment(DesktopAppModel.self) private var model

    @State private var keepRootDuringTeardown = true

    var body: some View {
        @Bindable var ui = model.ui

        ZStack {
            if DesktopBackgroundPlaybackCheck.audioOnly {
                Color.clear
            } else if ui.isMainWindowContentVisible || keepRootDuringTeardown {
                DesktopRootView()
            } else {
                Color.clear
            }
        }
        .environment(\.desktopWindowContentVisible, ui.isMainWindowContentVisible)
        .transformEnvironment(\.accessibilityEnabled) { enabled in
            if DesktopBackgroundPlaybackCheck.exercisesAccessibility { enabled = true }
        }
        .background {
            DesktopWindowContentVisibility(isVisible: $ui.isMainWindowContentVisible)
                .frame(width: 0, height: 0)
        }
        .desktopLaunchExperience()
        .task(id: ui.isMainWindowContentVisible) {
            if ui.isMainWindowContentVisible {
                ui.setLibraryBrowsingVisible(true)
                keepRootDuringTeardown = true
                await LocalLibraryRuntime.shared.setBackgroundPlayback(false)
            } else {
                ui.setLibraryBrowsingVisible(false)
                // Give the mounted native list one update with empty rows before
                // detaching the navigation host and its AppKit reuse pool.
                do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
                keepRootDuringTeardown = false
                await Task.yield()
                if !Task.isCancelled && !ui.isMainWindowContentVisible {
                    let queuedIDs = Set(model.player.queue.map(\.id))
                    await LocalLibraryRuntime.shared.setBackgroundPlayback(true, retainingPlaybackIDs: queuedIDs)
                }
            }
        }
        .onChange(of: ui.isMainWindowContentVisible) { _, visible in
            model.library.setBrowsingVisible(visible)
            if !visible { model.home.releaseTransientData() }
        }
        .onOpenURL { url in
            guard let link = MusicDeepLink(url) else { return }
            ui.isNowPlayingPresented = false
            if model.settings.hasCompletedOnboarding { ui.sheet = nil }
            switch link.resource {
            case .song: ui.navigate(to: .song(link.id))
            case .playlist: ui.navigate(to: .playlist(link.id))
            case .album: ui.navigate(to: .album(link.id))
            case .artist: ui.navigate(to: .artist(link.id))
            }
        }
        // A window's view lifecycle must never cancel playback restoration.
        .task { await model.bootstrap() }
    }

}
