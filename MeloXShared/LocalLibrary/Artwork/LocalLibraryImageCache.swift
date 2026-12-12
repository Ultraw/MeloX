import Foundation
import ImageIO

/// Shared decoded covers; disk access and decoding stay on a bounded queue.
nonisolated final class LocalLibraryImageCache: @unchecked Sendable {
    static let shared = LocalLibraryImageCache()
    static let pixelSizes = [128, 256, 512, 800]
    static func pixelSize(for points: Double, scale: Double) -> Int {
        guard points.isFinite, scale.isFinite, points > 0, scale > 0 else { return 128 }
        return pixelSizes.first { Double($0) >= points * scale } ?? 800
    }
    private struct File: Hashable {
        let path: String
        let size: UInt64
        let modified: TimeInterval
        var cachePrefix: String { "\(path.utf8.count):\(path):\(size):\(modified):" }
        init?(_ url: URL) {
            guard let values = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let size = values[.size] as? NSNumber, let modified = values[.modificationDate] as? Date else { return nil }
            self.path = url.path; self.size = size.uint64Value; self.modified = modified.timeIntervalSince1970
        }
    }
    private final class Job: @unchecked Sendable {
        let pixels: Int
        var waiters: [Request]
        init(pixels: Int, waiter: Request) { self.pixels = pixels; waiters = [waiter] }
    }
    private final class Request: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<CGImage?, Never>?
        private var cancelled = false
        private var finished = false
        var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
        func install(_ value: CheckedContinuation<CGImage?, Never>) -> Bool {
            lock.lock()
            if cancelled { lock.unlock(); value.resume(returning: nil); return false }
            continuation = value; lock.unlock(); return true
        }
        func finish(_ image: CGImage?) {
            lock.lock()
            guard !finished else { lock.unlock(); return }
            finished = true
            let value = continuation; continuation = nil
            lock.unlock()
            value?.resume(returning: image)
        }
        func cancel() {
            lock.lock(); cancelled = true; lock.unlock()
            finish(nil)
        }
    }
    private let cache = NSCache<NSString, CGImage>()
    private let queue = OperationQueue()
    private let lock = NSLock()
    private var jobs: [File: [Int: Job]] = [:]
    private var generation: UInt64 = 0
    private let decoder: @Sendable (URL, Int) -> CGImage?

    init(costLimit: Int = 12 * 1024 * 1024,
         decoder: @escaping @Sendable (URL, Int) -> CGImage? = { LocalLibraryImageCache.decode($0, pixels: $1) }) {
        cache.totalCostLimit = costLimit
        queue.name = "MeloX.cover-decoding"
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .userInitiated
        self.decoder = decoder
    }
    /// Invalidates in-flight insertions as well as already decoded covers.
    func removeAll() {
        lock.lock()
        generation &+= 1
        cache.removeAllObjects()
        lock.unlock()
    }
    func image(for url: URL, pixels: Int) async -> CGImage? {
        let request = Request()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard request.install(continuation) else { return }
                queue.addOperation { [self] in
                    guard !request.isCancelled else { return }
                    guard let file = File(url) else { request.finish(nil); return }
                    let pixels = Self.pixelSizes.first { $0 >= pixels } ?? 800
                    lock.lock()
                    if let cached = cachedImage(file, pixels: pixels) {
                        lock.unlock(); request.finish(cached); return
                    }
                    if let existing = jobs[file]?.values.filter({ $0.pixels >= pixels }).min(by: { $0.pixels < $1.pixels }) {
                        existing.waiters.append(request)
                        lock.unlock(); return
                    }
                    let job = Job(pixels: pixels, waiter: request)
                    let jobGeneration = generation
                    jobs[file, default: [:]][pixels] = job
                    lock.unlock()
                    // Let queued requests join before expensive ImageIO work starts.
                    queue.addOperation { [self] in
                        lock.lock()
                        let needed = job.waiters.contains { !$0.isCancelled }
                        lock.unlock()
                        let decoded = needed ? autoreleasepool { decoder(url, pixels) } : nil
                        lock.lock()
                        var result = decoded
                        if let decoded, jobGeneration == generation {
                            if let larger = cachedImage(file, pixels: pixels) { result = larger }
                            else {
                                cache.setObject(decoded, forKey: (file.cachePrefix + String(pixels)) as NSString,
                                                cost: decoded.bytesPerRow * decoded.height)
                                for smaller in Self.pixelSizes where smaller < pixels {
                                    cache.removeObject(forKey: (file.cachePrefix + String(smaller)) as NSString)
                                }
                            }
                        }
                        let waiters = job.waiters
                        jobs[file]?[pixels] = nil
                        if jobs[file]?.isEmpty == true { jobs[file] = nil }
                        lock.unlock()
                        for waiter in waiters { waiter.finish(result) }
                    }
                }
            }
        } onCancel: { request.cancel() }
    }
    /// Called under lock so a smaller decode cannot replace a larger cached one.
    private func cachedImage(_ file: File, pixels: Int) -> CGImage? {
        for size in Self.pixelSizes where size >= pixels {
            if let image = cache.object(forKey: (file.cachePrefix + String(size)) as NSString) { return image }
        }
        return nil
    }
    static func decode(_ url: URL, pixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL,
            [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary)
    }
}
