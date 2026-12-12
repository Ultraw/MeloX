import SwiftUI

/// Local songs use the same persisted choice and optional cloud sync as the library.
struct DesktopBottomSongFavorite: View {
    @Environment(DesktopAppModel.self) private var appModel
    let song: Song
    @State private var local = DesktopLibraryModel()
    @State private var saving = false

    private var track: LocalTrack? {
        local.snapshot.tracks.first { Int($0.playbackID) == song.id }
    }
    private var isFavorite: Bool {
        if song.id > 0 { return appModel.library.contains(song: song) }
        guard let track else { return false }
        return local.snapshot.userContent.favorites.contains(.init(kind: .song, key: track.id.uuidString))
    }

    var body: some View {
        Button {
            if song.id > 0 { appModel.library.toggle(song: song) }
            else if let track {
                saving = true
                Task {
                    await local.favorite(.init(scope: .songs, title: track.title, tracks: [track]))
                    saving = false
                }
            }
        } label: {
            Image(systemName: isFavorite ? "heart.fill" : "heart")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(isFavorite ? Color.red : Color.secondary)
                .frame(width: 28, height: 36)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(saving || (song.id <= 0 && (track == nil || local.busy || local.snapshot.readOnlyReason != nil)))
        .help(isFavorite ? "取消收藏" : "收藏歌曲")
        .accessibilityLabel("\(isFavorite ? "取消收藏" : "收藏歌曲")：\(song.name)")
        .accessibilityValue(isFavorite ? "已收藏" : "未收藏")
        .task(id: song.id) {
            guard song.id <= 0 else { return }
            local.showFeedback(for: song.id)
            if local.loadState != .ready { await local.load() }
            local.configureCloudFavorites(api: appModel.api, library: appModel.library, settings: appModel.settings)
            await local.reload()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { break }
                await local.reload()
            }
        }
        .alert("收藏未能保存", isPresented: Binding(
            get: { local.error != nil }, set: { if !$0 { local.error = nil } }
        )) {
            Button("好", role: .cancel) { local.error = nil }
        } message: { Text(local.error ?? "") }
    }
}

/// Renders one persistent player above the sidebar's native tab host.
/// The shell aligns it with the content column, independent of navigation.
struct DesktopGlobalBottomPlayer: View {
    @Environment(DesktopAppModel.self) private var model

    var body: some View {
        if model.player.currentSong != nil {
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                DesktopBottomPlayer()
                    .frame(width: DesktopBottomPlayerMetrics.outerWidth)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity)
            .padding(.leading, 24)
            .padding(.trailing, 24)
            .padding(.bottom, 10)
        }
    }

}

/// Reserves content space for the single player bar rendered by the app shell.
struct DesktopTabBottomPlayerInset: View {
    @Environment(DesktopAppModel.self) private var model

    var body: some View {
        if model.player.currentSong != nil {
            Color.clear
                .frame(height: insetHeight)
                .accessibilityHidden(true)
        }
    }

    private var insetHeight: CGFloat {
        model.player.playbackIssue == nil
            ? DesktopBottomPlayerMetrics.regularGlobalInsetHeight
            : DesktopBottomPlayerMetrics.issueGlobalInsetHeight
    }
}

struct DesktopBottomPlayer: View {
    @Environment(DesktopAppModel.self) private var model
    @State private var isVolumeExpanded = false

    var body: some View {
        surfacedPlayer
            .shadow(color: .black.opacity(0.10), radius: 14, y: 7)
    }

    @ViewBuilder
    private var surfacedPlayer: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: 0) {
                playerContent
                    .glassEffect(
                        .regular,
                        in: .rect(cornerRadius: 27)
                    )
            }
        } else {
            playerContent
                .background(
                    .regularMaterial,
                    in: .rect(cornerRadius: 27, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 27, style: .continuous)
                        .stroke(.white.opacity(0.42), lineWidth: 0.65)
                }
        }
    }

    private var playerContent: some View {
        VStack(spacing: 0) {
            if let issue = model.player.playbackIssue {
                HStack {
                    Label(issue.message, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                    Spacer()
                    Button("ui.common.retry") { Task { await model.player.retry() } }
                    Button {
                        model.player.dismissPlaybackIssue()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 18)
                .padding(.top, 8)
            }

            HStack(spacing: 0) {
                DesktopPlaybackControls()
                    .frame(width: DesktopBottomPlayerMetrics.transportWidth)

                Color.clear
                    .frame(width: DesktopBottomPlayerMetrics.clusterSpacing)

                if let song = model.player.currentSong {
                    DesktopBottomMetadataSlot(song: song) {
                        model.ui.isNowPlayingPresented = true
                    }
                    .frame(maxWidth: .infinity)
                }

                Color.clear
                    .frame(width: DesktopBottomPlayerMetrics.clusterSpacing)

                if !isVolumeExpanded {
                    inspectorButton(
                        .lyrics,
                        systemImage: "quote.bubble",
                        title: L10n.string("ui.desktop.commands.show_lyrics")
                    )

                    Color.clear.frame(
                        width: DesktopBottomPlayerMetrics
                            .trailingControlSpacing
                    )

                    inspectorButton(
                        .queue,
                        systemImage: "list.bullet",
                        title: L10n.string("ui.desktop.commands.show_queue")
                    )

                    Color.clear.frame(
                        width: DesktopBottomPlayerMetrics
                            .trailingControlSpacing
                    )
                }

                DesktopVolumeControl(isExpanded: $isVolumeExpanded)
            }
            .padding(.horizontal, DesktopBottomPlayerMetrics.horizontalInset)
            .frame(
                width: DesktopBottomPlayerMetrics.outerWidth,
                height: DesktopBottomPlayerMetrics.outerHeight
            )
        }
    }

    private func inspectorButton(
        _ destination: DesktopInspector,
        systemImage: String,
        title: String
    ) -> some View {
        let isSelected = model.ui.inspector == destination

        return Button {
            model.ui.toggleInspector(destination)
        } label: {
            Image(systemName: systemImage)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(isSelected ? Color.red : Color.primary)
                .frame(width: 36, height: 36)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityValue(
            isSelected
                ? L10n.string("ui.common.selected")
                : L10n.string("ui.common.not_selected")
        )
    }
}
