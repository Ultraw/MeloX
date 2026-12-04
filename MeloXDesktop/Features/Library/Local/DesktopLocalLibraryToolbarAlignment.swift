import AppKit
import SwiftUI

/// SwiftUI adds another flexible space before the system search item on macOS.
/// Keep its native controls and fixed group gaps, with one flexible space before
/// the local-library tools and no centered-item constraint on this tool group.
struct DesktopLocalLibraryToolbarAlignment: NSViewRepresentable {
    let isEnabled: Bool

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WindowProbe {
        let view = WindowProbe()
        view.windowDidChange = { [weak coordinator = context.coordinator] in coordinator?.attach(to: $0) }
        return view
    }

    func updateNSView(_ nsView: WindowProbe, context: Context) {
        context.coordinator.isEnabled = isEnabled
        context.coordinator.attach(to: nsView.window)
    }

    static func dismantleNSView(_ nsView: WindowProbe, coordinator: Coordinator) {
        nsView.windowDidChange = nil
        coordinator.detach()
    }

    final class WindowProbe: NSView {
        var windowDidChange: ((NSWindow?) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            windowDidChange?(window)
        }
    }

    @MainActor final class Coordinator {
        var isEnabled = false
        private weak var window: NSWindow?
        private var observer: NSObjectProtocol?
        private var scheduled = false
        private var removedSpaces = 0
        private var lastDiagnostic = Data()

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
            window = nil
        }

        private func schedule() {
            guard isEnabled, window != nil, !scheduled else { return }
            scheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.scheduled = false
                self.align()
            }
        }

        private func align() {
            guard isEnabled, let toolbar = window?.toolbar else { return }
            let items = toolbar.items
            let first = items.firstIndex { $0.label == "刷新曲库" || $0.toolTip == "增量扫描音乐文件夹" }
            let search = items.firstIndex {
                $0 is NSSearchToolbarItem || containsSearch($0.view)
                    || $0.itemIdentifier.rawValue.contains("desktop.content.search")
                    || $0.label == L10n.string("ui.navigation.search")
            }
            if let first, let search, first < search {
                let libraryIDs = Set(items[first..<search].map(\.itemIdentifier))
                let centered = toolbar.centeredItemIdentifiers.subtracting(libraryIDs)
                let centeringChanged = centered != toolbar.centeredItemIdentifiers
                if centeringChanged { toolbar.centeredItemIdentifiers = centered }
                let extraSpaces = (first..<search).filter { items[$0].itemIdentifier == .flexibleSpace }
                for index in extraSpaces.reversed() { toolbar.removeItem(at: index) }
                removedSpaces += extraSpaces.count
                if centeringChanged || !extraSpaces.isEmpty, let frameView = window?.contentView?.superview {
                    frameView.needsLayout = true
                    frameView.layoutSubtreeIfNeeded()
                }
            }
            recordDiagnostic(toolbar: toolbar, first: first, search: search)
        }

        private func containsSearch(_ view: NSView?) -> Bool {
            guard let view else { return false }
            return view is NSSearchField || view.subviews.contains { containsSearch($0) }
        }

        private func recordDiagnostic(toolbar: NSToolbar, first: Int?, search: Int?) {
            #if DEBUG
            guard Bundle.main.bundleIdentifier == "local.megatron.MeloX.phase2check" else { return }
            struct Item: Codable { var id: String; var label: String; var type: String }
            struct Report: Codable {
                var items: [Item]; var firstLibraryIndex: Int?; var searchIndex: Int?; var removedFlexibleSpaces: Int
                var centeredItemIDs: [String]
            }
            let report = Report(items: toolbar.items.map { Item(id: $0.itemIdentifier.rawValue, label: $0.label,
                                                                type: String(describing: type(of: $0))) },
                                firstLibraryIndex: first, searchIndex: search, removedFlexibleSpaces: removedSpaces,
                                centeredItemIDs: toolbar.centeredItemIdentifiers.map(\.rawValue).sorted())
            guard let data = try? JSONEncoder().encode(report), data != lastDiagnostic else { return }
            lastDiagnostic = data
            let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("LocalMusic", isDirectory: true)
            try? data.write(to: directory.appendingPathComponent("toolbar-alignment-debug.json"), options: .atomic)
            #endif
        }
    }
}
