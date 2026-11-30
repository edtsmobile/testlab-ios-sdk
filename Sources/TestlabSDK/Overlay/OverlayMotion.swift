#if canImport(UIKit)
import UIKit

/// The overlay's motion vocabulary — every duration it animates with, named once (ios-099).
///
/// **The numbers were already right; that was the problem.** Nine `UIView.animate` calls across
/// the overlay used six different durations, and all six are values `design/mobile-sdk-qa.html`
/// states in its own `transition:` rules — picked correctly, by hand, nine separate times. Nothing
/// made the tenth match, and nothing would have failed when it did not.
///
/// That is **ios-054's finding one layer up**: three trays had drifted to different backdrop
/// opacities (`0.45` against `0.5`) with no test comparing them, and the fix was one container
/// rather than three corrections. Android reached the same place independently with `SdkMotion`
/// (`9b785f4`), which is why this is a shared vocabulary rather than a tidy-up — but the values
/// here come from the **design file**, not from Android's.
///
/// Named by role rather than by number: a call site should say what kind of motion it wants, so
/// the next one can ask the same question and get the same answer.
enum OverlayMotion {

    /// `0.15s` — immediate feedback on a thing the finger is touching: a press, an opacity flip.
    /// The design file's commonest short transition (18 uses), e.g. `transition: background 0.15s`.
    static let feedback: TimeInterval = 0.15

    /// `0.2s` — a control changing state without moving: colour, border, tint.
    /// The design file's single commonest duration (23 uses), e.g. `transition: color 0.2s`.
    static let control: TimeInterval = 0.2

    /// `0.25s` — something leaving. Fades and dismissals, where the eye needs long enough to see
    /// that it went rather than that it vanished. `transition: opacity 0.25s ease`.
    static let fade: TimeInterval = 0.25

    /// `0.3s` — something moving to a new place while staying on screen.
    static let move: TimeInterval = 0.3

    /// `0.35s` — something arriving: opacity and position together, the toast's `0→1` plus
    /// `translateY(20px)→0`. `transition: transform 0.35s cubic-bezier(0.34, 1.2, …)`.
    static let entrance: TimeInterval = 0.35

    /// `0.4s` — a full surface moving: the sheet between detents, the FAB settling after a drag.
    /// The longest the design file uses, and the only one that carries a spring on iOS.
    static let surface: TimeInterval = 0.4

    /// The sheet's spring, kept beside the duration it is used with so the pair cannot drift
    /// apart. The design's `cubic-bezier(0.34, 1.2, …)` overshoots; this is UIKit's way of saying
    /// the same thing.
    static let surfaceSpringDamping: CGFloat = 0.82
    static let surfaceSpringVelocity: CGFloat = 0.4

    /// Every duration the overlay is allowed to animate with.
    ///
    /// This is what makes the vocabulary testable rather than decorative: a test can assert that
    /// what a view actually animates with is **a member of this set**, which fails for a hand-typed
    /// `0.33` without pinning any particular view to any particular number.
    static let allDurations: [TimeInterval] = [
        feedback, control, fade, move, entrance, surface
    ]
}

#endif
