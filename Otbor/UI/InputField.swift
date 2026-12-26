import SwiftUI

/// Строка ввода, которая сама забирает курсор, когда появляется.
/// `@FocusState` в `onAppear` здесь не годится: на экране курсор вместо неё вставал в заметку к клипу.
struct InputField: NSViewRepresentable {
    var prompt: String
    @Binding var text: String
    var size: CGFloat
    var onFocus: (Bool) -> Void
    var onSubmit: () -> Void
    var onExit: () -> Void

    final class Field: NSTextField {
        var onFocus: (Bool) -> Void = { _ in }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            DispatchQueue.main.async { [weak self] in self?.takeFocus() }
            // Курсор мог уйти в другое поле, пока панель достраивалась.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in self?.takeFocus() }
        }

        private func takeFocus() {
            guard let window, currentEditor() == nil else { return }
            window.makeFirstResponder(self)
        }

        override func becomeFirstResponder() -> Bool {
            guard super.becomeFirstResponder() else { return false }
            (currentEditor() as? NSTextView)?.insertionPointColor = NSColor(Theme.approve)
            // Не меняем состояние вида посреди его обновления.
            DispatchQueue.main.async { [weak self] in if let self, currentEditor() != nil { onFocus(true) } }
            return true
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: InputField
        init(_ parent: InputField) { self.parent = parent }

        func controlTextDidChange(_ note: Notification) {
            if let field = note.object as? NSTextField { parent.text = field.stringValue }
        }
        func controlTextDidEndEditing(_ note: Notification) { parent.onFocus(false) }
        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            switch command {
            case #selector(NSResponder.insertNewline(_:)): parent.onSubmit()
            case #selector(NSResponder.cancelOperation(_:)): parent.onExit()
            default: return false
            }
            return true
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> Field {
        let field = Field(string: text)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: size)
        field.textColor = .white
        field.placeholderAttributedString = NSAttributedString(string: prompt, attributes: [.foregroundColor: NSColor.white.withAlphaComponent(0.6), .font: NSFont.systemFont(ofSize: size)])
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.setAccessibilityLabel(prompt)
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        context.coordinator.parent = self
        field.onFocus = onFocus
        if field.stringValue != text { field.stringValue = text }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Field, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 120, height: nsView.intrinsicContentSize.height)
    }
}
