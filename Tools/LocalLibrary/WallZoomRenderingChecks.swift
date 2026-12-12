import AppKit
import SwiftUI

/// An isolated, offscreen host. No real library, account, audio or app preferences.
@main @MainActor struct WallZoomRenderingChecks {
    static func main() throws {
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        let suite = "MeloX.WallZoomChecks.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(2, forKey: "localLibrary.v2.wallSize")
        let hosting = NSHostingView(rootView: ScrollView {
            VStack(spacing: 0) {
                Color.white.frame(height: 120)
                DesktopLibraryWallLayout(isEnabled: true, itemCount: 3000) { width in
                    ForEach(0..<3000, id: \.self) { item in
                        VStack(spacing: 0) {
                            Color.green.frame(height: width)
                            Text("Cover \(item)").frame(height: 60)
                        }.id("track:\(item)")
                    }
                }
            }
        }.defaultAppStorage(defaults))
        let window = NSWindow(contentRect: CGRect(x: -5000, y: -5000, width: 900, height: 650),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.orderFront(nil)
        defer { window.orderOut(nil); window.close() }
        func pump(_ duration: Double) { RunLoop.main.run(until: Date().addingTimeInterval(duration)) }
        func marker(in view: NSView) -> DesktopLibraryWallZoomSurface.MarkerView? {
            if let value = view as? DesktopLibraryWallZoomSurface.MarkerView { return value }
            return view.subviews.lazy.compactMap { marker(in: $0) }.first
        }
        hosting.layoutSubtreeIfNeeded(); pump(0.25)
        guard let marker = marker(in: hosting), let driver = marker.controller,
              let scroll = marker.enclosingScrollView else { fatalError("Native wall marker not attached to scroll view") }
        precondition(marker.bounds.height > 10_000 && marker.visibleRect.height > 0)
        for index in 0..<120 {
            driver.preview(magnification: 1 + Double(index) / 600, anchor: .init(x: 0.5, y: 0.001), level: 2)
        }
        precondition(defaults.integer(forKey: "localLibrary.v2.wallSize") == 2, "Preview must not reflow or persist levels")
        precondition(driver.snapshotCount == 1 && driver.hasOverlay, "120 updates must reuse one viewport bitmap")
        guard let overlay = scroll.subviews.first(where: { $0 is DesktopLibraryWallZoomSurface.OverlayView }),
              let contents = overlay.layer?.sublayers?.first?.contents else { fatalError("Missing preview bitmap") }
        let image = contents as! CGImage
        precondition(image.width <= 1900 && image.height <= 1400, "Snapshot must be viewport-sized, never library-sized")
        let pixels = NSBitmapImageRep(cgImage: image)
        let sample = pixels.colorAt(x: min(100, image.width - 1), y: min(100, image.height - 1))!
        precondition(sample.alphaComponent > 0.8, "SwiftUI contents must actually appear in the bitmap")
        if CommandLine.arguments.contains("--artifacts") {
            let directory = URL(fileURLWithPath: "build/wall-fluidity")
            try pixels.representation(using: .png, properties: [:])!.write(to: directory.appendingPathComponent("viewport-cache.png"))
            if let composite = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) {
                hosting.cacheDisplay(in: hosting.bounds, to: composite)
                try composite.representation(using: .png, properties: [:])!.write(to: directory.appendingPathComponent("native-preview.png"))
            }
        }
        let captureTime = driver.lastCaptureMilliseconds
        driver.end(magnification: 1.26); driver.cancelGestureIfNeeded(); pump(0.5)
        precondition(defaults.integer(forKey: "localLibrary.v2.wallSize") == 3)
        precondition(!driver.hasOverlay && !driver.gestureActive, "Completion must remove the preview")

        scroll.contentView.scroll(to: CGPoint(x: 0, y: 5000)); scroll.reflectScrolledClipView(scroll.contentView); pump(0.1)
        let visible = marker.visibleRect
        let start = LocalLibraryWallScale.grid(containerWidth: Double(marker.bounds.width), level: 3)
        let anchor = LocalLibraryWallScale.anchor(grid: start, count: 3000, height: Double(marker.bounds.height),
            x: Double(visible.midX), y: Double(visible.midY))!
        driver.preview(magnification: 1.1, anchor: .init(x: visible.midX / marker.bounds.width, y: visible.midY / marker.bounds.height), level: 3)
        driver.end(magnification: 1.28); pump(0.5)
        precondition(defaults.integer(forKey: "localLibrary.v2.wallSize") == 4)
        let next = LocalLibraryWallScale.grid(containerWidth: Double(marker.bounds.width), level: 4)
        let after = marker.visibleRect
        let preserved = LocalLibraryWallScale.anchor(grid: next, count: 3000, height: Double(marker.bounds.height),
            x: Double(after.midX), y: Double(after.midY))!
        precondition(anchor.item / next.columns == preserved.item / next.columns, "Zoom must preserve the row under the viewport anchor")
        driver.step(-1); driver.step(1); pump(0.5)
        precondition(defaults.integer(forKey: "localLibrary.v2.wallSize") == 4 && !driver.hasOverlay)
        let captures = driver.snapshotCount
        driver.step(1)
        precondition(driver.snapshotCount == captures, "A key at the limit must not capture another bitmap")
        driver.preview(magnification: 0.9, anchor: .center, level: 4)
        driver.cancelGestureIfNeeded(); pump(0.3)
        precondition(defaults.integer(forKey: "localLibrary.v2.wallSize") == 4 && !driver.hasOverlay)
        precondition(DesktopLibraryWallZoomSurface.requestLevel(2, in: window))
        pump(0.5)
        precondition(defaults.integer(forKey: "localLibrary.v2.wallSize") == 2 && !driver.hasOverlay)
        driver.preview(magnification: 1.05, anchor: .center, level: 2)
        driver.cancelGestureIfNeeded(); driver.end(magnification: 1)
        driver.preview(magnification: 1.05, anchor: .center, level: 2)
        pump(0.02)
        precondition(driver.gestureActive, "A previous gesture's deferred cancellation must not cancel the next one")
        driver.cancelGestureIfNeeded(); pump(0.3)
        print("Native wall: 3000 cells, 120 preview updates / 1 snapshot, viewport \(image.width)x\(image.height), capture \(captureTime) ms")
        print("Native wall: commit, cancellation, repeated keys, slider, zoom limit and scrolled anchor passed")
        driver.disconnect()
        precondition(!DesktopLibraryWallZoomSurface.requestLevel(1, in: window), "Disconnected windows must leave the registry")
    }
}
