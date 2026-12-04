import AppKit
import SwiftUI

/// Native segments keep their standard colors and keyboard navigation. Clicking
/// an arrow selects that category and changes its direction; repeating the
/// current segment also changes direction, including accessibility activation.
struct DesktopLibrarySortPicker: NSViewRepresentable {
    @Binding var selection: String
    let titles: [String]
    let ascending: [Bool]
    let toggleOrder: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> SortSegments {
        let control = SortSegments(frame: NSRect(x: 0, y: 0, width: 180, height: 24))
        control.trackingMode = .selectOne
        control.segmentStyle = .roundRect
        control.segmentDistribution = .fillEqually
        control.font = .systemFont(ofSize: NSFont.systemFontSize)
        control.selectedSegmentBezelColor = NSColor(named: "AccentColor") ?? .systemRed
        control.target = context.coordinator
        control.action = #selector(Coordinator.activate(_:))
        control.setAccessibilityLabel("浏览与排序")
        updateNSView(control, context: context)
        return control
    }

    func updateNSView(_ control: SortSegments, context: Context) {
        context.coordinator.parent = self
        control.segmentCount = titles.count
        let symbols = ["music.mic", "square.stack", "music.note.list"]
        for index in titles.indices {
            let isAscending = ascending.indices.contains(index) ? ascending[index] : true
            control.setLabel("", forSegment: index)
            control.setImage(segmentImage(symbol: symbols[index], title: titles[index], ascending: isAscending), forSegment: index)
            control.setImageScaling(.scaleNone, forSegment: index)
            control.setToolTip("\(titles[index])：\(isAscending ? "升序" : "降序")；点击箭头或再次点击分类切换排序", forSegment: index)
        }
        control.selectedSegment = titles.firstIndex(of: selection) ?? -1
    }

    private func segmentImage(symbol: String, title: String, ascending: Bool) -> NSImage {
        let configuration = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)
        let category = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
        let arrow = NSImage(systemSymbolName: ascending ? "arrow.up" : "arrow.down", accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration)
        let image = NSImage(size: NSSize(width: 36, height: 17), flipped: false) { _ in
            func draw(_ symbol: NSImage?, in bounds: CGRect) {
                guard let symbol, symbol.size.width > 0, symbol.size.height > 0 else { return }
                let scale = min(bounds.width / symbol.size.width, bounds.height / symbol.size.height)
                let size = NSSize(width: symbol.size.width * scale, height: symbol.size.height * scale)
                symbol.draw(in: NSRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                                      width: size.width, height: size.height))
            }
            draw(category, in: CGRect(x: 0, y: 0, width: 18, height: 17))
            draw(arrow, in: CGRect(x: 27, y: 3, width: 8, height: 11))
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "\(title)，\(ascending ? "升序" : "降序")"
        return image
    }

    @MainActor final class Coordinator: NSObject {
        var parent: DesktopLibrarySortPicker
        init(parent: DesktopLibrarySortPicker) { self.parent = parent }

        @objc func activate(_ control: SortSegments) {
            let index = control.selectedSegment
            guard parent.titles.indices.contains(index) else { return }
            let value = parent.titles[index]
            let toggle = control.arrowSegment == index || parent.selection == value
            parent.selection = value
            if toggle { parent.toggleOrder(value) }
        }
    }

    final class SortSegments: NSSegmentedControl {
        private(set) var arrowSegment: Int?

        override func mouseDown(with event: NSEvent) {
            arrowSegment = nil
            let point = convert(event.locationInWindow, from: nil)
            if segmentCount > 0, bounds.contains(point) {
                let width = bounds.width / CGFloat(segmentCount)
                let index = min(segmentCount - 1, Int((point.x - bounds.minX) / width))
                let center = bounds.minX + (CGFloat(index) + 0.5) * width
                let imageWidth = image(forSegment: index)?.size.width ?? 36
                if point.x >= center + imageWidth / 2 - 13 { arrowSegment = index }
            }
            defer { arrowSegment = nil }
            super.mouseDown(with: event)
        }
    }
}
