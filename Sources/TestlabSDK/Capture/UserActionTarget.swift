import CoreGraphics
import Foundation

/// A UIKit-free snapshot of what a touch landed on, taken on the main thread and then handed to
/// a background queue for classification and recording (FR-029: no capture work on the main
/// thread).
///
/// The split exists for a second reason too. Reading a view hierarchy *must* happen on the main
/// thread and *must* happen in UIKit; everything after it — gesture classification and label
/// derivation, the two places FR-039i and FR-039 can actually be got wrong — is pure value
/// transformation. Keeping that half UIKit-free means it is covered by `swift test` on macOS as
/// well as by the simulator run, instead of only compiling on one of them.
///
/// **FR-039g is upheld by what never enters this struct.** The UIKit adapter never writes the
/// contents of a secure field into `visibleText`; `UserActionLabeler` refuses to use it a second
/// time. Two guards, because "remember not to read the password" is exactly the kind of ordering
/// convention `CaptureIngress` exists to stop relying on.
struct UserActionTarget: Equatable {

    /// `accessibilityLabel` of the hit view, or the nearest ancestor that has one.
    var accessibilityLabel: String?
    /// Visible text — a label's text, a button's title, a field's **placeholder**. Never the
    /// contents of a secure field, and never the typed contents of any field.
    var visibleText: String?
    /// `accessibilityIdentifier`, or the view's type name as a last structural resort.
    var identifier: String?
    /// Where the touch landed, in window coordinates. The positional fallback of FR-039i.
    var point: CGPoint
    /// True when the target is a secure/password entry (FR-039g).
    var isSecureEntry: Bool
    /// True when the touch is inside a scrolling container — what separates `scroll` from
    /// `swipe`, which are otherwise the same gesture.
    var isInsideScrollingContainer: Bool
    /// The screen the action happened on. Part of every label (FR-039i) and its own field.
    var screenContext: String

    init(
        accessibilityLabel: String? = nil,
        visibleText: String? = nil,
        identifier: String? = nil,
        point: CGPoint = .zero,
        isSecureEntry: Bool = false,
        isInsideScrollingContainer: Bool = false,
        screenContext: String = UserActionTarget.unknownScreenContext
    ) {
        self.accessibilityLabel = accessibilityLabel
        self.visibleText = visibleText
        self.identifier = identifier
        self.point = point
        self.isSecureEntry = isSecureEntry
        self.isInsideScrollingContainer = isInsideScrollingContainer
        self.screenContext = screenContext
    }

    /// Used when no view controller can be resolved. A named placeholder rather than an empty
    /// string, so a grouped view never shows a blank screen column.
    static let unknownScreenContext = "UnknownScreen"
}
