#if canImport(UIKit)
import UIKit

/// The New Bug Report screen (ios-076).
///
/// Full-screen inside the overlay's **own** window, like `RecordDetailView` and for the same
/// reason: there is no host view controller to present from, and reaching for one would put SDK UI
/// in the host's hierarchy (FR-049b, R17).
///
/// Android's `NewBugReportModal` is 948 lines in one file. This is split the way ios-038 split the
/// inspector — the accordion is its own type, the severity row reuses `ChipRow`, the header chip is
/// `OverlayHeaderChip` — so the screen itself reads as a layout rather than a program.
///
/// **Severity colours are mapped by role, not copied.** Android takes `fail`/`warn`/`text2`/`text3`
/// from the *frontend's* palette; `design/mobile-sdk-qa.css` has no `--text-2`/`--text-3`, so there
/// is nothing here to be faithful to. P0 is `danger`, P1 `warn`, P2 `muted` — deliberately
/// unemphatic, since it is the default a tester who chooses nothing files — and P3 a dimmer `muted`
/// still. That is audit #5's rule: where the design is silent, port the capability and let the
/// arrangement be iOS's own.
final class BugReportView: UIView {

    /// How many captures one report can carry — **the only home for this number** (ios-096).
    ///
    /// `5`, following Android's `e3eb2e2`. It was `2`, and its own comment sourced that to
    /// Android; Android raised it to 5 **the same day ios-093 shipped iOS's matching 2**, which
    /// is the fourth time this SDK has matched Android's implementation and been overtaken.
    /// `design/mobile-sdk-qa.html` is silent on any attachment limit, so there is no iOS-side
    /// reason to hold at 2 and Principle II says to follow.
    ///
    /// **Checked before it moved:** the attachment rows are a vertical stack inside the form's
    /// scroll view, not a fixed pair of slots, so five lay out exactly as two did — 52 pt each,
    /// and the content grows. That check is what the row was gated on.
    ///
    /// `CaptureLibraryView` reads this rather than keeping its own copy: ios-093 declared a second
    /// `maxAttachments`, and two constants for one rule is the drift ios-054 and ios-099 were
    /// both about.
    static let maxAttachments = 5

    var onClose: (() -> Void)?
    /// Raised instead of `onClose` when backing out would lose typed work (ios-098). The
    /// controller owns the popup, as it does for the inspector's clear (FR-027b).
    var onConfirmDiscard: (() -> Void)?
    /// Asks the controller to offer the evidence sources (ios-106): the photo library (ios-078)
    /// or the capture library. The controller owns presentation, from the overlay's **own**
    /// controller, never the host's.
    var onAddEvidence: (() -> Void)?
    /// Handed the finished report, so the controller owns what happens next (a toast, a dismissal).
    var onSubmitted: ((BugReport) -> Void)?
    /// Asked before submitting. Filing syncs over the desktop socket, so submitting unpaired loses
    /// the sync path silently — ios-077 turns this into the pairing gate.
    var onRequiresPairing: (() -> Void)?
    /// The test plan card's tap while unpaired (ios-128): the pairing sheet, with no "can't file"
    /// toast, because nothing was refused.
    var onRequestPairing: (() -> Void)?
    /// A one-line notice for the controller to toast, such as why the idle card does nothing.
    var onNotice: ((String) -> Void)?
    /// A diagnostics row was tapped (ios-178): the controller opens the record's detail over the
    /// report, as it does for the inspector and a crash, and its back returns here.
    var onOpenDetail: ((RecordDetailView.Subject, UserAction?) -> Void)?
    /// The window the rows came from, to find the action a record belongs to.
    private var diagnosticsWindow: LogWindow?
    /// A tapped video attachment (ios-137). The controller owns the player, as for the library.
    var onPlayAttachment: ((URL) -> Void)?

    private let header = UIView()
    private let backButton = OverlayHeaderChip(kind: .back)
    private let title = UILabel()
    private let sessionLabel = UILabel()

    private let scroll = UIScrollView()
    private let content = UIView()

    /// Android's TEST PLAN & TEST CASE section (ios-128), first in the form as Android places it.
    private let testPlanLabel = UILabel()
    private lazy var testPlanCard = BugTestPlanCard(theme: theme)
    private var testCasePicker: TestCasePickerView?
    /// The desktop's runner as last pushed, and whether it can be reached. Set by the controller.
    private var runner: RunnerState = .idle
    private var isDesktopPaired = false
    /// The case the report will be linked to. Starts as the one the desktop is running and follows
    /// it until the tester picks, as Android's does; `nil` is "None".
    private var selectedTestCaseId: String?
    private var hasPickedTestCase = false
    private let severityLabel = UILabel()
    private let severityRow = ChipRow()
    private let titleField = UITextField()
    private let descriptionView = UITextView()
    private let descriptionPlaceholder = UILabel()
    private let attachmentsLabel = UILabel()
    /// Android's `WHAT HAPPENED` over the three diagnostics sections (ios-118).
    private let diagnosticsLabel = UILabel()
    /// Attach from the photo library (ios-078). **Present on iOS 13 too, and disabled with a
    /// reason** — FR-050b: a capability that cannot work is shown as unavailable-on-this-OS, never
    /// hidden and never inert.
    private let addFromLibraryButton = UIButton(type: .custom)
    private var attachmentRows: [BugAttachmentRow] = []
    /// The AUTO VIDEO slot while the last seconds compile (ios-127, Android's spinner card), so the
    /// list does not jump when the video lands.
    private lazy var pendingVideoRow = PendingVideoRow(theme: theme)

    private let actionsAccordion: BugDiagnosticsAccordion
    private let networkAccordion: BugDiagnosticsAccordion
    private let logsAccordion: BugDiagnosticsAccordion

    /// A tapped picture attachment, full screen with pinch-to-zoom (ios-137): the capture
    /// library's own viewer, so both places zoom the same way.
    private let preview = CapturePreviewView()

    private let submitBar = UIView()
    private let submitButton = UIButton(type: .custom)

    // MARK: Submission progress (ios-179, Android `11249d4`)

    /// Where a submitted report is, as Android's `BugReportSubmissionState`.
    enum Submission: Equatable {
        case idle
        case saving
        case sending
        case uploading(done: Int, total: Int, percent: Int)
        case delivered
        case failed(message: String, stage: Stage)

        enum Stage: Equatable { case save, send, media }
    }
    private(set) var submission: Submission = .idle {
        didSet { if submission != oldValue { refreshChrome() } }
    }
    /// The report once saved: what a retry re-sends, and what the progress follows.
    private var filed: BugReport?
    private var pollTimer: Timer?
    private var stageStartedAt = Date()
    private var disconnectedSince: Date?
    /// Android's numbers: 20 s for the report's ack, 120 s for the media, 15 s of lost connection
    /// before an upload counts as failed, and 0.8 s on "Delivered to Desktop!" before closing.
    static var ackTimeout: TimeInterval = 20
    static var mediaTimeout: TimeInterval = 120
    static var disconnectGrace: TimeInterval = 15
    static var deliveredPause: TimeInterval = 0.8
    static var pollInterval: TimeInterval = 0.25
    /// "Continue in background" during the upload: the controller closes the report.
    var onContinueInBackground: (() -> Void)?

    private let progressLabel = UILabel()
    private let percentLabel = UILabel()
    private let progressBar = UIProgressView(progressViewStyle: .default)
    private let backgroundButton = UIButton(type: .custom)
    private let failureLabel = UILabel()
    private let dismissButton = UIButton(type: .custom)
    private let retryButton = UIButton(type: .custom)

    private var theme: OverlayTheme
    /// Android's default, and the one a report carries when the tester chooses nothing (ios-076).
    static let defaultSeverity: BugReport.Severity = .p2
    private var severity: BugReport.Severity = BugReportView.defaultSeverity
    private(set) var attachments: [ScreenCapture]
    private let sessionName: String?
    private let sessionId: UUID?

    /// What a report opened from somewhere other than a blank form starts with (ios-180).
    struct Prefill {
        let title: String
        let description: String
        let severity: BugReport.Severity
        /// Diagnostics fixed in advance, shown and filed instead of the live window: a crash's.
        let context: LogWindow?
    }
    private let prefill: Prefill?

    /// - Parameters:
    ///   - attachments: captures the tester arrived with. Capped at `maxAttachments`; more than
    ///     that is a caller error rather than something to silently drop, so it is clamped here and
    ///     the counter shows the truth.
    ///   - sessionName: what the top bar says. Resolved by the caller from `SessionStore` — the
    ///     ios-049 rule again, and it resolves to the **attached media's** session rather than the
    ///     live one, which is why `TestlabSDK.submitBugReport` takes an override.
    init(
        attachments: [ScreenCapture] = [],
        sessionId: UUID? = nil,
        sessionName: String? = nil,
        prefill: Prefill? = nil,
        theme: OverlayTheme
    ) {
        self.prefill = prefill
        self.attachments = Array(attachments.prefix(BugReportView.maxAttachments))
        self.sessionId = sessionId
        self.sessionName = sessionName
        self.theme = theme
        self.actionsAccordion = BugDiagnosticsAccordion(
            title: "Your steps",
            emptyLine: "No recent steps: what you do in the app will show up here.",
            theme: theme
        )
        self.networkAccordion = BugDiagnosticsAccordion(
            title: "Network activity", emptyLine: "No recent network activity.", theme: theme
        )
        self.logsAccordion = BugDiagnosticsAccordion(
            title: "App messages", emptyLine: "No recent app messages.", theme: theme
        )
        super.init(frame: .zero)
        networkAccordion.onSelectRequest = { [weak self] request in
            self?.onOpenDetail?(.request(request), self?.diagnosticsWindow?.action(for: request.actionId))
        }
        logsAccordion.onSelectLog = { [weak self] log in
            self?.onOpenDetail?(.log(log), self?.diagnosticsWindow?.action(for: log.actionId))
        }
        build()
        if let prefill = prefill {
            titleField.text = prefill.title
            descriptionView.text = prefill.description
            severity = prefill.severity
            configureSeverityRow()
        }
        apply(theme: theme)
        reloadDiagnostics()
        refreshChrome()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    private func build() {
        // One header, like the app-log detail: a back chip and a title. **No second close button
        // and no share pill** — Android's revamp (`4e07a4b`) removed both, because two ways out of
        // a form the tester is filling in is two ways to lose it by accident.
        backButton.addTarget(self, action: #selector(handleBack), for: .touchUpInside)
        title.text = "New Bug Report"
        title.font = .overlay(ofSize: 16, weight: .bold)
        sessionLabel.font = UIFont.overlayMono(ofSize: 10, weight: .regular)
        [backButton, title, sessionLabel].forEach(header.addSubview)
        addSubview(header)

        testPlanLabel.text = "TEST PLAN & TEST CASE"
        testPlanLabel.font = .overlay(ofSize: 10, weight: .semibold)
        testPlanCard.onTap = { [weak self] in self?.handleTestPlanTap() }

        severityLabel.text = "SEVERITY"
        severityLabel.font = .overlay(ofSize: 10, weight: .semibold)

        titleField.font = .overlay(ofSize: 14)
        titleField.borderStyle = .none
        titleField.layer.cornerRadius = OverlayTheme.Radius.medium
        titleField.layer.borderWidth = 1
        titleField.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 10, height: 1))
        titleField.leftViewMode = .always
        titleField.addTarget(self, action: #selector(handleTitleChanged), for: .editingChanged)

        descriptionView.font = .overlay(ofSize: 13)
        descriptionView.layer.cornerRadius = OverlayTheme.Radius.medium
        descriptionView.layer.borderWidth = 1
        descriptionView.textContainerInset = UIEdgeInsets(top: 10, left: 6, bottom: 10, right: 6)
        descriptionView.delegate = self
        // A `UITextView` has no placeholder, so one is drawn behind it — dimmed, as Android's
        // revamp specifies for both inputs.
        descriptionPlaceholder.text = "1. Go to Cart\n2. Apply voucher 'SUMMER'\n3. Observe the crash"
        descriptionPlaceholder.font = .overlay(ofSize: 13)
        descriptionPlaceholder.numberOfLines = 0

        attachmentsLabel.font = .overlay(ofSize: 10, weight: .semibold)
        diagnosticsLabel.text = "WHAT HAPPENED"
        diagnosticsLabel.font = .overlay(ofSize: 10, weight: .semibold)
        addFromLibraryButton.titleLabel?.font = .overlay(ofSize: 11, weight: .semibold)
        addFromLibraryButton.addTarget(
            self, action: #selector(handleAddFromLibrary), for: .touchUpInside
        )

        [testPlanLabel, testPlanCard, severityLabel, severityRow, titleField, descriptionView, attachmentsLabel,
         addFromLibraryButton, diagnosticsLabel,
         actionsAccordion, networkAccordion, logsAccordion].forEach(content.addSubview)
        descriptionView.addSubview(descriptionPlaceholder)
        scroll.addSubview(content)
        addSubview(scroll)

        // **Sticky**, not the last thing in the scroll view: a tester who has typed a description
        // should not have to scroll back past the diagnostics to submit.
        submitButton.titleLabel?.font = .overlay(ofSize: 14, weight: .bold)
        submitButton.layer.cornerRadius = OverlayTheme.Radius.medium
        submitButton.addTarget(self, action: #selector(handleSubmit), for: .touchUpInside)
        submitBar.addSubview(submitButton)
        progressLabel.font = .overlay(ofSize: 12, weight: .semibold)
        percentLabel.font = .overlay(ofSize: 12, weight: .bold)
        percentLabel.textAlignment = .right
        backgroundButton.setTitle("Continue in background", for: .normal)
        backgroundButton.titleLabel?.font = .overlay(ofSize: 12, weight: .semibold)
        backgroundButton.addTarget(self, action: #selector(handleContinueInBackground), for: .touchUpInside)
        failureLabel.font = .overlay(ofSize: 12)
        failureLabel.numberOfLines = 2
        dismissButton.setTitle("Dismiss", for: .normal)
        dismissButton.titleLabel?.font = .overlay(ofSize: 12)
        dismissButton.layer.cornerRadius = OverlayTheme.Radius.medium
        dismissButton.layer.borderWidth = 1
        dismissButton.addTarget(self, action: #selector(handleDismissAfterFailure), for: .touchUpInside)
        retryButton.setTitle("Retry", for: .normal)
        retryButton.titleLabel?.font = .overlay(ofSize: 12, weight: .bold)
        retryButton.layer.cornerRadius = OverlayTheme.Radius.medium
        retryButton.addTarget(self, action: #selector(handleRetry), for: .touchUpInside)
        [progressLabel, percentLabel, progressBar, backgroundButton, failureLabel, dismissButton, retryButton]
            .forEach(submitBar.addSubview)
        addSubview(submitBar)

        preview.isHidden = true
        preview.onClose = { [weak self] in self?.preview.isHidden = true }
        addSubview(preview)

        configureSeverityRow()
        rebuildAttachments()
    }

    /// Re-configured rather than mutated on selection: `ChipRow` styles its chips in `configure`,
    /// which is how the sort/filter sheet drives it too (`rebuildChips`). One path to a styled row.
    private func configureSeverityRow() {
        severityRow.configure(
            items: BugReport.Severity.allCases.map {
                ChipRow.Item(id: $0.rawValue, title: $0.label, activeColor: colour(for: $0))
            },
            selectedId: severity.rawValue,
            theme: theme
        ) { [weak self] id in
            guard let self = self, let id = id,
                  let picked = BugReport.Severity(rawValue: id) else { return }
            self.severity = picked
            self.configureSeverityRow()
            self.setNeedsLayout()
        }
    }

    private func colour(for severity: BugReport.Severity) -> OverlayColor {
        switch severity {
        case .p0: return theme.danger
        case .p1: return theme.warn
        case .p2: return theme.muted
        case .p3: return theme.muted.withAlpha(0.6)
        }
    }

    func apply(theme: OverlayTheme) {
        self.theme = theme
        backgroundColor = theme.background.uiColor
        header.backgroundColor = theme.surface.uiColor
        backButton.apply(theme: theme)
        title.textColor = theme.foreground.uiColor
        sessionLabel.textColor = theme.muted.uiColor
        severityLabel.textColor = theme.muted.uiColor
        testPlanLabel.textColor = theme.muted.uiColor
        testPlanCard.apply(theme: theme)
        testCasePicker?.apply(theme: theme)
        attachmentsLabel.textColor = theme.muted.uiColor
        diagnosticsLabel.textColor = theme.muted.uiColor
        addFromLibraryButton.setTitleColor(theme.accent.uiColor, for: .normal)
        addFromLibraryButton.setTitleColor(theme.muted.uiColor, for: .disabled)
        for field in [titleField] {
            field.backgroundColor = theme.surface.uiColor
            field.textColor = theme.foreground.uiColor
            field.layer.borderColor = theme.border.uiColor.cgColor
            field.attributedPlaceholder = NSAttributedString(
                string: "e.g. Checkout button crashes when a voucher is applied",
                attributes: [.foregroundColor: theme.muted.withAlpha(0.7).uiColor]
            )
        }
        descriptionView.backgroundColor = theme.surface.uiColor
        descriptionView.textColor = theme.foreground.uiColor
        descriptionView.layer.borderColor = theme.border.uiColor.cgColor
        descriptionPlaceholder.textColor = theme.muted.withAlpha(0.7).uiColor
        KeyboardDoneBar.dress(titleField, theme: theme)
        KeyboardDoneBar.dress(descriptionView, theme: theme)
        submitBar.backgroundColor = theme.surface.uiColor
        submitButton.setTitleColor(theme.textOnAccent.uiColor, for: .normal)
        progressLabel.textColor = theme.foreground.uiColor
        percentLabel.textColor = theme.accent.uiColor
        progressBar.progressTintColor = theme.accent.uiColor
        progressBar.trackTintColor = theme.border.uiColor
        backgroundButton.setTitleColor(theme.muted.uiColor, for: .normal)
        failureLabel.textColor = theme.danger.uiColor
        dismissButton.setTitleColor(theme.foreground.uiColor, for: .normal)
        dismissButton.layer.borderColor = theme.border.uiColor.cgColor
        retryButton.backgroundColor = theme.accent.uiColor
        retryButton.setTitleColor(theme.textOnAccent.uiColor, for: .normal)
        [actionsAccordion, networkAccordion, logsAccordion].forEach { $0.apply(theme: theme) }
        configureSeverityRow()
        refreshChrome()
    }

    // MARK: - Content

    /// The same window the filed report will carry (`TestlabSDK.bugContext`), so what the tester
    /// reviews is what gets attached. It is scoped to the newest attachment, so it is re-read
    /// whenever one is added (ios-105).
    private func reloadDiagnostics() {
        let context = prefill?.context ?? TestlabSDKCore.shared.deviceStore.map {
            TestlabSDK.bugContext(from: $0.live, attachments: attachments, sessionId: sessionId)
        }
        let actions = context?.userActions ?? []
        let requests = RequestFolder.fold(context?.apiLogEvents ?? [])
        let logs = context?.appLogEvents ?? []

        actionsAccordion.setLines(actions.map {
            "[\($0.type.rawValue.uppercased())] \($0.label) (\($0.screenContext))"
        })
        // The dashboard's rows, each opening its detail (ios-178, Android `b3371d3`).
        networkAccordion.setRequests(requests)
        logsAccordion.setLogs(logs)
        diagnosticsWindow = context
    }

    private func rebuildAttachments() {
        attachmentRows.forEach { $0.removeFromSuperview() }
        attachmentRows = attachments.map { capture in
            let row = BugAttachmentRow(capture: capture, theme: theme)
            row.onRemove = { [weak self] in self?.remove(capture) }
            row.onPreview = { [weak self] in self?.previewAttachment(capture) }
            content.addSubview(row)
            return row
        }
    }

    /// Android's tap-to-preview (ios-137): a video plays, a picture opens full screen. An import
    /// or an auto-evidence capture has no library record yet, but its bytes are on disk, which is
    /// all either viewer needs.
    private func previewAttachment(_ capture: ScreenCapture) {
        guard FileManager.default.fileExists(atPath: capture.localPath) else { return }
        if capture.type == .recording {
            onPlayAttachment?(URL(fileURLWithPath: capture.localPath))
            return
        }
        endEditing(true)
        bringSubviewToFront(preview)
        preview.show(capture: capture, theme: theme)
    }

    /// Takes one capture off the report (ios-114, Android `3e93455`). A library capture just
    /// comes off; an ephemeral one (an import, or the auto-evidence screenshot) had no record and
    /// now has no report either, so its bytes go at once rather than at dismiss.
    private func remove(_ capture: ScreenCapture) {
        attachments.removeAll { $0.captureId == capture.captureId }
        if capture.source.isEphemeral, let store = TestlabSDKCore.shared.deviceStore {
            MediaImporter.discardUnfiled([capture], store: store)
        }
        reloadDiagnostics()
        rebuildAttachments()
        refreshChrome()
        setNeedsLayout()
    }

    private func refreshChrome() {
        sessionLabel.text = BugReportView.sessionLine(for: sessionName)
        attachmentsLabel.text =
            "ATTACHED MEDIA  \(attachments.count)/\(BugReportView.maxAttachments)"
        // Says what it will do, or why it cannot (FR-050b). "Needs iOS 14" names the version, so
        // a tester on iOS 13 knows it is their OS and not a broken build.
        // Always works: even a full report can swap captures in the library picker (ios-106).
        // Which source can't run, and why, is said on that source's row (FR-050b).
        addFromLibraryButton.setTitle("+ Add", for: .normal)
        descriptionPlaceholder.isHidden = !descriptionView.text.isEmpty
        // Android's words for each stage (ios-179).
        let title: String
        switch submission {
        case .idle, .failed: title = "Submit Bug"
        case .saving: title = "Saving report..."
        case .sending: title = "Sending report to desktop..."
        case .uploading: title = ""
        case .delivered: title = "Delivered to Desktop!"
        }
        submitButton.setTitle(title, for: .normal)
        // A title is required — Android toasts "Please enter a bug title" on an empty one; refusing
        // to enable the button says the same thing before the tester has to be told.
        let canSubmit = !trimmedTitle.isEmpty && submission == .idle
        submitButton.isEnabled = canSubmit
        submitButton.alpha = canSubmit || isSubmitting ? 1 : 0.4
        submitButton.backgroundColor = submission == .delivered ? theme.success.uiColor : theme.accent.uiColor
        var isUploading = false, isFailed = false
        switch submission {
        case let .uploading(done, total, percent):
            isUploading = true
            progressLabel.text = "Uploading media (\(done)/\(total))"
            percentLabel.text = "\(percent)%"
            progressBar.progress = Float(percent) / 100
        case let .failed(message, _):
            isFailed = true
            failureLabel.text = message
        default:
            break
        }
        submitButton.isHidden = isUploading || isFailed
        [progressLabel, percentLabel, progressBar, backgroundButton].forEach { $0.isHidden = !isUploading }
        [failureLabel, dismissButton, retryButton].forEach { $0.isHidden = !isFailed }
        setNeedsLayout()
    }

    /// What the header says about which session this report is filed against.
    ///
    /// **A default-named session already begins with the word** — ios-057 made a session read as
    /// its start time (`Session 2026-09-21 14:05:11`) rather than a UUID — so prefixing every name
    /// produced `Session: Session 2026-09-21 14:05:11`. Found by rendering the screen during
    /// ios-096's visual pass; seventeen assertions on this screen had never read the sentence.
    ///
    /// A **renamed** session still needs the word: `Checkout regression` alone does not say what
    /// it is. So the prefix is added only when the name does not already carry it, and the test
    /// for "already carries it" reads `RecordedSession.namePrefix` rather than a second copy of the
    /// string — the ios-096 lesson, where two constants for one rule had just cost a row.
    static func sessionLine(for name: String?) -> String {
        guard let name = name else { return "No session" }
        return name.hasPrefix(RecordedSession.namePrefix) ? name : "Session: \(name)"
    }

    private var trimmedTitle: String {
        titleField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    // MARK: - Actions

    /// **Asks only when there is something to lose (ios-098).**
    ///
    /// ios-077 already made this argument and stopped one step short of the close button: it kept
    /// the form alive *under* the pairing sheet because "asking someone to retype a bug report is
    /// how a bug stops getting reported". The same sentence applies to the back chip, which until
    /// now threw a typed title, description and severity away without a word.
    ///
    /// **Android prompts unconditionally** (`afb5235`: its back handler always raises the dialog),
    /// so backing out of a form you never touched still asks. iOS asks only when the tester has
    /// actually put something in — the same distinction the clear popup already draws when it says
    /// "There is nothing to clear" and disables its own confirm button. A prompt that fires when
    /// nothing is at stake is how testers learn to dismiss prompts without reading them.
    ///
    /// Attachments deliberately do **not** count. Arriving with one is the entry point ios-080
    /// built — a capture's *Report* action — not work the tester did in this screen, and backing
    /// out is how that choice is undone.
    /// Whether the picker can run at all (ios-078).
    ///
    /// `PHPickerViewController` is iOS 14+. Below it the control stays on screen and says why —
    /// FR-050b, and the same shape as `OSLogStore`'s iOS 15+ enhancement over a working baseline
    /// (R12 / Delta D1). Hiding it would leave a tester on iOS 13 wondering whether the SDK can
    /// do this at all; a dead button would be worse still.
    static var isLibraryAttachAvailable: Bool {
        if #available(iOS 14, *) { return true }
        return false
    }

    /// What the photo library's row says and whether it works — **a value, not a branch** (ios-078;
    /// the row moved into `EvidenceSourceTray` at ios-106).
    ///
    /// Extracted because the obvious test cannot reach the unavailable case: the simulator runs a
    /// current iOS, so `isLibraryAttachAvailable` is always `true` there and an `if/else` on it
    /// leaves the iOS 13 arm dead. Break-testing found exactly that — hiding the control on iOS 13
    /// failed nothing. Same split as ios-045's `shouldKeepBytes` and ios-061's `DiagnosticRecord`:
    /// the deciding half is a tested value and the framework half is thin.
    ///
    /// **"Needs iOS 14" names the version** rather than saying "unavailable", so a tester knows it
    /// is their OS and not a broken build (FR-050b).
    struct PhotoLibraryState: Equatable {
        /// Why it can't be used, or `nil` when it can.
        let detail: String?
        var isEnabled: Bool { detail == nil }
    }

    static func photoLibraryState(isAvailable: Bool, hasRoom: Bool) -> PhotoLibraryState {
        guard isAvailable else { return PhotoLibraryState(detail: "Needs iOS 14") }
        return PhotoLibraryState(detail: hasRoom ? nil : "Report full")
    }

    var photoLibraryState: PhotoLibraryState {
        BugReportView.photoLibraryState(
            isAvailable: BugReportView.isLibraryAttachAvailable,
            hasRoom: remainingAttachmentCapacity > 0
        )
    }

    /// What the library picker may hold: the cap, less the ephemeral captures it can't show.
    var libraryPickCapacity: Int {
        BugReportView.maxAttachments - attachments.filter { $0.source.isEphemeral }.count
    }

    /// How many more a report can take, so the picker asks for exactly that many.
    var remainingAttachmentCapacity: Int {
        max(0, BugReportView.maxAttachments - attachments.count)
    }

    @objc private func handleAddFromLibrary() { onAddEvidence?() }

    /// The library picker's answer (ios-106): these become the report's library captures, and
    /// its ephemeral ones stay. Unchecked in the picker means off the report.
    ///
    /// Auto evidence stays first, where Android renders it: it is the moment the tester tapped.
    func replaceLibraryAttachments(with captures: [ScreenCapture]) {
        let auto = attachments.filter { $0.source == .autoEvidence }
        let imports = attachments.filter { $0.source == .imported }
        attachments = Array(
            (auto + captures.filter { $0.source == .sdk } + imports).prefix(BugReportView.maxAttachments)
        )
        reloadDiagnostics()
        rebuildAttachments()
        refreshChrome()
        setNeedsLayout()
    }

    /// Adds what the tester picked, clamped to what is left. Called by the controller once the
    /// picker returns — the view never touches `PHPicker` itself, which is what keeps it testable.
    /// Shows or hides the AUTO VIDEO placeholder (ios-127).
    func showPendingVideo(_ pending: Bool) {
        if pending, pendingVideoRow.superview == nil { content.addSubview(pendingVideoRow) }
        pendingVideoRow.isHidden = !pending
        setNeedsLayout()
    }

    var isPendingVideoVisible: Bool { pendingVideoRow.superview != nil && !pendingVideoRow.isHidden }

    /// Auto evidence goes **after the other auto evidence**, not at the end: the moment of the tap
    /// comes first, where Android renders it (ios-127). Clamped to what the report can hold.
    /// - Returns: whether it was attached; a full report cannot take it.
    @discardableResult
    func attachAutoEvidence(_ capture: ScreenCapture) -> Bool {
        guard remainingAttachmentCapacity > 0 else { return false }
        let index = (attachments.lastIndex { $0.source == .autoEvidence }).map { $0 + 1 } ?? 0
        attachments.insert(capture, at: index)
        reloadDiagnostics()
        rebuildAttachments()
        refreshChrome()
        setNeedsLayout()
        return true
    }

    func attach(_ captures: [ScreenCapture]) {
        guard !captures.isEmpty else { return }
        attachments += captures.prefix(remainingAttachmentCapacity)
        reloadDiagnostics()
        rebuildAttachments()
        refreshChrome()
        setNeedsLayout()
    }

    @objc private func handleBack() {
        // Once saved, nothing typed can be lost: the report is on the device and goes on the next
        // pairing (ios-164), so back just closes.
        guard filed == nil, hasUnsavedWork else {
            onClose?()
            return
        }
        onConfirmDiscard?()
    }

    /// Whether anything typed or chosen in *this screen* would be lost.
    var hasUnsavedWork: Bool {
        !trimmedTitle.isEmpty
            || !descriptionView.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || severity != BugReportView.defaultSeverity
    }
    @objc private func handleTitleChanged() { refreshChrome() }

    @objc private func handleSubmit() {
        guard !isSubmitting, !trimmedTitle.isEmpty else { return }
        guard TestlabSDK.isPaired else {
            onRequiresPairing?()
            return
        }
        submission = .saving

        let description = descriptionView.text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Imports get their records now, the moment they become evidence, and the submit
        // attaches them with everything else (ios-104).
        if let store = TestlabSDKCore.shared.deviceStore {
            MediaImporter.file(attachments, store: store)
        }
        TestlabSDK.fileBugReport(
            title: trimmedTitle,
            description: description.isEmpty ? nil : description,
            severity: severity,
            captureIds: attachments.map(\.captureId),
            sessionId: sessionId,
            testPlanId: linkedTestPlanId,
            testCaseId: linkedTestCase?.id,
            context: prefill?.context
        ) { [weak self] report in
            guard let self = self else { return }
            guard let report = report else {
                self.submission = .failed(message: "Failed to save bug report.", stage: .save)
                return
            }
            self.filed = report
            self.startStage(.sending)
        }
    }

    // MARK: - Submission progress (ios-179)

    var isSubmitting: Bool {
        switch submission {
        case .saving, .sending, .uploading, .delivered: return true
        case .idle, .failed: return false
        }
    }

    private func startStage(_ next: Submission) {
        submission = next
        stageStartedAt = Date()
        disconnectedSince = nil
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
            self?.pollSubmission()
        }
        pollSubmission()
    }

    private func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    /// Follows the saved report: synced by the desktop's ack (ios-175), then its captures stored by
    /// their `media_chunk_ack`s (ios-168).
    private func pollSubmission() {
        guard let store = TestlabSDKCore.shared.deviceStore, let report = filed else { return }
        let elapsed = Date().timeIntervalSince(stageStartedAt)
        switch submission {
        case .sending:
            if store.bugs.report(withId: report.bugId)?.syncedAt != nil {
                report.captureIds.isEmpty ? deliver() : startStage(uploadProgress(of: report, in: store))
            } else if elapsed > Self.ackTimeout {
                stopPolling()
                submission = .failed(
                    message: TestlabSDK.isPaired
                        ? "Desktop did not acknowledge report. Report saved locally."
                        : "Desktop not connected. Report saved locally.",
                    stage: .send
                )
            }
        case .uploading:
            let progress = uploadProgress(of: report, in: store)
            if case let .uploading(done, total, _) = progress, done >= total { return deliver() }
            submission = progress
            if TestlabSDK.isPaired {
                disconnectedSince = nil
            } else if let since = disconnectedSince {
                if Date().timeIntervalSince(since) > Self.disconnectGrace {
                    stopPolling()
                    submission = .failed(message: "Connection lost during media upload.", stage: .media)
                }
            } else {
                disconnectedSince = Date()
            }
            if elapsed > Self.mediaTimeout, case .uploading = submission {
                stopPolling()
                submission = .failed(
                    message: "Media upload taking too long. You can retry or finish in background.",
                    stage: .media
                )
            }
        default:
            stopPolling()
        }
    }

    /// Captures stored over attached, and the desktop's acked bytes over their size.
    private func uploadProgress(of report: BugReport, in store: DeviceStore) -> Submission {
        let captures = store.captures.all.filter { report.captureIds.contains($0.captureId) }
        let done = captures.filter { $0.uploadState == .stored }.count
        let size = captures.reduce(0) { $0 + max(1, $1.byteSize) }
        let held = captures.reduce(0) { total, capture in
            capture.uploadState == .stored
                ? total + max(1, capture.byteSize)
                : total + min(capture.byteSize, PairingCoordinator.shared.media.ackedBytes(captureId: capture.captureId))
        }
        let percent = size > 0 ? min(100, held * 100 / size) : 100
        return .uploading(done: done, total: captures.count, percent: percent)
    }

    private func deliver() {
        stopPolling()
        submission = .delivered
        guard let report = filed else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.deliveredPause) { [weak self] in
            self?.onSubmitted?(report)
        }
    }

    @objc private func handleRetry() {
        guard case let .failed(_, stage) = submission else { return }
        switch stage {
        case .save:
            submission = .idle
            handleSubmit()
        case .send:
            guard let report = filed else { return }
            guard TestlabSDK.isPaired else {
                submission = .failed(message: "Desktop not connected. Reconnect before retrying.", stage: .send)
                return
            }
            PairingCoordinator.shared.syncBug(report)
            startStage(.sending)
        case .media:
            guard let report = filed, let store = TestlabSDKCore.shared.deviceStore else { return }
            let media = PairingCoordinator.shared.media
            media.enqueueUnconfirmed(from: store.captures.all.filter { report.captureIds.contains($0.captureId) })
            media.resume()
            startStage(uploadProgress(of: report, in: store))
        }
    }

    /// The report is saved; it goes on the next pairing (ios-164). Nothing to confirm.
    @objc private func handleDismissAfterFailure() {
        stopPolling()
        onClose?()
    }

    @objc private func handleContinueInBackground() {
        stopPolling()
        onContinueInBackground?()
    }

    override func willMove(toSuperview newSuperview: UIView?) {
        super.willMove(toSuperview: newSuperview)
        if newSuperview == nil { stopPolling() }
    }

    // MARK: - Test plan (ios-128)

    /// Called by the controller when it opens the report and whenever the runner or the connection
    /// changes, so the card is never a stale picture of the desktop.
    func applyRunner(_ runner: RunnerState, isPaired: Bool) {
        self.runner = runner
        isDesktopPaired = isPaired
        // Follows the desktop's case until the tester chooses (Android's rule); once chosen, a
        // later push does not move it.
        if !hasPickedTestCase && selectedTestCaseId == nil {
            selectedTestCaseId = runner.activeTestCaseId
        }
        if !isRunActive { dismissTestCasePicker() }
        refreshTestPlan()
    }

    /// Only a running plan, on a desktop that can hear the report, is linked.
    private var isRunActive: Bool { isDesktopPaired && runner.isRunning && runner.testPlan != nil }

    private var linkedTestPlanId: String? { isRunActive ? runner.testPlan?.id : nil }

    /// The chosen case **as the card shows it**: one the running plan lists. A choice the plan no
    /// longer lists reads "None" on the card, so it is not sent either. What the tester sees is
    /// what gets filed, the rule `bugContext` follows.
    private var linkedTestCase: RunnerState.TestCase? {
        guard isRunActive, let id = selectedTestCaseId else { return nil }
        return runner.testCases.first { $0.id == id }
    }

    private func refreshTestPlan() {
        if !isDesktopPaired {
            testPlanCard.configure(.disconnected)
        } else if let plan = runner.testPlan, isRunActive {
            testPlanCard.configure(.running(plan: plan.name, linked: linkedTestCase))
        } else {
            testPlanCard.configure(.idle)
        }
    }

    private func handleTestPlanTap() {
        switch testPlanCard.mode {
        case .disconnected: onRequestPairing?()
        case .idle: onNotice?("No test plan is actively running on Desktop")
        case .running: presentTestCasePicker()
        }
    }

    private func presentTestCasePicker() {
        guard testCasePicker == nil, isRunActive else { return }
        endEditing(true)
        let picker = TestCasePickerView(runner: runner, selectedId: linkedTestCase?.id, theme: theme)
        picker.onClose = { [weak self] in self?.dismissTestCasePicker() }
        picker.onSelect = { [weak self] id in
            guard let self = self else { return }
            self.selectedTestCaseId = id
            self.hasPickedTestCase = true
            self.dismissTestCasePicker()
            self.refreshTestPlan()
        }
        picker.frame = bounds
        picker.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(picker)
        testCasePicker = picker
    }

    private func dismissTestCasePicker() {
        testCasePicker?.removeFromSuperview()
        testCasePicker = nil
    }

    // MARK: - Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        let side: CGFloat = 16
        let top = safeAreaInsets.top

        header.frame = CGRect(x: 0, y: 0, width: bounds.width, height: top + 56)
        backButton.layout(leadingIn: bounds, x: 9, y: top + 13)
        let titleX = backButton.frame.maxX + 8
        title.frame = CGRect(x: titleX, y: top + 10, width: bounds.width - titleX - side, height: 20)
        sessionLabel.frame = CGRect(
            x: titleX, y: top + 32, width: bounds.width - titleX - side, height: 14
        )

        let barHeight = (submitButton.isHidden ? 96 : 56) + safeAreaInsets.bottom
        submitBar.frame = CGRect(
            x: 0, y: bounds.height - barHeight, width: bounds.width, height: barHeight
        )
        preview.frame = bounds
        submitButton.frame = CGRect(x: side, y: 8, width: bounds.width - side * 2, height: 40)
        let inner = bounds.width - side * 2
        progressLabel.frame = CGRect(x: side, y: 10, width: inner - 60, height: 16)
        percentLabel.frame = CGRect(x: side + inner - 60, y: 10, width: 60, height: 16)
        progressBar.frame = CGRect(x: side, y: 34, width: inner, height: 4)
        backgroundButton.frame = CGRect(x: side, y: 48, width: inner, height: 36)
        failureLabel.frame = CGRect(x: side, y: 6, width: inner, height: 36)
        let half = (inner - 8) / 2
        dismissButton.frame = CGRect(x: side, y: 46, width: half, height: 40)
        retryButton.frame = CGRect(x: side + half + 8, y: 46, width: half, height: 40)

        scroll.frame = CGRect(
            x: 0, y: header.frame.maxY, width: bounds.width,
            height: max(0, submitBar.frame.minY - header.frame.maxY)
        )

        let width = bounds.width - side * 2
        var y: CGFloat = 12
        testPlanLabel.frame = CGRect(x: side, y: y, width: width, height: 14)
        y += 18
        testPlanCard.frame = CGRect(x: side, y: y, width: width, height: BugTestPlanCard.height)
        y += BugTestPlanCard.height + 14
        severityLabel.frame = CGRect(x: side, y: y, width: width, height: 14)
        y += 18
        severityRow.frame = CGRect(x: side, y: y, width: width, height: severityRow.contentHeight)
        severityRow.layoutRows(width: width)
        y += severityRow.contentHeight + 14

        titleField.frame = CGRect(x: side, y: y, width: width, height: 40)
        y += 48
        descriptionView.frame = CGRect(x: side, y: y, width: width, height: 92)
        descriptionPlaceholder.frame = CGRect(
            x: 10, y: 10, width: width - 20, height: 72
        )
        y += 100

        attachmentsLabel.frame = CGRect(x: side, y: y, width: width - 96, height: 14)
        // On the label's own row rather than below the list: it belongs to the section heading,
        // and putting it under five attachments would place it off-screen exactly when the report
        // is fullest.
        addFromLibraryButton.frame = CGRect(x: side + width - 92, y: y - 6, width: 92, height: 26)
        y += 20
        for row in attachmentRows {
            row.frame = CGRect(x: side, y: y, width: width, height: BugAttachmentRow.height)
            y += BugAttachmentRow.height + 6
        }
        if isPendingVideoVisible {
            pendingVideoRow.frame = CGRect(x: side, y: y, width: width, height: BugAttachmentRow.height)
            y += BugAttachmentRow.height + 6
        }
        y += 8

        diagnosticsLabel.frame = CGRect(x: side, y: y, width: width, height: 14)
        y += 20

        for accordion in [actionsAccordion, networkAccordion, logsAccordion] {
            let height = accordion.height(forWidth: width)
            accordion.frame = CGRect(x: side, y: y, width: width, height: height)
            y += height + 8
        }

        content.frame = CGRect(x: 0, y: 0, width: bounds.width, height: y + 12)
        scroll.contentSize = content.frame.size
    }

    // MARK: - Test seams

    var severityForTesting: BugReport.Severity { severity }
    var titleTextForTesting: String? { titleField.text }
    var descriptionTextForTesting: String? { descriptionView.text }
    var severityChipTitlesForTesting: [String] { severityRow.titlesForTesting }
    func tapSeverityChipForTesting(title: String) { severityRow.simulateTapForTesting(title: title) }
    var isPreviewVisibleForTesting: Bool { !preview.isHidden && preview.superview != nil }
    var previewForTesting: CapturePreviewView { preview }
    var testPlanCardForTesting: BugTestPlanCard { testPlanCard }
    var testPlanHeadingForTesting: String? { testPlanLabel.text }
    var testCasePickerForTesting: TestCasePickerView? { testCasePicker }
    var linkedTestPlanIdForTesting: String? { linkedTestPlanId }
    var linkedTestCaseIdForTesting: String? { linkedTestCase?.id }
    var isSubmitEnabledForTesting: Bool { submitButton.isEnabled }
    var submitTitleForTesting: String? { submitButton.title(for: .normal) }
    var sessionTextForTesting: String? { sessionLabel.text }
    var attachmentsTextForTesting: String? { attachmentsLabel.text }
    var diagnosticsHeadingForTesting: String? { diagnosticsLabel.text }
    var attachmentRowCountForTesting: Int { attachmentRows.count }
    var attachmentRowsForTesting: [BugAttachmentRow] { attachmentRows }
    /// ios-096 — so a test can check a full set lays out in order and the form scrolls to it.
    var attachmentRowFramesForTesting: [CGRect] { attachmentRows.map(\.frame) }
    var contentHeightForTesting: CGFloat { content.frame.height }
    var headerChipForTesting: OverlayHeaderChip? { backButton }
    var accordionsForTesting: [BugDiagnosticsAccordion] {
        [actionsAccordion, networkAccordion, logsAccordion]
    }
    var isDescriptionPlaceholderVisibleForTesting: Bool { !descriptionPlaceholder.isHidden }
    func typeTitleForTesting(_ text: String) {
        titleField.text = text
        handleTitleChanged()
    }
    func typeDescriptionForTesting(_ text: String) {
        descriptionView.text = text
        refreshChrome()
    }
    func selectSeverityForTesting(_ value: BugReport.Severity) {
        severityRow.simulateTapForTesting(title: value.label)
    }
    func simulateSubmitForTesting() { handleSubmit() }
    func simulateRetryForTesting() { handleRetry() }
    func simulateDismissAfterFailureForTesting() { handleDismissAfterFailure() }
    func simulateContinueInBackgroundForTesting() { handleContinueInBackground() }
    var progressTextForTesting: String? { progressLabel.isHidden ? nil : progressLabel.text }
    var percentTextForTesting: String? { percentLabel.isHidden ? nil : percentLabel.text }
    var failureTextForTesting: String? { failureLabel.isHidden ? nil : failureLabel.text }
    var areFailureButtonsVisibleForTesting: Bool { !dismissButton.isHidden && !retryButton.isHidden }
    func simulateBackForTesting() { handleBack() }
    /// ios-078 — the control's state, and the tap, without a picker.
    var addFromLibraryTitleForTesting: String? { addFromLibraryButton.title(for: .normal) }
    var isAddFromLibraryEnabledForTesting: Bool { addFromLibraryButton.isEnabled }
    var addFromLibraryFrameForTesting: CGRect { addFromLibraryButton.frame }
    func simulateAddFromLibraryForTesting() { handleAddFromLibrary() }
}

extension BugReportView: UITextViewDelegate {

    func textViewDidChange(_ textView: UITextView) { refreshChrome() }
}

#endif
