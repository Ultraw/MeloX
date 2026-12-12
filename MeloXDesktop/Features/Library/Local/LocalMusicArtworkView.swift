import SwiftUI
import ImageIO

typealias LocalMusicViewState<Value> = SwiftUI.State<Value>

/// Wall cells provide a width, avoiding per-cover geometry and provisional decodes.
struct LocalMusicArtworkView: View {
    let url: URL?
    var circular = false
    var pointSize: CGFloat?
    @State private var loaded: Loaded?
    @State private var measuredPixels = 128
    @Environment(\.displayScale) private var displayScale
    private struct Loaded {
        let url: URL
        let pixels: Int
        let image: CGImage
    }
    private var pixels: Int {
        pointSize.map { LocalLibraryImageCache.pixelSize(for: Double($0), scale: Double(displayScale)) } ?? measuredPixels
    }
    private var requestKey: String { (url?.path ?? "") + ":" + String(pixels) }

    var body: some View {
        ZStack {
            Color.secondary.opacity(0.09)
            if let loaded, loaded.url == url {
                Image(decorative: loaded.image, scale: 1).resizable().scaledToFill()
            } else {
                Image(systemName: circular ? "person.fill" : "music.note")
                    .font(.system(size: 34, weight: .light)).foregroundStyle(.secondary.opacity(0.5))
            }
        }
        .aspectRatio(1, contentMode: .fit).clipped()
        .clipShape(.rect(cornerRadius: circular ? 10_000 : 9))
        .background {
            if pointSize == nil {
                GeometryReader { geometry in
                    Color.clear.onAppear { measure(geometry.size.width) }
                        .onChange(of: geometry.size.width) { _, width in measure(width) }
                }
            }
        }
        .task(id: requestKey) {
            guard let url else { loaded = nil; return }
            let target = pixels
            if let loaded, loaded.url == url {
                if loaded.pixels >= target { return }
                // Keep the existing cover during rapid keyboard/slider changes.
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            }
            let image = await LocalLibraryImageCache.shared.image(for: url, pixels: target)
            guard !Task.isCancelled, let image else { return }
            var transaction = Transaction(); transaction.disablesAnimations = true
            withTransaction(transaction) {
                loaded = Loaded(url: url, pixels: max(target, max(image.width, image.height)), image: image)
            }
        }
        // Lazy containers retain cell state after it leaves the viewport.
        // The bounded shared cache is the only owner of reusable offscreen covers.
        .onDisappear { loaded = nil }
    }
    private func measure(_ width: CGFloat) {
        let target = LocalLibraryImageCache.pixelSize(for: Double(width), scale: Double(displayScale))
        if target != measuredPixels { measuredPixels = target }
    }
}
