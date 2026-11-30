#if canImport(UIKit)
import UIKit

/// How full the capture library is, above its list (ios-120, Android's `StoragePressureBar`).
///
/// The library evicts its oldest unattached captures to stay under its cap (FR-047). Without this
/// a tester learned about that after it happened, from a capture that was no longer there. The
/// bar says so beforehand, in Android's words and at Android's thresholds.
///
/// The design file has no capture library at all (see FEATURES' open questions), so Android's
/// shape is the reference: `STORAGE`, `used / limit MB`, a 4 pt bar, and a warning line past 80%.
final class StorageMeterView: UIView {

    /// Android's `WARN_RATIO` / `DANGER_RATIO`. The same numbers on both SDKs, so a library at 85%
    /// warns on both or on neither.
    static let warnRatio: Double = 0.8
    static let dangerRatio: Double = 0.9

    enum Level: Equatable {
        case normal, warning, critical

        static func of(used: Int, limit: Int) -> Level {
            let ratio = StorageMeterView.ratio(used: used, limit: limit)
            if ratio >= StorageMeterView.dangerRatio { return .critical }
            if ratio >= StorageMeterView.warnRatio { return .warning }
            return .normal
        }

        /// Android's two sentences, verbatim.
        var warning: String? {
            switch self {
            case .normal:
                return nil
            case .warning:
                return "Running low on space: oldest items may be removed soon. "
                    + "Bug reports are always kept."
            case .critical:
                return "Almost full: oldest items will be removed to make room. "
                    + "Bug reports are always kept."
            }
        }
    }

    static func ratio(used: Int, limit: Int) -> Double {
        guard limit > 0 else { return 0 }
        return min(1, max(0, Double(used) / Double(limit)))
    }

    /// Android's `"%.0f / %.0f MB"`, so both SDKs print the same line for the same library.
    static func usageText(used: Int, limit: Int) -> String {
        let mb = { (bytes: Int) in Int((Double(bytes) / (1024 * 1024)).rounded()) }
        return "\(mb(used)) / \(mb(limit)) MB"
    }

    private let label = UILabel()
    private let usage = UILabel()
    private let track = UIView()
    private let fill = UIView()
    private let warningBox = UIView()
    private let warningIcon = UIImageView()
    private let warningLabel = UILabel()

    private var theme: OverlayTheme
    private(set) var level: Level = .normal
    private var ratio: Double = 0

    init(theme: OverlayTheme) {
        self.theme = theme
        super.init(frame: .zero)
        label.text = "STORAGE"
        label.font = .overlayMono(ofSize: 9, weight: .bold)
        usage.font = .overlayMono(ofSize: 10, weight: .bold)
        usage.textAlignment = .right
        track.layer.cornerRadius = 2
        track.clipsToBounds = true
        track.addSubview(fill)
        warningBox.layer.cornerRadius = OverlayTheme.Radius.small
        warningIcon.contentMode = .scaleAspectFit
        warningIcon.image = OverlayGlyph.warningOctagon.image(size: CGSize(width: 11, height: 11))
        warningLabel.font = .overlay(ofSize: 10, weight: .medium)
        warningLabel.numberOfLines = 0
        warningBox.addSubview(warningIcon)
        warningBox.addSubview(warningLabel)
        warningBox.isHidden = true
        [label, usage, track, warningBox].forEach(addSubview)
        apply(theme: theme)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    func update(used: Int, limit: Int) {
        ratio = StorageMeterView.ratio(used: used, limit: limit)
        level = Level.of(used: used, limit: limit)
        usage.text = StorageMeterView.usageText(used: used, limit: limit)
        warningLabel.text = level.warning
        warningBox.isHidden = level.warning == nil
        applyLevelColours()
        setNeedsLayout()
    }

    func apply(theme: OverlayTheme) {
        self.theme = theme
        label.textColor = theme.muted.uiColor
        track.backgroundColor = theme.surfaceHighest.uiColor
        applyLevelColours()
    }

    /// Accent below 80%, amber from 80%, red from 90%: Android's transition.
    private func applyLevelColours() {
        let colour: OverlayColor
        switch level {
        case .normal:   colour = theme.accent
        case .warning:  colour = theme.warn
        case .critical: colour = theme.danger
        }
        usage.textColor = colour.uiColor
        fill.backgroundColor = colour.uiColor
        warningIcon.tintColor = colour.uiColor
        warningLabel.textColor = colour.uiColor
        warningBox.backgroundColor = colour.withAlpha(0.1).uiColor
    }

    // MARK: - Layout

    private static let inset: CGFloat = 16

    /// Grows by the warning line when there is one, so the list below is pushed down, not covered.
    func height(forWidth width: CGFloat) -> CGFloat {
        let base: CGFloat = 10 + 12 + 6 + 4 + 10
        guard !warningBox.isHidden else { return base }
        return base + warningHeight(forWidth: width - StorageMeterView.inset * 2)
    }

    private func warningHeight(forWidth width: CGFloat) -> CGFloat {
        let textWidth = max(0, width - 8 - 11 - 6 - 8)
        let text = warningLabel.sizeThatFits(CGSize(width: textWidth, height: .greatestFiniteMagnitude))
        return ceil(text.height) + 8 + 6
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let side = StorageMeterView.inset
        let width = bounds.width - side * 2
        label.frame = CGRect(x: side, y: 10, width: width / 2, height: 12)
        usage.frame = CGRect(x: side + width / 2, y: 10, width: width / 2, height: 12)
        track.frame = CGRect(x: side, y: label.frame.maxY + 6, width: width, height: 4)
        fill.frame = CGRect(x: 0, y: 0, width: track.bounds.width * CGFloat(ratio), height: 4)
        guard !warningBox.isHidden else { return }
        let boxHeight = warningHeight(forWidth: width) - 6
        warningBox.frame = CGRect(x: side, y: track.frame.maxY + 6, width: width, height: boxHeight)
        warningIcon.frame = CGRect(x: 8, y: 6, width: 11, height: 11)
        warningLabel.frame = CGRect(
            x: warningIcon.frame.maxX + 6, y: 4,
            width: max(0, warningBox.bounds.width - warningIcon.frame.maxX - 6 - 8),
            height: boxHeight - 8
        )
    }

    // MARK: - Test seams

    var usageTextForTesting: String? { usage.text }
    var warningTextForTesting: String? { warningBox.isHidden ? nil : warningLabel.text }
    var fillWidthForTesting: CGFloat { fill.frame.width }
    var trackWidthForTesting: CGFloat { track.frame.width }
}

#endif
