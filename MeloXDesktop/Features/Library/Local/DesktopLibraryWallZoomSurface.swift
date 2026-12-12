import AppKit
import QuartzCore
import SwiftUI

/// One temporary bitmap of the visible wall, not a bitmap of the whole library.
struct DesktopLibraryWallZoomSurface: NSViewRepresentable {
    let controller: Controller
    @Binding var level: Int
    let isEnabled: Bool
    let grid: LocalLibraryWallScale.Grid
    let itemCount: Int
    @MainActor private static let controllers = NSMapTable<NSWindow, Controller>.weakToWeakObjects()

    /// The toolbar slider uses the same transition as keyboard and trackpad.
    @MainActor static func requestLevel(_ value: Int, in window: NSWindow? = nil) -> Bool {
        var candidate = window ?? NSApp.keyWindow
        while let current = candidate {
            if let controller = controllers.object(forKey: current), controller.enabled {
                controller.jump(to: value); return true
            }
            candidate = current.parent
        }
        if window == nil, let main = NSApp.mainWindow,
           let controller = controllers.object(forKey: main), controller.enabled {
            controller.jump(to: value); return true
        }
        return false
    }

    func makeNSView(context: Context) -> MarkerView {
        let view = MarkerView()
        view.controller = controller
        return view
    }
    func updateNSView(_ view: MarkerView, context: Context) {
        let binding = $level
        controller.readLevel = { binding.wrappedValue }
        controller.commit = { value in
            var transaction = Transaction(); transaction.disablesAnimations = true
            withTransaction(transaction) { binding.wrappedValue = value }
        }
        controller.update(view, enabled: isEnabled, level: level, grid: grid, count: itemCount)
    }
    static func dismantleNSView(_ view: MarkerView, coordinator: ()) { view.controller?.disconnect() }

    final class MarkerView: NSView {
        weak var controller: Controller?
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { controller?.disconnect() } else { controller?.connect(self) }
        }
        override func layout() { super.layout(); controller?.geometryChanged() }
    }
    final class OverlayView: NSView {
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    @MainActor final class Controller {
        weak var marker: MarkerView?
        var readLevel: () -> Int = { 2 }
        var commit: (Int) -> Void = { _ in }
        fileprivate var enabled = false
        private weak var connectedWindow: NSWindow?
        private var level = 2
        private var grid = LocalLibraryWallScale.grid(containerWidth: 800, level: 2)
        private var count = 0
        private var monitor: Any?
        private var resignObserver: NSObjectProtocol?
        private var overlay: OverlayView?
        private var imageLayer: CALayer?
        private var cleanup: DispatchWorkItem?
        private var fallback: DispatchWorkItem?
        private var initialLevel = 2
        private var sourceGrid: LocalLibraryWallScale.Grid?
        private var sourceSize = CGSize.zero
        private var sourceAnchor: LocalLibraryWallScale.Anchor?
        private var viewportPoint = CGPoint.zero
        private var targetLevel: Int?
        private var gestureSequence = 0
        private(set) var gestureActive = false
        private(set) var snapshotCount = 0
        private(set) var lastCaptureMilliseconds = 0.0
        var hasOverlay: Bool { overlay != nil }

        func connect(_ view: MarkerView) {
            disconnect()
            marker = view
            guard let window = view.window else { return }
            connectedWindow = window
            DesktopLibraryWallZoomSurface.controllers.setObject(self, forKey: window)
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .scrollWheel]) { [weak self, weak window] event in
                guard let self, let window, let view = self.marker, event.window === view.window else { return event }
                if event.type == .scrollWheel { if !self.gestureActive { self.cancel() }; return event }
                guard self.enabled, view.window?.isKeyWindow == true, window.attachedSheet == nil,
                      NSApp.modalWindow == nil,
                      event.modifierFlags.intersection([.command, .control, .option]) == .command else { return event }
                let step: Int
                switch event.charactersIgnoringModifiers {
                case "+", "=": step = 1
                case "-": step = -1
                default: return event
                }
                if !self.gestureActive { self.step(step) }
                return nil
            }
            resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification,
                object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.cancel() }
                }
        }
        func disconnect() {
            if let window = connectedWindow, DesktopLibraryWallZoomSurface.controllers.object(forKey: window) === self {
                DesktopLibraryWallZoomSurface.controllers.removeObject(forKey: window)
            }
            connectedWindow = nil
            if let monitor { NSEvent.removeMonitor(monitor) }; monitor = nil
            if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }; resignObserver = nil
            cancel()
        }
        func update(_ view: MarkerView, enabled: Bool, level: Int, grid: LocalLibraryWallScale.Grid, count: Int) {
            if marker !== view { connect(view) }
            if !enabled || self.count != count { cancel() }
            self.enabled = enabled; self.level = level; self.grid = grid; self.count = count
            if targetLevel == level { DispatchQueue.main.async { [weak self] in self?.settleIfReady() } }
        }
        func geometryChanged() {
            if hasOverlay, let marker, abs(marker.bounds.width - sourceSize.width) > 0.5 { cancel(); return }
            settleIfReady()
        }
        func preview(magnification: Double, anchor: UnitPoint, level: Int) {
            if !gestureActive { begin(level: level, anchor: anchor); gestureSequence &+= 1; gestureActive = true }
            let scale = LocalLibraryWallScale.preview(from: initialLevel, magnification: magnification)
            setScale(scale)
        }
        func end(magnification: Double) {
            guard gestureActive else { return }
            gestureActive = false
            change(to: LocalLibraryWallScale.pinching(from: initialLevel, current: initialLevel, magnification: magnification))
        }
        func cancelGestureIfNeeded() {
            guard gestureActive else { return }
            // SwiftUI may reset GestureState before delivering onEnded.
            let sequence = gestureSequence
            DispatchQueue.main.async { [weak self] in
                guard let self, self.gestureActive, self.gestureSequence == sequence else { return }
                self.gestureActive = false; self.targetLevel = nil
                self.finish(scale: 1)
            }
        }
        func step(_ amount: Int) {
            jump(to: LocalLibraryWallScale.stepping(readLevel(), by: amount))
        }
        func jump(to value: Int) {
            let before = readLevel(), after = LocalLibraryWallScale.clamped(value)
            guard before != after else { return }
            if let opacity = overlay?.layer?.presentation()?.opacity, opacity < 0.9 { cancel() }
            if sourceGrid == nil { begin(level: before, anchor: nil) }
            if let sourceGrid, let marker {
                let next = LocalLibraryWallScale.grid(containerWidth: Double(marker.bounds.width), level: after)
                animateScale(next.tileWidth / sourceGrid.tileWidth)
            }
            change(to: after)
        }
        private func begin(level: Int, anchor: UnitPoint?) {
            cancel()
            initialLevel = level; sourceGrid = grid
            guard let marker, let scroll = marker.enclosingScrollView, let document = scroll.documentView else { return }
            sourceSize = marker.bounds.size
            let visible = marker.visibleRect.intersection(marker.bounds)
            guard visible.width > 1, visible.height > 1 else { return }
            let point = anchor.map { CGPoint(x: marker.bounds.width * $0.x, y: marker.bounds.height * $0.y) }
                ?? CGPoint(x: visible.midX, y: visible.midY)
            let clipPoint = marker.convert(point, to: scroll.contentView)
            viewportPoint = CGPoint(x: clipPoint.x - scroll.contentView.bounds.minX, y: clipPoint.y - scroll.contentView.bounds.minY)
            sourceAnchor = LocalLibraryWallScale.anchor(grid: grid, count: count,
                height: Double(marker.bounds.height), x: Double(point.x), y: Double(point.y))
            guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
            let scale = marker.window?.backingScaleFactor ?? 2
            guard visible.width * visible.height * scale * scale <= 16_000_000 else { return }
            let rect = marker.convert(visible, to: document).intersection(document.bounds)
            let started = CACurrentMediaTime()
            let image: CGImage? = autoreleasepool {
                guard let bitmap = document.bitmapImageRepForCachingDisplay(in: rect) else { return nil }
                document.cacheDisplay(in: rect, to: bitmap)
                return bitmap.cgImage
            }
            lastCaptureMilliseconds = (CACurrentMediaTime() - started) * 1_000
            guard let image else { return }
            let view = OverlayView(frame: marker.convert(visible, to: scroll))
            view.wantsLayer = true
            view.layer?.isGeometryFlipped = true
            view.layer?.masksToBounds = true
            marker.effectiveAppearance.performAsCurrentDrawingAppearance {
                view.layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
            }
            let layer = CALayer()
            layer.contents = image; layer.contentsScale = scale; layer.contentsGravity = .resize
            layer.bounds = CGRect(origin: .zero, size: visible.size)
            layer.anchorPoint = CGPoint(x: (point.x - visible.minX) / visible.width, y: (point.y - visible.minY) / visible.height)
            layer.position = CGPoint(x: point.x - visible.minX, y: point.y - visible.minY)
            view.layer?.addSublayer(layer)
            scroll.addSubview(view, positioned: .above, relativeTo: scroll.contentView)
            overlay = view; imageLayer = layer; snapshotCount += 1
            CATransaction.flush()
        }
        private func change(to value: Int) {
            cleanup?.cancel(); fallback?.cancel()
            guard value != readLevel() else { finish(scale: 1); return }
            targetLevel = value
            commit(value)
            // Surface updates/layout normally finish on the next turn. Never
            // leave an overlay stuck if a platform view does not report layout.
            let task = DispatchWorkItem { [weak self] in self?.settleIfReady(force: true) }
            fallback = task
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: task)
        }
        private func settleIfReady(force: Bool = false) {
            guard let targetLevel, targetLevel == level, let marker else { return }
            if !force, marker.bounds.size == sourceSize, grid != sourceGrid { return }
            self.targetLevel = nil; fallback?.cancel(); fallback = nil
            if let anchor = sourceAnchor, let scroll = marker.enclosingScrollView,
               let y = LocalLibraryWallScale.position(of: anchor, grid: grid, count: count, height: Double(marker.bounds.height)) {
                let location = marker.convert(CGPoint(x: 0, y: y), to: scroll.contentView)
                var bounds = scroll.contentView.bounds
                bounds.origin.y = location.y - viewportPoint.y
                let constrained = scroll.contentView.constrainBoundsRect(bounds)
                scroll.contentView.scroll(to: constrained.origin)
                scroll.reflectScrolledClipView(scroll.contentView)
            }
            finish(scale: grid.tileWidth / (sourceGrid?.tileWidth ?? grid.tileWidth))
        }
        private func setScale(_ scale: Double) {
            guard let imageLayer else { return }
            CATransaction.begin(); CATransaction.setDisableActions(true)
            imageLayer.setAffineTransform(CGAffineTransform(scaleX: scale, y: scale))
            CATransaction.commit()
        }
        private func finish(scale: Double) {
            guard let layer = imageLayer else { cancel(); return }
            cleanup?.cancel()
            animateScale(scale)
            CATransaction.begin(); CATransaction.setDisableActions(true)
            layer.opacity = 1; overlay?.layer?.opacity = 0
            CATransaction.commit()
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1; fade.toValue = 0; fade.beginTime = CACurrentMediaTime() + 0.04
            fade.duration = 0.12; fade.fillMode = .both
            overlay?.layer?.add(fade, forKey: "wall.fade")
            let task = DispatchWorkItem { [weak self] in self?.cancel() }
            cleanup = task
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: task)
        }
        private func animateScale(_ scale: Double) {
            guard let layer = imageLayer else { return }
            let current = layer.presentation()?.affineTransform().a ?? layer.affineTransform().a
            CATransaction.begin(); CATransaction.setDisableActions(true)
            layer.setAffineTransform(CGAffineTransform(scaleX: scale, y: scale))
            overlay?.layer?.removeAnimation(forKey: "wall.fade"); overlay?.layer?.opacity = 1
            CATransaction.commit()
            let transform = CABasicAnimation(keyPath: "transform.scale")
            transform.fromValue = current; transform.toValue = scale; transform.duration = 0.16
            transform.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(transform, forKey: "wall.zoom")
            CATransaction.flush()
        }
        func cancel() {
            cleanup?.cancel(); cleanup = nil; fallback?.cancel(); fallback = nil
            overlay?.removeFromSuperview(); overlay = nil; imageLayer = nil
            sourceGrid = nil; sourceAnchor = nil; targetLevel = nil; gestureActive = false
        }
    }
}
