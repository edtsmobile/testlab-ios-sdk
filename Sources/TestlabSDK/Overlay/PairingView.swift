#if canImport(UIKit)
import UIKit

/// The pairing screen (FR-016, FR-016a): camera QR scanning with a torch toggle and clear success
/// feedback.
///
/// Layout follows `design/mobile-sdk-qa.html`'s `qr-sheet`: title, viewfinder with corner accents
/// and a scan line, torch in the corner, a success flash, then Cancel.
///
/// **The QR is the only way in** (ios-160, Decision 2026-10-19): the manual address + code fields
/// are gone. A return visit still needs no scan, because start reconnects to the last desktop.
final class PairingView: UIView {

    var onClose: (() -> Void)?
    var onPaired: ((PairingPayload) -> Void)?

    private let scroll = UIScrollView()
    private let content = UIView()
    private let title = UILabel()
    private let subtitle = UILabel()
    private let viewfinder = UIView()
    private let cornerLayer = CAShapeLayer()
    private let scanLine = CAGradientLayer()
    private let torchGlow = CAGradientLayer()
    private let torchButton = UIButton(type: .custom)
    private let unavailableLabel = UILabel()
    private let successFlash = UIView()
    private let successTick = UIImageView()
    private let errorLabel = UILabel()
    private let cancelButton = UIButton(type: .custom)
    private let deviceIdLabel = UILabel()

    private let scanner = QRScanner()
    private var theme: OverlayTheme
    private var hasPaired = false

    init(theme: OverlayTheme) {
        self.theme = theme
        super.init(frame: .zero)
        build()
        apply(theme: theme)
        startScanning()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    deinit { scanner.stop() }

    // MARK: - Building

    private func build() {
        title.text = "Scan Desktop QR Code"
        title.font = .overlay(ofSize: 17, weight: .bold)
        title.textAlignment = .center

        subtitle.text = "Align the code shown in the QA Tools desktop app inside the frame."
        subtitle.font = .overlay(ofSize: 12)
        subtitle.numberOfLines = 0
        subtitle.textAlignment = .center

        viewfinder.layer.cornerRadius = OverlayTheme.Radius.large
        viewfinder.clipsToBounds = true
        viewfinder.layer.addSublayer(cornerLayer)

        // `.qr-scan-line` — a horizontal beam sweeping the viewfinder (ios-dp-007).
        scanLine.startPoint = CGPoint(x: 0, y: 0.5)
        scanLine.endPoint = CGPoint(x: 1, y: 0.5)
        viewfinder.layer.addSublayer(scanLine)

        // `.scanner-torch-glow` — a radial glow behind the torch button, shown only while lit.
        torchGlow.type = .radial
        torchGlow.startPoint = CGPoint(x: 0.5, y: 0.5)
        torchGlow.endPoint = CGPoint(x: 1, y: 1)
        torchGlow.opacity = 0
        viewfinder.layer.addSublayer(torchGlow)

        torchButton.setImage(OverlayGlyph.torch.image(size: CGSize(width: 16, height: 16)), for: .normal)
        torchButton.accessibilityLabel = "Toggle flashlight"
        torchButton.layer.cornerRadius = 16
        torchButton.addTarget(self, action: #selector(handleTorch), for: .touchUpInside)
        torchButton.isHidden = true
        viewfinder.addSubview(torchButton)

        unavailableLabel.font = .overlay(ofSize: 12)
        unavailableLabel.numberOfLines = 0
        unavailableLabel.textAlignment = .center
        unavailableLabel.isHidden = true
        viewfinder.addSubview(unavailableLabel)

        // Success feedback is explicitly required (FR-016a): a scan that works must look like it
        // worked, or the tester keeps holding the phone up.
        successFlash.alpha = 0
        successTick.image = OverlayGlyph.tick.image(size: CGSize(width: 44, height: 44))
        successFlash.addSubview(successTick)
        viewfinder.addSubview(successFlash)

        errorLabel.font = .overlay(ofSize: 12)
        errorLabel.numberOfLines = 0
        errorLabel.isHidden = true

        cancelButton.setTitle("Cancel", for: .normal)
        cancelButton.addTarget(self, action: #selector(handleCancel), for: .touchUpInside)
        cancelButton.titleLabel?.font = .overlay(ofSize: 14, weight: .semibold)
        cancelButton.layer.cornerRadius = OverlayTheme.Radius.medium

        // FR-028: a copyable device ID, for registering this device on the desktop's allowlist.
        deviceIdLabel.font = UIFont.overlayMono(ofSize: 10, weight: .regular)
        deviceIdLabel.textAlignment = .center
        deviceIdLabel.numberOfLines = 2
        deviceIdLabel.isUserInteractionEnabled = true
        deviceIdLabel.text = "Device ID (tap to copy)\n\(TestlabSDK.deviceId)"
        deviceIdLabel.addGestureRecognizer(
            UITapGestureRecognizer(target: self, action: #selector(handleCopyDeviceId))
        )

        [title, subtitle, viewfinder, errorLabel, cancelButton, deviceIdLabel]
            .forEach(content.addSubview)
        scroll.addSubview(content)
        addSubview(scroll)
    }

    func apply(theme: OverlayTheme) {
        self.theme = theme
        backgroundColor = theme.background.uiColor
        title.textColor = theme.foreground.uiColor
        subtitle.textColor = theme.muted.uiColor
        errorLabel.textColor = theme.danger.uiColor
        deviceIdLabel.textColor = theme.muted.uiColor
        viewfinder.backgroundColor = theme.surface.uiColor
        cornerLayer.strokeColor = theme.accent.uiColor.cgColor
        cornerLayer.fillColor = UIColor.clear.cgColor
        cornerLayer.lineWidth = 3
        scanLine.colors = [
            UIColor.clear.cgColor, theme.accent.uiColor.cgColor, UIColor.clear.cgColor
        ]
        scanLine.locations = [0, 0.5, 1]
        torchGlow.colors = [
            UIColor.white.withAlphaComponent(0.6).cgColor, UIColor.white.withAlphaComponent(0).cgColor
        ]
        unavailableLabel.textColor = theme.muted.uiColor
        torchButton.backgroundColor = theme.surfaceRaised.uiColor
        torchButton.tintColor = isTorchOn ? theme.warn.uiColor : theme.muted.uiColor
        successFlash.backgroundColor = theme.success.withAlpha(0.9).uiColor
        successTick.tintColor = theme.textOnAccent.uiColor
        cancelButton.backgroundColor = theme.surfaceRaised.uiColor
        cancelButton.setTitleColor(theme.foreground.uiColor, for: .normal)
    }

    private var isTorchOn: Bool { scanner.isTorchOn }

    // MARK: - Scanning

    private func startScanning() {
        scanner.onCode = { [weak self] code in self?.handleScanned(code) }
        scanner.start { [weak self] unavailability in
            guard let self = self else { return }
            if let unavailability = unavailability {
                // Say why, and how to fix it — never a dead viewfinder (FR-050b).
                self.unavailableLabel.text = unavailability.message
                self.unavailableLabel.isHidden = false
                self.torchButton.isHidden = true
            } else {
                self.unavailableLabel.isHidden = true
                self.torchButton.isHidden = !self.scanner.hasTorch
                if let layer = self.scanner.previewLayer {
                    layer.frame = self.viewfinder.bounds
                    self.viewfinder.layer.insertSublayer(layer, at: 0)
                }
            }
            self.setNeedsLayout()
        }
    }

    private func handleScanned(_ code: String) {
        // One scan only. The camera keeps delivering the same code many times a second, and a
        // second pairing attempt mid-handshake would open a competing socket.
        guard !hasPaired else { return }

        switch PairingPayload.parse(code) {
        case .failure(let error):
            showError(error.message)
        case .success(let payload):
            hasPaired = true
            scanner.stop()
            flashSuccess { [weak self] in self?.onPaired?(payload) }
        }
    }

    private func flashSuccess(_ completion: @escaping () -> Void) {
        UIView.animate(
            withDuration: OverlayMotion.feedback, animations: { self.successFlash.alpha = 1 }
        ) { _ in
            UIView.animate(
                withDuration: OverlayMotion.fade, delay: 0.45, options: [],
                animations: { self.successFlash.alpha = 0 },
                completion: { _ in completion() }
            )
        }
    }

    private func showError(_ message: String) {
        errorLabel.text = message
        errorLabel.textColor = theme.danger.uiColor
        errorLabel.isHidden = false
        setNeedsLayout()
    }

    // MARK: - The attempt (ios-116)

    /// The code was accepted and the connection is being made. The sheet stays up until it is
    /// (Android's `6ef0500`), so the tester sees it happen rather than a sheet that vanished.
    func showConnecting() {
        errorLabel.text = "Connecting to desktop…"
        errorLabel.textColor = theme.muted.uiColor
        errorLabel.isHidden = false
        setNeedsLayout()
    }

    /// The attempt failed: say why, and let the tester scan again.
    func attemptFailed(_ message: String) {
        hasPaired = false
        showError(message)
        startScanning()
    }

    // MARK: - Actions

    @objc private func handleTorch() {
        scanner.toggleTorch()
        torchButton.tintColor = isTorchOn ? theme.warn.uiColor : theme.muted.uiColor
        UIView.animate(withDuration: OverlayMotion.control) {
            self.torchGlow.opacity = self.isTorchOn ? 1 : 0
        }
    }

    @objc private func handleCancel() {
        scanner.stop()
        onClose?()
    }

    @objc private func handleCopyDeviceId() {
        UIPasteboard.general.string = TestlabSDK.deviceId
    }

    // MARK: - Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        let side: CGFloat = 20
        let width = bounds.width - side * 2
        scroll.frame = bounds

        var y = safeAreaInsets.top + 24
        title.frame = CGRect(x: side, y: y, width: width, height: 24)
        y += 30
        subtitle.frame = CGRect(
            x: side, y: y, width: width,
            height: subtitle.sizeThatFits(CGSize(width: width, height: 200)).height
        )
        y += subtitle.frame.height + 16

        let box = min(width, 300)
        viewfinder.frame = CGRect(x: (bounds.width - box) / 2, y: y, width: box, height: box)
        scanner.previewLayer?.frame = viewfinder.bounds
        cornerLayer.frame = viewfinder.bounds
        cornerLayer.path = PairingView.cornerPath(in: viewfinder.bounds).cgPath
        torchButton.frame = CGRect(x: box - 44, y: 12, width: 32, height: 32)
        torchGlow.frame = CGRect(
            x: torchButton.frame.midX - 32, y: torchButton.frame.midY - 32, width: 64, height: 64
        )
        layoutScanLine(box: box)
        unavailableLabel.frame = viewfinder.bounds.insetBy(dx: 18, dy: 18)
        successFlash.frame = viewfinder.bounds
        successTick.frame = CGRect(x: (box - 44) / 2, y: (box - 44) / 2, width: 44, height: 44)
        y += box + 22

        if !errorLabel.isHidden {
            let height = errorLabel.sizeThatFits(CGSize(width: width, height: 200)).height
            errorLabel.frame = CGRect(x: side, y: y, width: width, height: height)
            y += height + 12
        }

        cancelButton.frame = CGRect(x: side, y: y, width: width, height: 44)
        y += 56

        deviceIdLabel.frame = CGRect(x: side, y: y, width: width, height: 30)
        y += 30 + safeAreaInsets.bottom + 24

        content.frame = CGRect(x: 0, y: 0, width: bounds.width, height: y)
        scroll.contentSize = content.frame.size
    }

    private var scanLineBoxHeight: CGFloat = 0

    /// `.qr-scan-line { animation: scanLine 2s ease-in-out infinite }` — sweeps 9%→91% of the
    /// viewfinder's height, restarting from the top each loop.
    private func layoutScanLine(box: CGFloat) {
        scanLine.bounds = CGRect(x: 0, y: 0, width: box - 12, height: 2)
        scanLine.position = CGPoint(x: box / 2, y: box * 0.09)
        guard box != scanLineBoxHeight else { return }
        scanLineBoxHeight = box
        scanLine.removeAnimation(forKey: "scan")
        let anim = CABasicAnimation(keyPath: "position.y")
        anim.fromValue = box * 0.09
        anim.toValue = box * 0.91
        anim.duration = 2
        anim.repeatCount = .infinity
        anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        scanLine.add(anim, forKey: "scan")
    }

    /// The design's four corner accents — a viewfinder frame rather than a full border, so the
    /// camera image is not boxed in.
    private static func cornerPath(in rect: CGRect) -> UIBezierPath {
        let path = UIBezierPath()
        let length: CGFloat = 28
        let inset: CGFloat = 6
        let box = rect.insetBy(dx: inset, dy: inset)

        for (corner, dx, dy) in [
            (CGPoint(x: box.minX, y: box.minY), CGFloat(1), CGFloat(1)),
            (CGPoint(x: box.maxX, y: box.minY), CGFloat(-1), CGFloat(1)),
            (CGPoint(x: box.minX, y: box.maxY), CGFloat(1), CGFloat(-1)),
            (CGPoint(x: box.maxX, y: box.maxY), CGFloat(-1), CGFloat(-1))
        ] {
            path.move(to: CGPoint(x: corner.x + dx * length, y: corner.y))
            path.addLine(to: corner)
            path.addLine(to: CGPoint(x: corner.x, y: corner.y + dy * length))
        }
        return path
    }

    // MARK: - Test seams

    func simulateScannedCodeForTesting(_ code: String) { handleScanned(code) }
    func simulateCancelForTesting() { handleCancel() }
    var errorTextForTesting: String? { errorLabel.isHidden ? nil : errorLabel.text }
    var isAcceptingCodesForTesting: Bool { !hasPaired }
    var scannerUnavailabilityForTesting: ScannerUnavailability? { scanner.unavailability }
}

#endif
