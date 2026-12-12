import AppKit
import Darwin
import SwiftUI

private struct DesktopWindowContentVisibleKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var desktopWindowContentVisible: Bool {
        get { self[DesktopWindowContentVisibleKey.self] }
        set { self[DesktopWindowContentVisibleKey.self] = newValue }
    }
}

/// A window can be inactive but still visible. Only suspend covered, hidden,
/// minimized or closed windows; keep a short grace period for window switching.
struct DesktopWindowContentVisibility: NSViewRepresentable {
    @Binding var isVisible: Bool

    func makeNSView(context: Context) -> ObserverView { ObserverView() }

    func updateNSView(_ view: ObserverView, context: Context) {
        let binding = $isVisible
        view.publish = { binding.wrappedValue = $0 }
    }

    static func dismantleNSView(_ view: ObserverView, coordinator: ()) {
        view.disconnect()
    }

    final class ObserverView: NSView {
        var publish: ((Bool) -> Void)?
        private var observers: [NSObjectProtocol] = []
        private var pending: Task<Void, Never>?

        override var acceptsFirstResponder: Bool { true }
        override var canBecomeKeyView: Bool { false }

        private func retireTableFocus() {
            guard let window, window.attachedSheet == nil,
                  let view = window.firstResponder as? NSView else { return }
            var cursor: NSView? = view
            while let ancestor = cursor {
                if ancestor is NSTableView {
                    window.makeFirstResponder(self)
                    return
                }
                cursor = ancestor.superview
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            disconnect()
            guard let window else { return }
            for name in [NSWindow.didChangeOcclusionStateNotification,
                         NSWindow.didMiniaturizeNotification,
                         NSWindow.didBecomeKeyNotification,
                         NSWindow.didResignKeyNotification,
                         NSWindow.willBeginSheetNotification,
                         NSWindow.didEndSheetNotification,
                         NSWindow.didDeminiaturizeNotification,
                         NSWindow.willCloseNotification] {
                observers.append(NotificationCenter.default.addObserver(
                    forName: name, object: window, queue: .main
                ) { [weak self] notification in
                    let closing = notification.name == NSWindow.willCloseNotification
                    MainActor.assumeIsolated { self?.schedule(closing: closing) }
                })
            }
            for name in [NSApplication.didHideNotification, NSApplication.didUnhideNotification,
                         NSApplication.didBecomeActiveNotification] {
                observers.append(NotificationCenter.default.addObserver(
                    forName: name, object: nil, queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.schedule() }
                })
            }
            for (name, object): (Notification.Name, AnyObject) in [
                (NSApplication.willHideNotification, NSApp as AnyObject),
                (NSWindow.willMiniaturizeNotification, window)
            ] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.retireTableFocus() }
                })
            }
            schedule()
        }

        func disconnect() {
            pending?.cancel()
            pending = nil
            observers.forEach(NotificationCenter.default.removeObserver)
            observers.removeAll()
        }

        private var contentIsVisible: Bool {
            guard let window else { return false }
            // Preserve import/edit dialogs and their owning state until dismissed.
            if window.attachedSheet != nil { return true }
            return !NSApp.isHidden && window.isVisible && !window.isMiniaturized
                && (window.occlusionState.contains(.visible) || window.isKeyWindow)
        }

        private func schedule(closing: Bool = false) {
            pending?.cancel()
            let visible = !closing && contentIsVisible
            if closing {
                // Closing may detach this observer before the grace task runs.
                // Publish now so the stable scene owner can retire the library.
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { publish?(false) }
            }
            pending = Task { @MainActor [weak self] in
                if !visible && !closing {
                    do { try await Task.sleep(for: .seconds(2)) } catch { return }
                } else {
                    await Task.yield()
                }
                guard !Task.isCancelled, let self else { return }
                // Activation and minimization notifications can arrive before
                // AppKit settles occlusion. Never publish a stale hidden result.
                let visible = !closing && self.contentIsVisible
                var transaction = Transaction()
                transaction.disablesAnimations = true
                transaction.animation = nil
                if !visible { self.retireTableFocus() }
                withTransaction(transaction) { self.publish?(visible) }
                if !visible {
                    // Let SwiftUI drop its image references before purging reuse caches.
                    do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                    self.window?.recalculateKeyViewLoop()
                    DesktopMemoryMaintenance.releaseArtwork()
                    DesktopMemoryMaintenance.finishWindowTeardown()
                    // Return already-free allocator pages after views release objects.
                    _ = await Task.detached(priority: .utility) {
                        malloc_zone_pressure_relief(nil, 0)
                    }.value
                    // AppKit may retire native list backing stores on a later run-loop turn.
                    do { try await Task.sleep(for: .seconds(4)) } catch { return }
                    DesktopMemoryMaintenance.releaseArtwork()
                    _ = await Task.detached(priority: .utility) {
                        malloc_zone_pressure_relief(nil, 0)
                    }.value
                }
            }
        }
    }
}

enum DesktopMemoryMaintenance {
    /// AppKit drains its outer autorelease pool at event boundaries. After the
    /// last window is hidden there may be no further user events for hours.
    @MainActor static func finishWindowTeardown() {
        if let event = NSEvent.otherEvent(with: .applicationDefined, location: .zero,
            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) {
            NSApp.postEvent(event, atStart: false)
        }
    }

    static func releaseArtwork() {
        LocalLibraryImageCache.shared.removeAll()
        ArtworkAccentColorProvider.clearCache()
        DesktopArtworkBackdropRenderer.clearCache()
    }
}
