import ImageIO
import SwiftUI

/// Decode to the display size before creating a SwiftUI image. AsyncImage's
/// resizable modifier alone does not limit the decoded source bitmap.
struct DesktopRemoteArtworkView: View {
    let url: URL?
    let pointSize: CGFloat
    let contentMode: ContentMode
    @Environment(\.displayScale) private var displayScale
    @State private var image: CGImage?
    @State private var loadedURL: URL?
    @State private var failed = false

    private struct Request: Equatable {
        let url: URL?
        let pixels: Int
    }

    var body: some View {
        let request = Request(url: url, pixels: LocalLibraryImageCache.pixelSize(
            for: Double(pointSize), scale: Double(displayScale)))
        ZStack {
            Color.secondary.opacity(0.10)
            if let image, loadedURL == url {
                Image(decorative: image, scale: 1)
                    .resizable().aspectRatio(contentMode: contentMode)
            } else if failed {
                Image("MeloXLogo").resizable().scaledToFit().padding(18)
            } else {
                Image(systemName: "music.note")
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(.tertiary)
            }
        }
        .task(id: request) {
            if loadedURL != url { image = nil }
            failed = false
            guard let url else { return }
            do {
                let decoded = try await DesktopRemoteArtworkLoader.shared.image(from: url, pixels: request.pixels)
                try Task.checkCancellation()
                image = decoded
                loadedURL = url
            } catch {
                guard !Task.isCancelled else { return }
                failed = true
            }
        }
        .onDisappear { image = nil; loadedURL = nil }
    }
}

private actor DesktopRemoteArtworkLoader {
    static let shared = DesktopRemoteArtworkLoader()

    func image(from url: URL, pixels: Int) async throws -> CGImage {
        let requestURL = ArtworkDataLoader.optimizedURL(url, preferredPixelSize: pixels)
        let request = URLRequest(url: requestURL, cachePolicy: .useProtocolCachePolicy, timeoutInterval: 20)
        let (data, response) = try await URLSession.shared.data(for: request)
        try Task.checkCancellation()
        guard let response = response as? HTTPURLResponse,
              (200..<300).contains(response.statusCode) else { throw URLError(.badServerResponse) }
        // Serial actor execution bounds simultaneous ImageIO decoding; URLSession
        // retains its disk cache, so scrolling does not require an original bitmap.
        return try autoreleasepool {
            guard let source = CGImageSourceCreateWithData(data as CFData,
                [kCGImageSourceShouldCache: false] as CFDictionary),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: pixels,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCacheImmediately: true
                  ] as CFDictionary) else { throw URLError(.cannotDecodeContentData) }
            return image
        }
    }
}
