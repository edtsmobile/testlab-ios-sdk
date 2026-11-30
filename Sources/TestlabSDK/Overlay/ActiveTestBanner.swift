#if canImport(UIKit)
import UIKit

/// The persistent, collapsible banner naming the running test case (FR-012b).
///
/// Follows the design's `active-test-banner`: an accent-bordered card carrying a `● TEST RUNNING`
/// pill, the case title and a chevron; expanded, it adds the case's constraints above a rule.
///
/// It sits **inside the overlay sheet**, between the connection row and the tabs, exactly where
/// `design/mobile-sdk-qa.html` puts it — so "persistent" here means *for the duration of the case*
/// rather than for the life of the app: it never auto-dismisses and the tester cannot close it,
/// only collapse it. See the 2026-08-10 Decision.
final class ActiveTestBanner: UIView {

    private let indicator = UILabel()
    private let titleLabel = UILabel()
    private let chevron = UIImageView()
    private let rule = UIView()
    private var constraintRows: [(chip: UIView, label: UILabel)] = []
    private let constraintsContainer = UIView()
    private static let constraintTextX: CGFloat = 20

    private var theme: OverlayTheme
    private(set) var testCase: PushedTestCase?
    private(set) var isExpanded = false

    /// Collapsed height — the design's 10 pt padding either side of a 20 pt header row.
    static let collapsedHeight: CGFloat = 40
    private static let inset: CGFloat = 12
    /// Gap between the rule and the constraints, and below the last one. Shared by `layoutSubviews`
    /// and `height(forWidth:)` — computing the height from different numbers than the layout uses
    /// is how the last line ends up clipped by the border.
    private static let constraintsGap: CGFloat = 8
    private static let constraintSpacing: CGFloat = 4

    init(theme: OverlayTheme) {
        self.theme = theme
        super.init(frame: .zero)

        layer.cornerRadius = OverlayTheme.Radius.medium
        layer.borderWidth = 1
        isHidden = true

        indicator.text = "● TEST RUNNING"
        indicator.font = .overlay(ofSize: 8, weight: .bold)
        indicator.textAlignment = .center
        indicator.layer.cornerRadius = 4
        indicator.clipsToBounds = true

        titleLabel.font = .overlay(ofSize: 11.5, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail

        chevron.image = OverlayGlyph.chevronUp.image(size: CGSize(width: 12, height: 12))
        chevron.contentMode = .scaleAspectFit
        // Collapsed points **down** — the design's chevron is rotated 180° until expanded.
        chevron.transform = CGAffineTransform(rotationAngle: .pi)

        constraintsContainer.isHidden = true
        rule.isHidden = true

        [indicator, titleLabel, chevron, rule, constraintsContainer].forEach(addSubview)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleTap)))
        apply(theme: theme)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    func apply(theme: OverlayTheme) {
        self.theme = theme
        backgroundColor = theme.surface.uiColor
        layer.borderColor = theme.accent.uiColor.cgColor
        indicator.textColor = theme.accent.uiColor
        // `--accent-dim` is a flat 12% mix, not 15% (ios-dp-008).
        indicator.backgroundColor = theme.accent.withAlpha(0.12).uiColor
        titleLabel.textColor = theme.foreground.uiColor
        chevron.tintColor = theme.muted.uiColor
        rule.backgroundColor = theme.border.uiColor
        constraintRows.forEach { row in
            row.label.textColor = theme.muted.uiColor
            row.chip.layer.borderColor = theme.accent.uiColor.cgColor
            row.chip.backgroundColor = theme.accent.withAlpha(0.12).uiColor
        }
    }

    // MARK: - Contents

    /// Shows the case, or hides the banner entirely when there is none.
    ///
    /// Hidden rather than emptied: a banner reading "TEST RUNNING" with no case named would be
    /// claiming a run that is not happening, and an empty one taking space in the sheet is the
    /// inert affordance FR-050b forbids.
    func show(_ testCase: PushedTestCase?) {
        self.testCase = testCase
        guard let testCase = testCase else {
            isHidden = true
            setExpanded(false)
            return
        }
        defer { onHeightChange?() }

        titleLabel.text = testCase.title
        constraintRows.forEach { $0.chip.removeFromSuperview(); $0.label.removeFromSuperview() }
        // `.tc-constraint-check` — the checkmark lives in a 14×14 chip, not the label text.
        constraintRows = testCase.constraints.map { constraint in
            let chip = UIView()
            chip.layer.cornerRadius = 3
            chip.layer.borderWidth = 1
            chip.layer.borderColor = theme.accent.uiColor.cgColor
            chip.backgroundColor = theme.accent.withAlpha(0.12).uiColor
            let tick = UIImageView(image: OverlayGlyph.tick.image(size: CGSize(width: 8, height: 8)))
            tick.tintColor = theme.accent.uiColor
            tick.contentMode = .scaleAspectFit
            tick.frame = CGRect(x: 3, y: 3, width: 8, height: 8)
            chip.addSubview(tick)

            let label = UILabel()
            label.text = constraint
            label.font = UIFont.overlayMono(ofSize: 10, weight: .regular)
            label.textColor = theme.muted.uiColor
            label.numberOfLines = 0
            constraintsContainer.addSubview(chip)
            constraintsContainer.addSubview(label)
            return (chip, label)
        }
        isHidden = false
        setNeedsLayout()
    }

    // MARK: - Expansion

    @objc private func handleTap() {
        // A case with nothing to show does not pretend to expand.
        guard !constraintRows.isEmpty else { return }
        setExpanded(!isExpanded)
    }

    private func setExpanded(_ expanded: Bool) {
        isExpanded = expanded
        rule.isHidden = !expanded
        constraintsContainer.isHidden = !expanded
        chevron.transform = expanded ? .identity : CGAffineTransform(rotationAngle: .pi)
        onHeightChange?()
        setNeedsLayout()
    }

    /// The sheet re-lays out when the banner grows: it takes height from the inspector below it.
    var onHeightChange: (() -> Void)?

    /// What this banner needs at the given width, for the sheet to lay out around it.
    func height(forWidth width: CGFloat) -> CGFloat {
        guard !isHidden else { return 0 }
        guard isExpanded, !constraintRows.isEmpty else { return Self.collapsedHeight }
        let inner = width - Self.inset * 2
        return Self.collapsedHeight + Self.constraintsGap
            + constraintsHeight(forInnerWidth: inner) + Self.constraintsGap + Self.constraintSpacing
    }

    /// Stacked height of the constraint lines, laying them out when asked to.
    @discardableResult
    private func constraintsHeight(forInnerWidth inner: CGFloat, layingOut: Bool = false) -> CGFloat {
        var y: CGFloat = 0
        let textWidth = inner - Self.constraintTextX
        for (chip, label) in constraintRows {
            let height = max(14, label.sizeThatFits(CGSize(width: textWidth, height: 100)).height)
            if layingOut {
                chip.frame = CGRect(x: 0, y: y + (height - 14) / 2, width: 14, height: 14)
                label.frame = CGRect(x: Self.constraintTextX, y: y, width: textWidth, height: height)
            }
            y += height + Self.constraintSpacing
        }
        return max(0, y - Self.constraintSpacing)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let inset = Self.inset

        // The pill hugs its text, as the design's `padding: 2px 6px` does. A fixed width truncates
        // it to "TEST RUNNI…" — found by looking at a render, not by a test.
        let indicatorWidth = ceil(indicator.sizeThatFits(
            CGSize(width: bounds.width, height: 14)
        ).width) + 12
        indicator.frame = CGRect(x: inset, y: 12, width: indicatorWidth, height: 14)
        chevron.frame = CGRect(x: bounds.width - inset - 20, y: 10, width: 20, height: 20)
        titleLabel.frame = CGRect(
            x: indicator.frame.maxX + 8, y: 10,
            width: max(0, chevron.frame.minX - indicator.frame.maxX - 16), height: 20
        )

        guard isExpanded else { return }
        rule.frame = CGRect(
            x: inset, y: Self.collapsedHeight, width: bounds.width - inset * 2,
            height: 1 / UIScreen.main.scale
        )

        let inner = bounds.width - inset * 2
        constraintsContainer.frame = CGRect(
            x: inset, y: Self.collapsedHeight + Self.constraintsGap, width: inner,
            height: constraintsHeight(forInnerWidth: inner, layingOut: true)
        )
    }

    // MARK: - Test seams

    func simulateTapForTesting() { handleTap() }
    var titleTextForTesting: String? { titleLabel.text }
    var constraintTextsForTesting: [String] { constraintRows.compactMap { $0.label.text } }
    /// In the banner's own coordinates, so a clipped last line is visible to a test.
    var constraintFramesForTesting: [CGRect] {
        constraintRows.map { $0.label.convert($0.label.bounds, to: self) }
    }
    var indicatorFrameForTesting: CGRect { indicator.frame }
    var indicatorFittingWidthForTesting: CGFloat {
        indicator.sizeThatFits(CGSize(width: bounds.width, height: 14)).width
    }
}

#endif
