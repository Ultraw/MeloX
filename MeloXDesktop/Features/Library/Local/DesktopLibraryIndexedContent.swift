import AppKit
import SwiftUI

/// The passive tracking strip leaves native scrollbar clicks and drags intact.
/// The index stays open while crossing from the scrollbar to its letter buttons.
struct DesktopLibraryIndexedContent<Content: View>: View {
    let request: LocalLibraryAlphabetIndex.Request
    let content: Content
    let scrollToTrack: ((UUID) -> Bool)?
    let bottomInset: CGFloat
    @State private var indexRequested = false
    @State private var entries: [LocalLibraryAlphabetIndex.Entry] = []
    @State private var overScrollbar = false
    @State private var visible = false
    @State private var highlighted: String?
    @State private var jumpTask: Task<Void, Never>?

    init(items: [LocalLibraryAlphabetIndex.Item], bottomInset: CGFloat = 0, scrollToTrack: ((UUID) -> Bool)? = nil,
         @ViewBuilder content: () -> Content) {
        request = .init(items: items)
        self.scrollToTrack = scrollToTrack
        self.bottomInset = bottomInset
        self.content = content()
    }

    var body: some View {
        ScrollViewReader { proxy in
            content.overlay {
                GeometryReader { geometry in
                    ZStack(alignment: .trailing) {
                        if !request.items.isEmpty {
                            let hover = $overScrollbar
                            DesktopLibraryIndexHoverArea { hover.wrappedValue = $0 }
                                .frame(width: visible ? 56 : 20)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                            if visible && !entries.isEmpty {
                                letterIndex(proxy, availableHeight: geometry.size.height - 24 - bottomInset)
                                .padding(.trailing, 22).padding(.bottom, bottomInset)
                                .opacity(visible ? 1 : 0)
                                .allowsHitTesting(visible)
                                .accessibilityHidden(!visible)
                            }
                        }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                }
            }
        }
        .task(id: indexRequested ? request : nil) {
            guard indexRequested else { return }
            // Transliteration of a large collection runs off the UI thread and
            // is repeated only when names, filtering, or displayed order change.
            let request = request
            let result = await Task.detached(priority: .userInitiated) {
                LocalLibraryAlphabetIndex.entries(for: request)
            }.value
            guard !Task.isCancelled else { return }
            entries = result
            highlighted = nil
        }
        .onChange(of: request) { jumpTask?.cancel() }
        .onDisappear { jumpTask?.cancel() }
        .task(id: overScrollbar) {
            if overScrollbar {
                indexRequested = true
                withAnimation(.easeOut(duration: 0.12)) { visible = true }
            } else {
                do { try await Task.sleep(for: .milliseconds(650)) } catch { return }
                withAnimation(.easeOut(duration: 0.2)) { visible = false }
            }
        }
    }

    private func scroll(to target: LocalLibraryAlphabetIndex.Item, using proxy: ScrollViewProxy) {
        let parts = target.id.split(separator: ":", maxSplits: 1)
        guard parts.count == 2 else { return }
        if parts[0] == "track", let id = UUID(uuidString: String(parts[1])) {
            if scrollToTrack?(id) == true { return }
            proxy.scrollTo(id, anchor: .top)
        } else if let id = Int(parts[1]) {
            proxy.scrollTo(id, anchor: .top)
        }
    }

    private func letterIndex(_ proxy: ScrollViewProxy, availableHeight: CGFloat) -> some View {
        let height = max(0, availableHeight)
        let step = max(11, min(16, height / CGFloat(max(1, entries.count))))
        return ScrollView(.vertical) {
            VStack(spacing: 0) {
                ForEach(entries) { entry in
                    Button {
                        highlighted = entry.letter
                        jumpTask?.cancel()
                        jumpTask = Task { @MainActor in
                            withAnimation(.easeInOut(duration: 0.2)) {
                                scroll(to: entry.target, using: proxy)
                            }
                            // Native List and LazyVGrid first estimate unloaded
                            // rows. Once materialized, settle the exact anchor.
                            do { try await Task.sleep(for: .milliseconds(280)) } catch { return }
                            var transaction = Transaction()
                            transaction.disablesAnimations = true
                            withTransaction(transaction) { scroll(to: entry.target, using: proxy) }
                        }
                    } label: {
                        Text(entry.letter).font(.system(size: 11, weight: .semibold, design: .rounded))
                            .frame(width: 24, height: step)
                            .foregroundStyle(highlighted == entry.letter ? Color.accentColor : .secondary)
                            .background(highlighted == entry.letter ? Color.accentColor.opacity(0.12) : .clear, in: .capsule)
                    }.buttonStyle(.plain)
                        .help("\(entry.letter) · \(entry.target.title)（中文按拼音首字母）")
                        .accessibilityLabel("跳转到 \(entry.letter)")
                        .onHover { if $0 { highlighted = entry.letter } }
                }
            }.padding(.vertical, 7)
        }.scrollIndicators(.hidden)
            .frame(width: 32, height: min(height, step * CGFloat(entries.count) + 14))
            .background(.regularMaterial, in: .capsule)
            .overlay { Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5) }
            .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("首字母快捷索引")
    }
}

private struct DesktopLibraryIndexHoverArea: NSViewRepresentable {
    let onHover: (Bool) -> Void

    func makeNSView(context: Context) -> TrackingView { TrackingView() }
    func updateNSView(_ nsView: TrackingView, context: Context) { nsView.onHover = onHover }
    static func dismantleNSView(_ nsView: TrackingView, coordinator: ()) {
        nsView.stopMonitoring()
        // AppKit may retain old key views after removal. Do not let the hover
        // callback retain the entire library view and its projection with it.
        nsView.onHover = nil
    }

    final class TrackingView: NSView {
        var onHover: ((Bool) -> Void)?
        private var area: NSTrackingArea?
        private var monitor: Any?
        private var hovering = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard window != nil else { return }
            // Native scrollers can track pointer events themselves. Observe
            // those events locally as well; always return them unchanged.
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged,
                                                                 .leftMouseDown, .leftMouseUp, .scrollWheel]) { [weak self] event in
                self?.updateHover(event)
                return event
            }
        }

        func stopMonitoring() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        private func updateHover(_ event: NSEvent) {
            let inside = event.window === window && window != nil
                && visibleRect.contains(convert(event.locationInWindow, from: nil))
            guard inside != hovering else { return }
            hovering = inside
            onHover?(inside)
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            // inVisibleRect follows resizing itself. Replacing an area during
            // the reveal layout would synthesize an exit under the pointer.
            guard area == nil else { return }
            let next = NSTrackingArea(rect: .zero,
                                      options: [.mouseEnteredAndExited, .mouseMoved, .enabledDuringMouseDrag,
                                                .activeAlways, .inVisibleRect],
                                      owner: self, userInfo: nil)
            addTrackingArea(next)
            area = next
        }

        override func mouseEntered(with event: NSEvent) { updateHover(event) }
        override func mouseMoved(with event: NSEvent) { updateHover(event) }
        override func mouseExited(with event: NSEvent) { updateHover(event) }
    }
}
