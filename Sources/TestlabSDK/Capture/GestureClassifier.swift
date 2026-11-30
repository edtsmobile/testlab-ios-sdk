import CoreGraphics
import Foundation

/// Turns one finished touch sequence into an action type and, where the spec asks for it, a
/// direction (FR-039).
///
/// Pure on purpose: this is the half of user-action capture most likely to be wrong, and keeping
/// it free of UIKit means it is exercised by `swift test` on macOS as well as on the simulator.
/// The UIKit adapter's job is only to produce a `TouchSequence`.
enum GestureClassifier {

    /// One touch, from `.began` to `.ended`/`.cancelled`, in window coordinates.
    struct TouchSequence: Equatable {
        var start: CGPoint
        var end: CGPoint
        /// How long the finger was down.
        var duration: TimeInterval

        var translation: CGPoint {
            CGPoint(x: end.x - start.x, y: end.y - start.y)
        }

        var distance: CGFloat {
            (translation.x * translation.x + translation.y * translation.y).squareRoot()
        }
    }

    struct Outcome: Equatable {
        var type: UserAction.ActionType
        /// `up|down|left|right` for swipe and scroll; `nil` for everything else, per
        /// `data-model.md` ("nullable; swipe/scroll only").
        var direction: String?
    }

    /// Movement below this counts as a stationary touch. Matches the tolerance UIKit's own
    /// `UITapGestureRecognizer` allows before it gives up on a tap, so a slightly-drifting finger
    /// still reads as the tap the tester thinks they performed.
    static let movementTolerancePoints: CGFloat = 10

    /// `UILongPressGestureRecognizer.minimumPressDuration`'s default. Reused rather than invented
    /// so an SDK-recorded "long press" means the same thing the host app's own recognisers mean.
    static let longPressMinimumDuration: TimeInterval = 0.5

    /// - Parameters:
    ///   - isInsideScrollingContainer: separates `scroll` from `swipe`. They are the same finger
    ///     movement; only the target tells them apart, and the spec lists both types.
    ///   - wasCancelled: the touch was cancelled rather than ended. Inside a scrolling container
    ///     that is not an anomaly — it is **how a scroll looks**: `UIScrollView` cancels the
    ///     touches it steals the moment its pan recogniser wins, right around the same 10pt the
    ///     tolerance below uses. Judged on distance alone, every scroll would arrive as a `tap`.
    static func classify(
        _ sequence: TouchSequence,
        isInsideScrollingContainer: Bool,
        wasCancelled: Bool = false
    ) -> Outcome {
        if wasCancelled && isInsideScrollingContainer {
            return Outcome(
                type: .scroll,
                // A cancel with no movement at all gives nothing to infer a direction from, and
                // `direction` is nullable by contract. Guessing one would be invention.
                direction: sequence.distance > 0 ? direction(of: sequence.translation) : nil
            )
        }

        guard sequence.distance > movementTolerancePoints else {
            let stationary: UserAction.ActionType =
                sequence.duration >= longPressMinimumDuration ? .longPress : .tap
            return Outcome(type: stationary, direction: nil)
        }

        return Outcome(
            type: isInsideScrollingContainer ? .scroll : .swipe,
            direction: direction(of: sequence.translation)
        )
    }

    /// Dominant axis wins. A diagonal drag is reported as its larger component rather than as a
    /// fifth "diagonal" value the contract's enum does not have.
    ///
    /// `y` grows **downward** in UIKit coordinates, so a positive `dy` is `down`. Getting this
    /// backwards is silent — every direction is still a valid string — which is why it is pinned
    /// by a test rather than left to read correctly.
    static func direction(of translation: CGPoint) -> String {
        if abs(translation.x) >= abs(translation.y) {
            return translation.x >= 0 ? "right" : "left"
        }
        return translation.y >= 0 ? "down" : "up"
    }
}
