import SwiftUI

/// Song-only feedback shares the persisted values used by context menus and smart playlists.
struct DesktopSongFeedback: View {
    let title: String
    let rating: Double
    let isFavorite: Bool
    let favoriteHint: String
    let isReadOnly: Bool
    let rate: (Int) async -> Void
    let toggleFavorite: () async -> Void
    var playerControlHeight: CGFloat? = nil
    private enum Control: Hashable { case favorite, rating(Int) }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focusedControl: Control?
    @State private var hoveredRating: Int?
    @State private var saving = false
    @State private var showingRating = false
    @State private var hoveringFeedback = false

    private var displayedRating: Int { hoveredRating ?? SongRating.filledDots(for: rating) }
    private var shouldHideRating: Bool { showingRating && !hoveringFeedback && focusedControl == nil && !saving }

    var body: some View {
        HStack(spacing: playerControlHeight == nil ? 3 : 8) {
            if showingRating {
                ratingControls
                    .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .trailing)))
            }
            favoriteControl
        }
        .fixedSize()
        .contentShape(.rect)
        .onHover { inside in
            let wasInside = hoveringFeedback
            hoveringFeedback = inside
            if wasInside && !inside { focusedControl = nil }
        }
        .onChange(of: focusedControl) { _, control in if control != nil { revealRating() } }
        .task(id: shouldHideRating) {
            guard shouldHideRating else { return }
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            guard !Task.isCancelled else { return }
            hoveredRating = nil
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) { showingRating = false }
        }
        .disabled(isReadOnly || saving)
    }

    private var ratingControls: some View {
        HStack(spacing: 0) {
            ForEach(1...5, id: \.self) { value in
                Button {
                    let updatedRating = rating == Double(value) ? 0 : value
                    saving = true
                    hoveredRating = nil
                    Task { await rate(updatedRating); saving = false }
                } label: {
                    Circle()
                        .fill(playerControlHeight == nil
                              ? (value <= displayedRating ? Color.primary : Color.secondary.opacity(0.45))
                              : Color.white.opacity(value <= displayedRating ? 1 : 0.45))
                        .frame(width: dotSize(selected: value <= displayedRating), height: dotSize(selected: value <= displayedRating))
                        .frame(width: playerControlHeight.map { $0 / 2 } ?? 10, height: playerControlHeight ?? 18)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .focused($focusedControl, equals: .rating(value))
                .onHover { inside in hoveredRating = inside ? value : nil }
                .help("当前 \(SongRating.text(rating)) 分 · " + (rating == Double(value) ? "清除评分" : "评为 \(value) 星"))
                .accessibilityLabel("\(title)：评为 \(value) 星")
                .accessibilityValue(rating == 0 ? "未评分" : "当前 \(SongRating.text(rating)) 分")
                .accessibilityAddTraits(rating == Double(value) ? .isSelected : [])
            }
        }
        .padding(.horizontal, playerControlHeight.map { $0 / 3 } ?? 0)
        .background(.white.opacity(playerControlHeight == nil ? 0 : 0.12), in: .capsule)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("歌曲评分")
    }

    private var favoriteControl: some View {
        Button {
            saving = true
            hoveredRating = nil
            Task { await toggleFavorite(); saving = false }
        } label: {
            Image(systemName: isFavorite ? "heart.fill" : "heart")
                .font(.system(size: playerControlHeight.map { $0 * 13 / 28 } ?? 11, weight: .semibold))
                .foregroundStyle(isFavorite ? Color.red : (playerControlHeight == nil ? Color.secondary : Color.white))
                .frame(width: playerControlHeight ?? 16, height: playerControlHeight ?? 18)
                .background(.white.opacity(playerControlHeight == nil ? 0 : 0.12), in: .circle)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .focused($focusedControl, equals: .favorite)
        .onHover { inside in if inside { revealRating() } }
        .help((isFavorite ? "取消收藏" : "收藏歌曲") + " · " + favoriteHint)
        .accessibilityLabel("\(isFavorite ? "取消收藏" : "收藏歌曲")：\(title)")
        .accessibilityValue(isFavorite ? "已收藏" : "未收藏")
        .accessibilityAction(named: Text("显示评分")) {
            revealRating()
            focusedControl = .rating(1)
        }
    }

    private func revealRating() {
        guard !showingRating else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) { showingRating = true }
    }

    private func dotSize(selected: Bool) -> CGFloat {
        guard let height = playerControlHeight else { return selected ? 5 : 3 }
        return height * (selected ? 0.22 : 0.15)
    }
}
