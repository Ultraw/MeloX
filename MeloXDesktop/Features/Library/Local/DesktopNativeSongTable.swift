import AppKit
import SwiftUI

@MainActor final class DesktopSongTableJump {
    fileprivate weak var coordinator: DesktopNativeSongTable.Coordinator?

    func scroll(to id: UUID) -> Bool {
        coordinator?.scroll(to: id) ?? false
    }
}

/// Only mounted rows receive SwiftUI hosts. Selection and navigation belong to the table.
struct DesktopNativeSongTable: NSViewRepresentable {
    let tracks: [DesktopLibraryProjection.RowReference]
    let lookup: (DesktopLibraryProjection.RowReference) -> LocalTrack?
    let width: CGFloat
    let columns: [DesktopLibraryColumn]
    let isCurrent: (LocalTrack) -> Bool
    @Binding var selection: Set<UUID>
    let jump: DesktopSongTableJump
    let header: AnyView
    let headings: AnyView
    let feedback: (LocalTrack) -> AnyView
    let menu: (Set<UUID>) -> AnyView
    let activate: (Set<UUID>) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        let table = SongTable()
        table.style = .plain
        table.headerView = nil
        table.allowsColumnReordering = false
        table.allowsColumnResizing = false
        table.allowsMultipleSelection = true
        table.usesAlternatingRowBackgroundColors = true
        table.intercellSpacing = .zero
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.setAccessibilityLabel("歌曲")
        let column = NSTableColumn(identifier: .init("song"))
        column.minWidth = 1
        column.maxWidth = .greatestFiniteMagnitude
        table.addTableColumn(column)
        let coordinator = context.coordinator
        coordinator.table = table
        table.actions = coordinator
        table.delegate = coordinator
        table.dataSource = coordinator
        table.target = coordinator
        table.doubleAction = #selector(Coordinator.doubleClick(_:))
        scroll.documentView = table
        return scroll
    }

    func updateNSView(_ view: NSScrollView, context: Context) {
        context.coordinator.display(self, environment: context.environment, viewport: view.contentSize.width)
    }

    static func dismantleNSView(_ view: NSScrollView, coordinator: Coordinator) {
        coordinator.detach()
        view.documentView = nil
    }

    final class SongTable: NSTableView {
        weak var actions: Coordinator?

        override func menu(for event: NSEvent) -> NSMenu? {
            let hit = row(at: convert(event.locationInWindow, from: nil))
            return actions?.contextMenu(at: hit)
        }

        override func keyDown(with event: NSEvent) {
            if event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
               event.keyCode == 36 || event.keyCode == 76,
               !selectedRowIndexes.isEmpty {
                actions?.activateSelection()
            } else {
                super.keyDown(with: event)
            }
        }
    }

    final class SongRow: NSTableRowView {
        weak var actions: Coordinator?

        override var isSelected: Bool {
            didSet { subviews.first(where: { $0 is DrawnSongCell })?.needsDisplay = true }
        }

        override var isEmphasized: Bool {
            didSet { subviews.first(where: { $0 is DrawnSongCell })?.needsDisplay = true }
        }

        override func accessibilityPerformPress() -> Bool {
            guard let actions, let table = actions.table else { return false }
            return actions.activate(row: table.row(for: self))
        }

        override func accessibilityPerformShowMenu() -> Bool {
            guard let actions, let table = actions.table,
                  let menu = actions.contextMenu(at: table.row(for: self)) else { return false }
            return menu.popUp(positioning: nil, at: .init(x: bounds.midX, y: bounds.midY), in: self)
        }
    }

    @MainActor final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        weak var table: SongTable?
        private var source: DesktopNativeSongTable?
        private var environment: EnvironmentValues?
        private var headerHost: NSHostingView<AnyView>?
        private var headerHeight: CGFloat = 1
        private var changingSelection = false
        private let headingsRow = 1
        private let firstTrackRow = 2

        func display(_ value: DesktopNativeSongTable, environment: EnvironmentValues, viewport: CGFloat) {
            guard let table else { return }
            let changedRows = source?.tracks.withUnsafeBufferPointer { old in
                value.tracks.withUnsafeBufferPointer { new in
                    old.count != new.count || old.baseAddress != new.baseAddress
                }
            } ?? true
            self.environment = environment
            source = value
            value.jump.coordinator = self
            table.tableColumns.first?.width = max(viewport, value.width)

            let header = AnyView(value.header.environment(\.self, environment))
            if let headerHost { headerHost.rootView = header }
            else { headerHost = NSHostingView(rootView: header) }
            let height = max(1, ceil(headerHost?.fittingSize.height ?? 1))
            let heightChanged = height != headerHeight
            headerHeight = height

            changingSelection = true
            if changedRows {
                table.reloadData()
            } else {
                if heightChanged { table.noteHeightOfRows(withIndexesChanged: IndexSet(integer: 0)) }
                let visible = table.rows(in: table.visibleRect)
                for i in Range(visible) ?? 0..<0 where i > 0 {
                    if let view = table.view(atColumn: 0, row: i, makeIfNecessary: false) {
                        configure(view, at: i)
                    }
                }
            }
            if ids(table.selectedRowIndexes) != value.selection {
                let selected = IndexSet(value.tracks.indices.compactMap {
                    value.selection.contains(value.tracks[$0].id) ? $0 + firstTrackRow : nil
                })
                table.selectRowIndexes(selected, byExtendingSelection: false)
            }
            changingSelection = false
        }

        func numberOfRows(in tableView: NSTableView) -> Int {
            source.map { $0.tracks.count + firstTrackRow } ?? 0
        }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            if row == 0 { return headerHeight }
            return row == headingsRow ? 34 : 26
        }

        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { row >= firstTrackRow }

        func tableView(_ tableView: NSTableView, selectionIndexesForProposedSelection indexes: IndexSet) -> IndexSet {
            indexes.subtracting(IndexSet(integersIn: 0..<firstTrackRow))
        }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            guard row >= firstTrackRow else { return nil }
            let key = NSUserInterfaceItemIdentifier("song-row")
            let view = tableView.makeView(withIdentifier: key, owner: self) as? SongRow ?? SongRow()
            view.identifier = key
            view.actions = self
            return view
        }
        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !changingSelection, let table, let source else { return }
            let new = ids(table.selectedRowIndexes)
            if source.selection != new { source.selection = new }
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            if row == 0 { return headerHost }
            let key = NSUserInterfaceItemIdentifier(row == headingsRow ? "headings" : "track")
            let cell: NSView
            if let reused = tableView.makeView(withIdentifier: key, owner: self) {
                cell = reused
            } else if row == headingsRow {
                let host = NSHostingView(rootView: AnyView(EmptyView()))
                host.sizingOptions = []
                cell = host
            } else {
                cell = DrawnSongCell()
            }
            cell.identifier = key
            configure(cell, at: row)
            return cell
        }

        private func configure(_ view: NSView, at i: Int) {
            guard let source, let environment else { return }
            if i == headingsRow, let heading = view as? NSHostingView<AnyView> {
                heading.rootView = AnyView(source.headings.environment(\.self, environment))
            } else if let cell = view as? DrawnSongCell, let ref = reference(at: i), let track = source.lookup(ref) {
                let selected = table?.selectedRowIndexes.contains(i) == true && table?.window?.isKeyWindow == true
                cell.update(columns: source.columns, track: track, playing: source.isCurrent(track), selected: selected,
                            opacity: track.availability == .available && track.metadata.isPlayable ? 1 : 0.5,
                            environment: environment) { source.feedback(track) }
            }
        }

        private func reference(at row: Int) -> DesktopLibraryProjection.RowReference? {
            let i = row - firstTrackRow
            guard let source, source.tracks.indices.contains(i) else { return nil }
            return source.tracks[i]
        }

        private func ids(_ indexes: IndexSet) -> Set<UUID> {
            Set(indexes.compactMap { reference(at: $0)?.id })
        }

        func contextMenu(at row: Int) -> NSMenu? {
            guard let source, let table, let environment, let track = reference(at: row) else { return nil }
            let selection = table.selectedRowIndexes.contains(row) ? ids(table.selectedRowIndexes) : [track.id]
            return NSHostingMenu(rootView: source.menu(selection).environment(\.self, environment))
        }

        @objc func doubleClick(_ sender: NSTableView) {
            _ = activate(row: sender.clickedRow)
        }

        func activate(row: Int) -> Bool {
            guard let source, let table, let track = reference(at: row) else { return false }
            source.activate(table.selectedRowIndexes.contains(row) ? ids(table.selectedRowIndexes) : [track.id])
            return true
        }

        func activateSelection() {
            if let table { source?.activate(ids(table.selectedRowIndexes)) }
        }

        func scroll(to id: UUID) -> Bool {
            guard let table, let scroll = table.enclosingScrollView,
                  let index = source?.tracks.firstIndex(where: { $0.id == id }) else { return false }
            let rect = table.rect(ofRow: index + firstTrackRow)
            let clip = scroll.contentView
            let origin = CGPoint(x: clip.bounds.minX, y: rect.minY)
            clip.scroll(to: clip.constrainBoundsRect(CGRect(origin: origin, size: clip.bounds.size)).origin)
            scroll.reflectScrolledClipView(clip)
            return true
        }

        func detach() {
            guard let table else { return }
            table.delegate = nil
            table.dataSource = nil
            table.actions = nil
            table.target = nil
            if source?.jump.coordinator === self { source?.jump.coordinator = nil }
            source = nil
            environment = nil
            headerHost?.rootView = AnyView(EmptyView())
            headerHost = nil
            table.reloadData()
        }
    }
}
