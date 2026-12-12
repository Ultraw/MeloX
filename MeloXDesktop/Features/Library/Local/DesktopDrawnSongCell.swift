import AppKit
import SwiftUI

/// The containing NSTableView implements selection, scrolling, context menus and activation.
@MainActor final class DrawnSongCell: NSView, NSViewToolTipOwner {
    private struct Field: Equatable {
        let column: DesktopLibraryColumn
        let value: String
        let offset: CGFloat
    }

    private static let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
    private static let selectedPlayingFont = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
    private static let height = ceil(NSLayoutManager().defaultLineHeight(for: font))
    private static func paragraph(_ alignment: NSTextAlignment) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        style.alignment = alignment
        return style
    }
    private static let leftAligned = paragraph(.left)
    private static let rightAligned = paragraph(.right)
    private var fields: [Field] = []
    private var feedback: NSHostingView<AnyView>?
    private var rtl = false
    private var isPlaying = false
    private var emphasized = false
    private var id: UUID?
    private var elements: [DesktopLibraryColumn: NSAccessibilityElement] = [:]
    private var toolTips: [NSView.ToolTipTag: String] = [:]
    private var toolTipSize: CGSize?

    override init(frame: CGRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func update(columns: [DesktopLibraryColumn], track: LocalTrack, playing: Bool, selected: Bool,
                opacity: CGFloat, environment: EnvironmentValues, feedbackView: () -> AnyView) {
        if id != track.id { elements.removeAll(); id = track.id }
        var offset = CGFloat(16)
        let nextFields = columns.map { column in
            defer { offset += column.width + 12 }
            return Field(column: column, value: column == .rating ? "" : DesktopLibraryProjection.cell(track, column: column), offset: offset)
        }
        let nextRTL = environment.layoutDirection == .rightToLeft
        if fields != nextFields || rtl != nextRTL { toolTipSize = nil }
        fields = nextFields
        rtl = nextRTL
        isPlaying = playing
        emphasized = selected
        alphaValue = opacity
        if columns.contains(.rating) {
            let root = AnyView(feedbackView().id(track.id)
                .environment(\.backgroundProminence, selected ? .increased : .standard)
                .environment(\.self, environment))
            if let feedback { feedback.rootView = root }
            else {
                let next = NSHostingView(rootView: root)
                next.sizingOptions = []
                addSubview(next)
                feedback = next
            }
        } else if let feedback {
            feedback.removeFromSuperview()
            self.feedback = nil
        }
        needsDisplay = true
        needsLayout = true
        if !elements.isEmpty { _ = accessibilityChildren() }
    }

    private func frame(of field: Field) -> CGRect {
        let width = field.column.width
        return CGRect(x: rtl ? bounds.width - field.offset - width : field.offset,
                      y: 0, width: width, height: bounds.height)
    }

    override func layout() {
        super.layout()
        if let rating = fields.first(where: { $0.column == .rating }) { feedback?.frame = frame(of: rating) }
        if toolTipSize != bounds.size {
            removeAllToolTips()
            toolTips.removeAll(keepingCapacity: true)
            for field in fields where field.column != .rating {
                if (field.value as NSString).size(withAttributes: [.font: Self.font]).width > field.column.width
                    || field.value.contains(where: \.isNewline) {
                    let tag = addToolTip(frame(of: field), owner: self, userData: nil)
                    toolTips[tag] = field.value
                }
            }
            toolTipSize = bounds.size
        }
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag,
              point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        toolTips[tag] ?? ""
    }

    override func draw(_ dirtyRect: NSRect) {
        let row = superview as? NSTableRowView
        let selected = row.map { $0.isSelected && $0.isEmphasized } ?? emphasized
        let ink: NSColor = selected ? .alternateSelectedControlTextColor : .labelColor
        for field in fields where field.column != .rating {
            let rect = frame(of: field)
            guard rect.intersects(dirtyRect) else { continue }
            let playingTitle = field.column == .title && isPlaying
            let color: NSColor = playingTitle && !selected ? .controlAccentColor : ink
            let line = CGRect(x: rect.minX, y: floor((bounds.height - Self.height) / 2), width: rect.width, height: Self.height)
            (field.value as NSString).draw(with: line, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                attributes: [.font: playingTitle && selected ? Self.selectedPlayingFont : Self.font,
                             .foregroundColor: color, .paragraphStyle: rtl ? Self.rightAligned : Self.leftAligned])
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }

    override func accessibilityChildren() -> [Any]? {
        var children: [Any] = []
        for field in fields {
            if field.column == .rating {
                if let feedback { children.append(contentsOf: NSAccessibility.unignoredChildren(from: [feedback])) }
            } else {
                let element = elements[field.column] ?? NSAccessibilityElement()
                elements[field.column] = element
                element.setAccessibilityRole(.staticText)
                element.setAccessibilityLabel(field.column.label)
                element.setAccessibilityValue(field.value)
                element.setAccessibilityParent(self)
                element.setAccessibilityFrameInParentSpace(frame(of: field))
                children.append(element)
            }
        }
        return children
    }
}
