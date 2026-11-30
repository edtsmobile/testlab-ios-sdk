#if canImport(UIKit)
import UIKit

/// The FAB's speed dial (ios-100): Android's `b605817`, followed over `design/mobile-sdk-qa.html`
/// by the 2026-09-23 Decision. A tap on the FAB opens it; the FAB, drawn as an X, closes it.
///
/// **Android's four items since ios-082:** Screenshot, Record, Bug and Dashboard. Record was absent
/// until the owner opened manual recording on 2026-09-29 (that day's Decision); while a recording
/// runs it becomes Android's stop square, in the danger colour.
///
/// **Radial, icon-only, as Android's (ios-140).** The owner's screenshot of Android on 2026-09-30:
/// four 40 pt circles fanned on a quarter circle around the FAB, on the side facing the middle of
/// the screen, with no labels. The geometry is `QaOverlayHost`'s:
/// - a 76 pt radius, 82 pt near the top or bottom quarter of the screen;
/// - at mid-height the angles are ±60° and ±20° from the horizontal, toward the middle;
/// - near the top or bottom, they are 0°, 30°, 60° and 90° away from that edge.
/// The names moved to VoiceOver; the pills that carried them in ios-100 are gone. They pop out of
/// the FAB with a slight overshoot, 25 ms apart, and appear at once under Reduce Motion.
///
/// **Passthrough**, like the toast: only the items take touches, so the host app stays usable while
/// the dial is open, and a tap anywhere else reaches the host rather than a dismissing backdrop.
final class FABSpeedDial: OverlayPassthroughView {

    enum Item: CaseIterable {
        case screenshot, record, reportBug, dashboard

        func title(isRecording: Bool) -> String {
            switch self {
            case .screenshot: return "Screenshot"
            case .record: return isRecording ? "Stop recording" : "Record"
            case .reportBug: return "Report bug"
            case .dashboard: return "Dashboard"
            }
        }

        func glyph(isRecording: Bool) -> OverlayGlyph {
            switch self {
            case .screenshot: return .camera
            case .record: return isRecording ? .stop : .videocam
            case .reportBug: return .bug
            case .dashboard: return .home
            }
        }
    }

    /// Whether a manual recording is running, which is what Record's face says.
    let isRecording: Bool

    /// Android's `miniSize` (40 dp) and icon (20 dp).
    static let miniSize: CGFloat = 40
    static let iconSize: CGFloat = 20
    /// Android's `RADIAL_RADIUS_DP`, and its wider fan near the top or bottom.
    static let radius: CGFloat = 76
    static let edgeRadius: CGFloat = 82
    /// Kept clear of the screen's edge whatever the angles say.
    static let edgeMargin: CGFloat = 8

    var onSelect: ((Item) -> Void)?

    private var entries: [(item: Item, button: UIButton)] = []

    init(theme: OverlayTheme, isRecording: Bool = false) {
        self.isRecording = isRecording
        super.init(frame: .zero)
        for item in Item.allCases {
            let button = UIButton(type: .custom)
            button.bounds = CGRect(x: 0, y: 0, width: Self.miniSize, height: Self.miniSize)
            button.layer.cornerRadius = Self.miniSize / 2
            button.layer.borderWidth = 1
            button.layer.shadowOpacity = 0.18
            button.layer.shadowRadius = 6
            button.layer.shadowOffset = CGSize(width: 0, height: 2)
            button.setImage(
                item.glyph(isRecording: isRecording)
                    .image(size: CGSize(width: Self.iconSize, height: Self.iconSize))?
                    .withRenderingMode(.alwaysTemplate),
                for: .normal
            )
            // No label on screen, as Android's; VoiceOver still reads the name.
            button.accessibilityLabel = item.title(isRecording: isRecording)
            button.addTarget(self, action: #selector(handleTap(_:)), for: .touchUpInside)
            addSubview(button)
            entries.append((item, button))
        }
        apply(theme: theme)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    func apply(theme: OverlayTheme) {
        for entry in entries {
            entry.button.backgroundColor = theme.surface.uiColor
            entry.button.layer.borderColor = theme.border.uiColor.cgColor
            entry.button.layer.shadowColor = UIColor.black.cgColor
            // Bug is always red on Android; Record turns red while it is the stop button.
            let red = entry.item == .reportBug || (entry.item == .record && isRecording)
            entry.button.tintColor = (red ? theme.danger : theme.foreground).uiColor
        }
    }

    @objc private func handleTap(_ sender: UIButton) {
        guard let entry = entries.first(where: { $0.button === sender }) else { return }
        onSelect?(entry.item)
    }

    /// Android's angles, in degrees clockwise from the right (screen coordinates: +90° is down),
    /// one per item in order, and the radius to fan them at.
    static func fan(around fab: CGRect, in bounds: CGRect) -> (angles: [CGFloat], radius: CGFloat) {
        let nearTop = fab.minY < bounds.minY + bounds.height * 0.25
        let nearBottom = fab.minY > bounds.minY + bounds.height * 0.75
        let onLeft = fab.midX < bounds.midX
        let angles: [CGFloat]
        if nearTop {
            angles = onLeft ? [0, 30, 60, 90] : [180, 150, 120, 90]
        } else if nearBottom {
            angles = onLeft ? [0, -30, -60, -90] : [180, -150, -120, -90]
        } else {
            angles = onLeft ? [-60, -20, 20, 60] : [-120, -160, 160, 120]
        }
        return (angles, nearTop || nearBottom ? edgeRadius : radius)
    }

    /// Places the items on the fan around `fab`, kept on screen.
    func layout(around fab: CGRect, in bounds: CGRect) {
        let fan = Self.fan(around: fab, in: bounds)
        let reach = Self.edgeMargin + Self.miniSize / 2
        for (index, entry) in entries.enumerated() {
            let radians = fan.angles[index] * .pi / 180
            let centre = CGPoint(
                x: fab.midX + fan.radius * cos(radians), y: fab.midY + fan.radius * sin(radians)
            )
            entry.button.center = CGPoint(
                x: min(max(centre.x, bounds.minX + reach), bounds.maxX - reach),
                y: min(max(centre.y, bounds.minY + reach), bounds.maxY - reach)
            )
        }
    }

    /// Android's entrance: each item grows out of the FAB's centre to its place, 220 ms with a
    /// slight overshoot, 25 ms after the one before. At once under Reduce Motion.
    func animateIn(from origin: CGPoint) {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        for (index, entry) in entries.enumerated() {
            let button = entry.button
            button.transform = CGAffineTransform(
                translationX: origin.x - button.center.x, y: origin.y - button.center.y
            ).scaledBy(x: 0.01, y: 0.01)
            button.alpha = 0
            UIView.animate(
                withDuration: 0.22, delay: Double(index) * 0.025,
                usingSpringWithDamping: 0.62, initialSpringVelocity: 0.8,
                options: [.allowUserInteraction], animations: {
                    button.transform = .identity
                    button.alpha = 1
                }
            )
        }
    }

    // MARK: - Test seams

    var itemsForTesting: [Item] { entries.map(\.item) }
    func titleForTesting(_ item: Item) -> String? {
        entries.first { $0.item == item }?.button.accessibilityLabel
    }
    /// Where the item rests, whatever its entrance animation is doing.
    func frameForTesting(_ item: Item) -> CGRect {
        guard let button = entries.first(where: { $0.item == item })?.button else { return .null }
        return CGRect(
            x: button.center.x - button.bounds.width / 2, y: button.center.y - button.bounds.height / 2,
            width: button.bounds.width, height: button.bounds.height
        )
    }
    func buttonForTesting(_ item: Item) -> UIButton? {
        entries.first { $0.item == item }?.button
    }
    func simulateSelectForTesting(_ item: Item) { onSelect?(item) }
}

#endif
