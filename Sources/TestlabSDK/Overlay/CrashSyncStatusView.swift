#if canImport(UIKit)
import UIKit

/// The crash report screen's "Sync to Desktop" control (ios-037).
///
/// Everything about crash delivery is otherwise automatic — `PairingCoordinator.streamPendingCrashes`
/// flushes every unsent crash the moment the transport reaches `.paired`, silently. That mechanism
/// predates this file and needed nothing added to it: the device-to-desktop plumbing, the
/// old-session attribution, the reconnect-and-flush, the one-send-per-crash guarantee, all of it
/// was already there. What was missing is what this view adds — a tester has no way to *see* any
/// of that happened. Matched against a reference implementation that has exactly this problem
/// solved: the Android SDK's `CrashDesktopSyncButton`/`DesktopSyncStatus`, five states reduced to
/// four here because iOS's `syncCrash` is synchronous from the caller's point of view (no
/// network round-trip to await before the frame counts as "sent" — the same `queued, not
/// delivered` guarantee Android's own `markCrashSent` makes).
final class CrashSyncStatusView: UIView {

    enum State: Equatable {
        case offline
        case connecting
        case ready
        case synced
    }

    private let button = UIButton(type: .custom)
    private let spinner = UIActivityIndicatorView(style: .medium)
    private var theme: OverlayTheme
    private(set) var state: State = .offline

    var onTap: (() -> Void)?
    /// A tap with no desktop to sync to opens the scanner, Android's `onScanQr` (ios-180).
    var onRequestPairing: (() -> Void)?
    /// The crash's time, for the synced title ("Synced · 23 September 2026, 14:28:15").
    var crashedAt: Date?

    init(theme: OverlayTheme) {
        self.theme = theme
        super.init(frame: .zero)

        layer.cornerRadius = OverlayTheme.Radius.medium
        layer.borderWidth = 1

        button.titleLabel?.font = .overlay(ofSize: 13, weight: .semibold)
        button.addTarget(self, action: #selector(handleTap), for: .touchUpInside)
        addSubview(button)

        spinner.hidesWhenStopped = true
        addSubview(spinner)

        apply(theme: theme)
        setState(.offline)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    func apply(theme: OverlayTheme) {
        self.theme = theme
        spinner.color = theme.muted.uiColor
        applyColors()
    }

    /// No "already this state, skip" guard — `state`'s stored-property default is `.offline`,
    /// the same value `init` sets it to explicitly, so that guard would have made the *first*
    /// call a no-op and left the button with no title, no colour and the default `isEnabled =
    /// true` (found the hard way: a UI test asserting the offline title failed against `nil`).
    /// Reapplying identical values is cheap; skipping the one call that establishes them is not.
    func setState(_ state: State) {
        self.state = state
        // Android's `DesktopSyncState` words, upper case as its button draws them (ios-180): one
        // "Sync to Inspector" whatever the connection, because a tap does the right thing in each.
        switch state {
        case .offline, .connecting, .ready:
            button.setTitle("SYNC TO INSPECTOR", for: .normal)
        case .synced:
            let time = crashedAt.map(CrashSyncStatusView.syncTimeText) ?? ""
            button.setTitle(time.isEmpty ? "SYNCED TO DESKTOP" : "SYNCED · \(time)".uppercased(), for: .normal)
        }
        button.isEnabled = state != .synced
        let isBusy = state == .connecting
        isBusy ? spinner.startAnimating() : spinner.stopAnimating()
        applyColors()
        setNeedsLayout()
    }

    private func applyColors() {
        switch state {
        case .ready:
            backgroundColor = theme.accent.uiColor
            button.setTitleColor(theme.textOnAccent.uiColor, for: .normal)
            layer.borderColor = theme.accent.uiColor.cgColor
        case .synced:
            backgroundColor = theme.success.withAlpha(0.12).uiColor
            button.setTitleColor(theme.success.uiColor, for: .normal)
            layer.borderColor = theme.success.uiColor.cgColor
        case .offline, .connecting:
            // Outlined, as Android's `OutlinedButton`: still a button, the accent says so.
            backgroundColor = .clear
            button.setTitleColor(theme.accent.uiColor, for: .normal)
            layer.borderColor = theme.accent.uiColor.cgColor
        }
    }

    /// Android's `formatCrashSyncTime`: "23 September 2026, 14:28:15".
    static func syncTimeText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "dd MMMM yyyy, HH:mm:ss"
        return formatter.string(from: date)
    }

    @objc private func handleTap() {
        switch state {
        case .ready: onTap?()
        case .offline, .connecting: onRequestPairing?()
        case .synced: break
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        button.frame = bounds
        spinner.frame = CGRect(x: 12, y: (bounds.height - 20) / 2, width: 20, height: 20)
        // The label centres on the whole width normally; while the spinner is visible, indent the
        // title so the two don't overlap rather than centring the spinner over the text.
        button.titleEdgeInsets = state == .connecting
            ? UIEdgeInsets(top: 0, left: 16, bottom: 0, right: 0)
            : .zero
    }

    // MARK: - Test seams

    func simulateTapForTesting() { handleTap() }
    var titleForTesting: String? { button.title(for: .normal) }
    var isEnabledForTesting: Bool { button.isEnabled }
}

#endif
