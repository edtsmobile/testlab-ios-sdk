#if canImport(UIKit)
import UIKit

/// The Done bar over every overlay keyboard (ios-162).
///
/// A multi-line text view's Return adds a line, and a number pad has no Return at all, so without
/// this bar the bug report's description had no way to put its keyboard away. Every editable
/// input in the overlay wears one, so the tester never has to hunt for a gesture.
///
/// The system's own toolbar and `.done` bar button item, unstyled, so the button looks like the
/// Done over any other iOS keyboard (the owner, 2026-10-19). Only the bar style follows the
/// overlay's theme, so a dark keyboard never sits under a light bar.
///
/// `dress(_:theme:)` is called from each owner's `apply(theme:)`: it attaches the bar the first
/// time and re-styles it on every theme change, together with the keyboard's own appearance.
final class KeyboardDoneBar: UIToolbar {

    private weak var input: UIResponder?
    private let doneItem: UIBarButtonItem

    private init(input: UIResponder) {
        self.input = input
        doneItem = UIBarButtonItem(barButtonSystemItem: .done, target: nil, action: nil)
        super.init(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
        doneItem.target = self
        doneItem.action = #selector(handleDone)
        items = [
            UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil),
            doneItem,
        ]
        sizeToFit()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    static func dress(_ field: UITextField, theme: OverlayTheme) {
        field.keyboardAppearance = theme.appearance.isDark ? .dark : .light
        let bar = field.inputAccessoryView as? KeyboardDoneBar ?? KeyboardDoneBar(input: field)
        bar.apply(theme: theme)
        field.inputAccessoryView = bar
    }

    static func dress(_ textView: UITextView, theme: OverlayTheme) {
        textView.keyboardAppearance = theme.appearance.isDark ? .dark : .light
        let bar = textView.inputAccessoryView as? KeyboardDoneBar ?? KeyboardDoneBar(input: textView)
        bar.apply(theme: theme)
        textView.inputAccessoryView = bar
    }

    private func apply(theme: OverlayTheme) {
        barStyle = theme.appearance.isDark ? .black : .default
    }

    @objc private func handleDone() {
        input?.resignFirstResponder()
    }

    // MARK: - Test seams

    /// Fires what the Done item is wired to, the way a tap does.
    func tapDoneForTesting() {
        guard let target = doneItem.target, let action = doneItem.action else { return }
        _ = target.perform(action)
    }
    var doneItemForTesting: UIBarButtonItem { doneItem }
}
#endif
