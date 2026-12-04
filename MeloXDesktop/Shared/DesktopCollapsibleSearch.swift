import AppKit
import SwiftUI

/// Keep SwiftUI's native search field, bindings and suggestions. AppKit renders
/// an NSSearchToolbarItem as its search button when its idle width is compact.
struct DesktopCollapsibleSearch: NSViewRepresentable {
    var isPresented: Bool
    var hasQuery: Bool

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> Probe {
        let view = Probe()
        view.windowDidChange = { [weak coordinator = context.coordinator] in coordinator?.attach(to: $0) }
        return view
    }

    func updateNSView(_ view: Probe, context: Context) {
        context.coordinator.isExpanded = isPresented || hasQuery
        context.coordinator.attach(to: view.window)
    }

    static func dismantleNSView(_ view: Probe, coordinator: Coordinator) {
        view.windowDidChange = nil
        coordinator.detach()
    }

    final class Probe: NSView {
        var windowDidChange: ((NSWindow?) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            windowDidChange?(window)
        }
    }

    @MainActor final class Coordinator {
        var isExpanded = false
        private weak var window: NSWindow?
        private weak var searchItem: NSSearchToolbarItem?
        private var compactWidth: NSLayoutConstraint?
        private var observer: NSObjectProtocol?
        private var scheduled = false
        private var originalPreferredWidth: CGFloat?

        func attach(to window: NSWindow?) {
            if self.window !== window {
                detach()
                self.window = window
                if let window {
                    observer = NotificationCenter.default.addObserver(forName: NSWindow.didUpdateNotification,
                        object: window, queue: .main) { [weak self] _ in
                        MainActor.assumeIsolated { self?.schedule() }
                    }
                }
            }
            schedule()
        }

        func detach() {
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            restoreItem()
            window = nil
        }

        private func restoreItem() {
            compactWidth?.isActive = false
            compactWidth = nil
            if let originalPreferredWidth { searchItem?.preferredWidthForSearchField = originalPreferredWidth }
            originalPreferredWidth = nil
            searchItem = nil
        }

        private func schedule() {
            guard window != nil, !scheduled else { return }
            scheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.scheduled = false
                self.updateWidth()
            }
        }

        private func updateWidth() {
            guard let item = window?.toolbar?.items.compactMap({ $0 as? NSSearchToolbarItem }).first else {
                restoreItem()
                return
            }
            if searchItem !== item {
                restoreItem()
                searchItem = item
                originalPreferredWidth = item.preferredWidthForSearchField
                item.preferredWidthForSearchField = 340
                let constraint = item.searchField.widthAnchor.constraint(equalToConstant: 40)
                // Native search interaction must be able to override the idle width.
                constraint.priority = .defaultHigh
                compactWidth = constraint
            }
            let compact = !isExpanded && item.searchField.currentEditor() == nil
            if compactWidth?.isActive != compact {
                compactWidth?.isActive = compact
            }
        }
    }
}
