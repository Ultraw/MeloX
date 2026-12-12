import XCTest
import ImageIO
import UniformTypeIdentifiers
@testable import MeloXLocalLibrary

final class ImageCacheTests: XCTestCase {
    private final class DecoderProbe: @unchecked Sendable {
        let started = XCTestExpectation(description: "Image decoder started")
        let gate: DispatchSemaphore?
        private let lock = NSLock()
        private var calls = 0
        var count: Int { lock.lock(); defer { lock.unlock() }; return calls }
        init(block: Bool = false) { gate = block ? DispatchSemaphore(value: 0) : nil }
        func decode(_ url: URL, pixels: Int) -> CGImage? {
            lock.lock(); calls += 1; let first = calls == 1; lock.unlock()
            if first { started.fulfill() }
            if let gate { _ = gate.wait(timeout: .now() + 5) }
            return LocalLibraryImageCache.decode(url, pixels: pixels)
        }
    }
    private func fixture(width: Int = 1200) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("MeloX-cover-\(UUID()).png")
        try writeImage(width: width, to: url)
        return url
    }
    private func writeImage(width: Int, to url: URL) throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: width, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.7, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: width))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }

    func testConcurrentRequestsShareDecodeWhileCancellationIsIndependent() async throws {
        let url = try fixture(); defer { try? FileManager.default.removeItem(at: url) }
        let probe = DecoderProbe(block: true)
        let cache = LocalLibraryImageCache(decoder: { probe.decode($0, pixels: $1) })
        let owner = Task { await cache.image(for: url, pixels: 800) }
        await fulfillment(of: [probe.started], timeout: 3)
        let followers = (0..<32).map { _ in Task { await cache.image(for: url, pixels: 512) } }
        owner.cancel()
        try await Task.sleep(for: .milliseconds(50))
        probe.gate?.signal()
        let cancelled = await owner.value
        XCTAssertNil(cancelled)
        var images: [CGImage] = []
        for follower in followers {
            let value = await follower.value
            images.append(try XCTUnwrap(value))
        }
        XCTAssertEqual(images.count, 32)
        XCTAssertTrue(images.allSatisfy { $0 === images[0] && $0.width == 800 })
        XCTAssertEqual(probe.count, 1, "Duplicate visible cells must share the in-flight larger image")
    }
    func testZoomOutReusesLargerImageAndZoomInUpgradesOnlyOnce() async throws {
        let url = try fixture(); defer { try? FileManager.default.removeItem(at: url) }
        let probe = DecoderProbe()
        let cache = LocalLibraryImageCache(decoder: { probe.decode($0, pixels: $1) })
        let smallValue = await cache.image(for: url, pixels: 128)
        let small = try XCTUnwrap(smallValue)
        let largeValue = await cache.image(for: url, pixels: 800)
        let large = try XCTUnwrap(largeValue)
        XCTAssertEqual(small.width, 128)
        XCTAssertEqual(large.width, 800)
        for pixels in [512, 256, 128, 512, 800] {
            let reused = await cache.image(for: url, pixels: pixels)
            XCTAssertTrue(reused === large)
        }
        XCTAssertEqual(probe.count, 2)
    }
    func testChangedOrMissingFileDoesNotReturnStaleCachedCover() async throws {
        let url = try fixture(width: 80); defer { try? FileManager.default.removeItem(at: url) }
        let cache = LocalLibraryImageCache()
        let before = await cache.image(for: url, pixels: 256)
        XCTAssertEqual(before?.width, 80)
        try writeImage(width: 640, to: url)
        let after = await cache.image(for: url, pixels: 256)
        XCTAssertEqual(after?.width, 256)
        try FileManager.default.removeItem(at: url)
        let missing = await cache.image(for: url, pixels: 256)
        XCTAssertNil(missing)
    }
    func testDecodeFailureCanRecoverAfterFileReplacement() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("MeloX-invalid-cover-\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("invalid image".utf8).write(to: url)
        let cache = LocalLibraryImageCache()
        let failed = await cache.image(for: url, pixels: 256)
        XCTAssertNil(failed)
        try writeImage(width: 300, to: url)
        let recovered = await cache.image(for: url, pixels: 256)
        XCTAssertEqual(recovered?.width, 256)
    }
    func testPixelBucketsHandleRetinaAndInvalidGeometry() {
        XCTAssertEqual(LocalLibraryImageCache.pixelSize(for: 110, scale: 2), 256)
        XCTAssertEqual(LocalLibraryImageCache.pixelSize(for: 150, scale: 2), 512)
        XCTAssertEqual(LocalLibraryImageCache.pixelSize(for: 280, scale: 2), 800)
        XCTAssertEqual(LocalLibraryImageCache.pixelSize(for: .nan, scale: 2), 128)
        XCTAssertEqual(LocalLibraryImageCache.pixelSize(for: 0, scale: 2), 128)
        XCTAssertEqual(LocalLibraryImageCache.pixelSize(for: 10000, scale: 2), 800)
    }

    func testPurgeDuringDecodeDoesNotRefillCache() async throws {
        let url = try fixture(); defer { try? FileManager.default.removeItem(at: url) }
        let probe = DecoderProbe(block: true)
        let cache = LocalLibraryImageCache(decoder: { probe.decode($0, pixels: $1) })
        let loading = Task { await cache.image(for: url, pixels: 256) }
        await fulfillment(of: [probe.started], timeout: 3)
        cache.removeAll()
        probe.gate?.signal()
        let first = await loading.value
        XCTAssertNotNil(first, "Purging must not interrupt an active image consumer")
        probe.gate?.signal()
        let second = await cache.image(for: url, pixels: 256)
        XCTAssertNotNil(second)
        XCTAssertEqual(probe.count, 2, "The decode begun before purge must not repopulate the cache")
        cache.removeAll()
        probe.gate?.signal()
        let third = await cache.image(for: url, pixels: 256)
        XCTAssertNotNil(third)
        XCTAssertEqual(probe.count, 3, "A completed cached image must also be released")
    }
}
