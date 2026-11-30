#if canImport(UIKit)
import UIKit

/// The crash report as a **tray** over the host app, shown by itself when a crash is waiting
/// (ios-053).
///
/// ## Why a tray and not the full-screen report
///
/// The same `CrashReportView` is inside both, and the difference is who asked for it. Opening a
/// crash from history is a tester going looking: full screen, because that is the task. This one
/// arrives **uninvited**, on the launch after a crash, over whatever screen the host app happens
/// to open with. A full-screen takeover there would be the SDK deciding the tester's next move on
/// their behalf; a tray says "this happened" and leaves the app visible behind it.
///
/// It is also why the backdrop dismisses on tap and the report's own back button closes it: the
/// cheapest possible exit, because the tester did not ask to be here.
///
/// ## Why it exists at all
///
/// Until now a crash could only be found by opening the overlay, then crash history, then the
/// crash — a path a tester has no reason to walk unless they already know a crash happened. The
/// SDK knew, and said nothing. That is the same shape as the 2026-09-03 Decision: **a capability's
/// discoverability is part of the capability**, and this one had a working report nobody was
/// told about.
final class CrashTray: TrayContainerView {

    /// How much of the window the panel takes. Short of full height on purpose — the strip of
    /// host app left visible above it is what makes this read as a sheet over their app rather
    /// than as the app having been replaced.
    private static let heightFraction: CGFloat = 0.86

    private let report: CrashReportView
    /// Forwarded from the report inside, so the controller keeps owning presentation.
    var onOpenDetail: ((RecordDetailView.Subject, UserAction?) -> Void)? {
        get { report.onOpenDetail }
        set { report.onOpenDetail = newValue }
    }
    var onSynced: (() -> Void)? {
        get { report.onSynced }
        set { report.onSynced = newValue }
    }
    var onReportBug: ((CrashReport) -> Void)? {
        get { report.onReportBug }
        set { report.onReportBug = newValue }
    }
    var onRequestPairing: (() -> Void)? {
        get { report.onRequestPairing }
        set { report.onRequestPairing = newValue }
    }
    var onShare: ((String) -> Void)? {
        get { report.onShare }
        set { report.onShare = newValue }
    }
    var onPlayRecording: ((URL) -> Void)? {
        get { report.onPlayRecording }
        set { report.onPlayRecording = newValue }
    }

    private var theme: OverlayTheme

    init(crash: CrashReport, theme: OverlayTheme) {
        self.theme = theme
        self.report = CrashReportView(crash: crash, theme: theme)
        super.init(frame: .zero)
        contentView.clipsToBounds = true

        // The report's own back chevron closes the tray. Two exits rather than one, and neither
        // of them is a control this screen had to invent.
        report.onClose = { [weak self] in self?.closeTray() }
        contentView.addSubview(report)

        apply(theme: theme)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    func apply(theme: OverlayTheme) {
        self.theme = theme
        applyTrayTheme(theme)
        report.apply(theme: theme)
    }

    func refreshSyncState() { report.refreshSyncState() }
    func refreshRecording() { report.refreshRecording() }

    override func panelHeight(forWidth width: CGFloat) -> CGFloat {
        (bounds.height * Self.heightFraction).rounded()
    }

    /// Below the handle, filling the rest. The report draws its own header inside that space —
    /// its `safeAreaInsets.top` is zero here, which is right: it is not at the top of the window
    /// any more, and the notch is above the panel rather than over it.
    override func layoutTrayContents() {
        let top = TrayContainerView.contentTop
        report.frame = CGRect(
            x: 0, y: top, width: contentView.bounds.width,
            height: max(0, contentView.bounds.height - top)
        )
    }

    // MARK: - Test seams

    var reportForTesting: CrashReportView { report }
}

#endif
