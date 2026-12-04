import AppKit
import SwiftUI

/// Search belongs to the content toolbar, so a trailing inspector cannot claim
/// its space or its field editor. The field and focus stay under one owner.
struct DesktopToolbarSearch: ViewModifier {
    @Binding var text: String
    let prompt: String
    var suggestions: [String] = []
    var onSubmit: () -> Void = {}
    var isEnabled = true
    @State private var isExpanded = false

    private var showsField: Bool { isExpanded || !text.isEmpty }

    func body(content: Content) -> some View {
        content.toolbar {
            if isEnabled {
                if #available(macOS 26.0, *) {
                    ToolbarSpacer(.flexible)
                    ToolbarItem(id: "desktop.content.search", placement: .automatic) { searchControl }
                        .sharedBackgroundVisibility(showsField ? .hidden : .automatic)
                } else {
                    ToolbarItem(placement: .automatic) { Spacer() }
                    ToolbarItem(id: "desktop.content.search", placement: .automatic) { searchControl }
                }
            }
        }
    }

    @ViewBuilder private var searchControl: some View {
        if showsField {
            DesktopSearchField(text: $text, isExpanded: $isExpanded, prompt: prompt,
                               suggestions: suggestions, onSubmit: onSubmit)
                .frame(width: 320, height: 36)
                .accessibilityLabel(prompt)
        } else {
            Button("ui.navigation.search", systemImage: "magnifyingglass") { isExpanded = true }
                .help(prompt)
        }
    }
}

private struct DesktopSearchField: NSViewRepresentable {
    @Binding var text: String
    @Binding var isExpanded: Bool
    let prompt: String
    let suggestions: [String]
    let onSubmit: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> FocusSearchField {
        let field = FocusSearchField()
        field.delegate = context.coordinator
        field.placeholderString = prompt
        field.controlSize = .large
        field.font = .systemFont(ofSize: 13)
        field.sendsSearchStringImmediately = true
        field.sendsWholeSearchString = false
        field.stringValue = text
        field.setAccessibilityLabel(prompt)
        return field
    }

    func updateNSView(_ field: FocusSearchField, context: Context) {
        let previousSuggestions = context.coordinator.parent.suggestions
        context.coordinator.parent = self
        if field.stringValue != text { field.stringValue = text }
        field.placeholderString = prompt
        field.setAccessibilityLabel(prompt)
        if previousSuggestions != suggestions, !suggestions.isEmpty,
           let editor = field.currentEditor() as? NSTextView {
            editor.complete(nil)
        }
    }

    final class FocusSearchField: NSSearchField {
        private var needsInitialFocus = true
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, needsInitialFocus else { return }
            needsInitialFocus = false
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, self.window === window else { return }
                window?.makeFirstResponder(self)
            }
        }
    }

    @MainActor final class Coordinator: NSObject, NSSearchFieldDelegate {
        var parent: DesktopSearchField
        init(parent: DesktopSearchField) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField else { return }
            parent.text = field.stringValue
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            if parent.text.isEmpty { parent.isExpanded = false }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                parent.text = ""
                parent.isExpanded = false
                textView.window?.makeFirstResponder(nil)
                return true
            }
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                parent.onSubmit()
                return true
            }
            return false
        }

        func control(_ control: NSControl, textView: NSTextView, completions words: [String],
                     forPartialWordRange charRange: NSRange, indexOfSelectedItem index: UnsafeMutablePointer<Int>) -> [String] {
            index.pointee = -1
            let prefix = (textView.string as NSString).substring(to: charRange.location)
            return parent.suggestions.map { value in
                value.hasPrefix(prefix) ? String(value.dropFirst(prefix.count)) : value
            }
        }
    }
}
