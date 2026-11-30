#if canImport(UIKit)
import UIKit

/// A brief, non-blocking message over the overlay.
///
/// Used to confirm a screenshot and to carry FR-047's "clear, actionable message" when a capture
/// is refused. Deliberately **not** a `UIAlertController`: an alert needs a presenting view
/// controller, steals focus, and demands acknowledgement for something the tester does not need
/// to act on — and refusing to disrupt the host is the requirement itself.
///
/// Passthrough, so a message never blocks the app underneath while it fades.
final class ToastView: OverlayPassthroughView {

    let text: String
    private let blur = UIVisualEffectView(effect: UIBlurEffect(style: .dark))
    private let bubble = UIView()
    private let label = UILabel()
    /// The optional action (ios-064). A **sibling** of the bubble rather than a subview of it: the
    /// bubble stays non-interactive so a tap on the message still reaches the host app, and only
    /// this button is hittable.
    private let actionButton = UIButton(type: .custom)
    private let onAction: (() -> Void)?

    /// How long the toast stays. An actionable one gets longer — a confirmation is read, an action
    /// has to be *reached*, and an action that disappears before a thumb arrives is the ios-011
    /// shape: present in the code, absent in practice. 4 s matches Android's `LENGTH_LONG`.
    var dismissDelay: TimeInterval { onAction == nil ? 2.5 : 4 }

    init(text: String, actionTitle: String? = nil, theme: OverlayTheme, onAction: (() -> Void)? = nil) {
        self.text = text
        self.onAction = actionTitle == nil ? nil : onAction
        super.init(frame: .zero)

        // `.toast-notification { background: rgba(20,20,20,.9) }` — a fixed dark pill regardless
        // of the active theme, plus its `backdrop-filter: blur(12px)` (ios-dp-010).
        blur.layer.cornerCurve = .continuous
        blur.clipsToBounds = true
        // **It also absorbs taps on the message, and that is load bearing (ios-094).** The blur
        // is laid out to exactly the bubble's frame and is interactive by default, so a tap on the
        // message stops here instead of passing through into whatever is underneath — which, this
        // overlay being what it is, is usually a backdrop whose only job is to dismiss. Android
        // needed an explicit `detectTapGestures { }` for the same reason (`ebf595d`); iOS gets it
        // from the blur. Making this non-interactive would reopen that hole silently, which is
        // why `ToastFallThroughUIKitTests` asserts where a message tap lands.
        bubble.backgroundColor = UIColor(white: 20.0 / 255, alpha: 0.9)
        bubble.layer.shadowColor = UIColor.black.cgColor
        bubble.layer.shadowOpacity = 0.35
        bubble.layer.shadowRadius = 12
        bubble.layer.shadowOffset = CGSize(width: 0, height: 4)
        // The bubble itself is not interactive either — tapping a message should reach whatever
        // is behind it.
        bubble.isUserInteractionEnabled = false

        label.text = text
        label.textColor = .white
        label.font = .overlay(ofSize: 12, weight: .medium)
        label.numberOfLines = 0
        label.textAlignment = .center

        addSubview(blur)
        bubble.addSubview(label)
        addSubview(bubble)

        if let actionTitle = actionTitle {
            // Centred text reads as a notice; a notice with a button beside it reads as a choice,
            // so the message goes left once there is something to the right of it.
            label.textAlignment = .left
            actionButton.setTitle(actionTitle.uppercased(), for: .normal)
            actionButton.setTitleColor(theme.accent.uiColor, for: .normal)
            actionButton.titleLabel?.font = .overlay(ofSize: 12, weight: .bold)
            actionButton.addTarget(self, action: #selector(handleAction), for: .touchUpInside)
            addSubview(actionButton)
        } else {
            actionButton.isHidden = true
        }

        // `opacity 0→1` + `translateY(20px)→0`, 0.35s — the entrance the fade-only dismiss
        // animation below never had.
        alpha = 0
        transform = CGAffineTransform(translationX: 0, y: 20)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    override func didMoveToSuperview() {
        super.didMoveToSuperview()
        guard superview != nil else { return }
        UIView.animate(
            withDuration: OverlayMotion.entrance, delay: 0, options: [.curveEaseOut],
            animations: { self.alpha = 1; self.transform = .identity }
        )
    }

    /// Runs the action and takes the toast away at once — leaving it up after a tap would let a
    /// second tap fire it twice.
    @objc private func handleAction() {
        actionButton.isHidden = true
        let action = onAction
        UIView.animate(
            withDuration: OverlayMotion.feedback, animations: { self.alpha = 0 }, completion: { _ in
            self.removeFromSuperview()
        })
        action?()
    }

    /// Waits, **then** fades — not one animation with a delay on the front (ios-094).
    ///
    /// `UIView.animate(withDuration:delay:)` applies its block's values to the **model** at once
    /// and only postpones the visual interpolation. So the old version put this view at
    /// `alpha = 0` the instant it appeared and left it there for its whole life: it looked
    /// perfect, because the presentation layer faded on schedule, and it was **untouchable**,
    /// because UIKit does not hit-test a view whose model alpha is `<= 0.01`.
    ///
    /// That made ios-064's `View` and ios-080's `Report` actions visible-but-inert controls
    /// (FR-050b) from the day they shipped. Nothing failed, because every test on them reaches
    /// `handleAction()` through a seam rather than through a tap — the ios-024 shape: a chain
    /// complete in code that had never once run end to end.
    func dismiss(after delay: TimeInterval, completion: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self = self, self.superview != nil else { return }
            UIView.animate(withDuration: OverlayMotion.fade, animations: {
                self.alpha = 0
            }, completion: { _ in
                self.removeFromSuperview()
                completion()
            })
        }
    }


    override func layoutSubviews() {
        super.layoutSubviews()
        let side: CGFloat = 32
        let width = bounds.width - side * 2
        let actionWidth = actionButton.isHidden
            ? 0
            : ceil(actionButton.intrinsicContentSize.width) + 20
        let height = max(
            44,
            label.sizeThatFits(
                CGSize(width: width - 28 - actionWidth, height: .greatestFiniteMagnitude)
            ).height + 24
        )
        // Above the home indicator, below the sheet's own chrome.
        let frame = CGRect(
            x: side, y: bounds.height - safeAreaInsets.bottom - height - 24,
            width: width, height: height
        )
        // Fully-rounded, the design's 20px on its default ~40px-tall toast — derived from height
        // rather than hardcoded, so a two-line message stays a pill instead of a rounded rect.
        let radius = height / 2
        blur.frame = frame
        blur.layer.cornerRadius = radius
        bubble.frame = frame
        bubble.layer.cornerRadius = radius
        label.frame = CGRect(
            x: 14, y: 12, width: max(0, frame.width - 28 - actionWidth), height: height - 24
        )
        if !actionButton.isHidden {
            actionButton.frame = CGRect(
                x: frame.maxX - actionWidth - 6, y: frame.minY,
                width: actionWidth, height: height
            )
        }
    }

    // MARK: - Test seams

    var actionTitleForTesting: String? { actionButton.isHidden ? nil : actionButton.title(for: .normal) }
    var actionFrameForTesting: CGRect { actionButton.frame }
    var messageWidthForTesting: CGFloat { label.frame.width }
    /// ios-094 — where the message actually is, so a test can aim a tap at it.
    var bubbleFrameForTesting: CGRect { bubble.frame }
    func simulateActionTapForTesting() { handleAction() }
}

#endif
