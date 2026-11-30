#if canImport(UIKit)
import UIKit

extension OverlayInsets {
    /// Bridge from UIKit. The geometry types stay UIKit-free; only the plumbing converts.
    init(_ insets: UIEdgeInsets) {
        self.init(
            top: insets.top, left: insets.left, bottom: insets.bottom, right: insets.right
        )
    }
}

/// The overlay's icons, drawn as paths rather than loaded as SF Symbols.
///
/// `UIImage(systemName:)` exists at iOS 13, but **individual symbol names do not**: the catalogue
/// grew across releases, and a name introduced later returns `nil` on the floor. That failure is
/// silent and produces a blank button — the "visible but doing nothing" shape FR-050b exists to
/// prevent — and it would only ever show up on the oldest device, which is the one least likely
/// to be in front of whoever added the icon.
///
/// Drawing them costs a few lines and removes the version question entirely. The paths are traced
/// from the SVGs in `design/mobile-sdk-qa.html`.
enum OverlayGlyph {

    /// The brand mark: the design's `M2 12L6 4l2 4 2-2 4 4` polyline.
    ///
    /// No longer the sheet header's mark — that is `BrandMark`, the TestLab flask (ios-043).
    /// Kept because it is still the design's `.app-nav-logo`, and removing a traced glyph to
    /// re-trace it later is churn.
    case spark
    /// The FAB's mark — the design's `.fab-inner` bug: body, six legs, two antennae.
    ///
    /// The FAB carried `spark` until ios-043, which matched neither the design file nor
    /// Android's `testlab_fab_bug_24`. Those two agree path-for-path, so this is not a parity
    /// compromise between them — it is the one shape both already specify.
    case bug
    /// Close — `M2 2l10 10M12 2L2 12`.
    case close
    /// Theme toggle, sun half — shown when the dark theme is active, because it is the *action*
    /// (switch to light), not the current state.
    case sun
    /// Theme toggle, moon half.
    case moon
    /// Session History's Rename (ios-141): a pencil, Android's `Icons.Default.Edit`.
    case pencil
    /// The speed dial's Dashboard (ios-140): a house, Android's `ic_testlab_home_24`.
    case home
    /// The speed dial's Record (ios-082): a camera body and its lens, Android's `videocam`.
    case videocam
    /// The speed dial's Record while recording: a square, Android's `stop`.
    case stop
    /// Theme toggle in `system` mode (ios-133): a circle half dark, half light, Android's
    /// `AutoMode` idea. Stroked like the others, so the dark half is hatched, not filled.
    case auto
    /// The sheet's expand/collapse chevron.
    case chevronUp
    /// Sort & filter — the design's `M2 3h10M4 7h6M6 11h2` tapering rules.
    case sliders
    /// Clear — the design's bin outline.
    case trash
    /// Back, in the detail page header.
    case chevronLeft
    /// An action group that is expanded — the chevron points at the rows it is showing (ios-038).
    case chevronDown
    /// An action group that is collapsed — the chevron points at the rows it would reveal.
    case chevronRight
    /// Copy a section — the design's two overlapping rounded rectangles.
    case copy
    /// Group by user action — a bracket gathering rows.
    case group
    /// Take a screenshot.
    case camera
    /// The capture library: a photo, a frame with a sun and hills (ios-152), Android's
    /// `Icons.Default.Image`. It replaced three stacked lines, which read as a list or a menu.
    case photo
    /// Share a capture — the design's tray-with-arrow.
    case share
    /// The scanner's flashlight toggle.
    case torch
    /// Scan-success feedback.
    case tick
    /// The test-case prompt's heading mark — the design's `circle` + `M8 5v4M8 11h.01`.
    case info
    /// Read-only archive mode — the design's `ro-banner` padlock: body plus shackle.
    case lock
    /// Crash history — the design's `crashHistHeaderBtn` clock: `circle r=5` + `M8 5v3l2 2`.
    case history
    /// Paused capture. Two bars, filled by stroking them at their own width — the design has no
    /// pause icon at all, and a stroked outline reads as two thin brackets at 12 pt.
    case pause
    /// One crash in the history list. The design uses a `⚡` emoji in a danger-tinted box; an
    /// emoji would be the only glyph in the overlay not drawn from the same stroked vocabulary,
    /// and it ignores the tint every other icon takes from the theme.
    case bolt
    /// The clear-confirmation popup's warning glyph — an octagon with `M12 8v4M12 16h.01`.
    case warningOctagon
    /// Play: a triangle pointing right, on the crash video card (ios-125). Stroked like every
    /// other glyph here, so it tints and weighs the same.
    case play

    /// - Parameter size: the drawn box. The design's icons are 14–16 pt.
    func image(size: CGSize) -> UIImage? {
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { context in
            let cg = context.cgContext
            cg.setStrokeColor(UIColor.white.cgColor)
            cg.setLineWidth(lineWidth(for: size))
            cg.setLineCap(.round)
            cg.setLineJoin(.round)
            path(in: CGRect(origin: .zero, size: size)).stroke()
        }
        // Template, so every call site tints from the theme rather than baking a colour in.
        return image.withRenderingMode(.alwaysTemplate)
    }

    private func lineWidth(for size: CGSize) -> CGFloat {
        max(1.4, size.width / 9)
    }

    private func path(in rect: CGRect) -> UIBezierPath {
        let path = UIBezierPath()
        // Design SVGs use a 24×24 (or 16×16) viewBox; normalise so the traced coordinates below
        // read the same as the file they came from.
        func point(_ x: CGFloat, _ y: CGFloat, viewBox: CGFloat = 24) -> CGPoint {
            CGPoint(
                x: rect.minX + rect.width * (x / viewBox),
                y: rect.minY + rect.height * (y / viewBox)
            )
        }

        switch self {
        case .spark:
            path.move(to: point(2, 12, viewBox: 16))
            path.addLine(to: point(6, 4, viewBox: 16))
            path.addLine(to: point(8, 8, viewBox: 16))
            path.addLine(to: point(10, 6, viewBox: 16))
            path.addLine(to: point(14, 10, viewBox: 16))

        case .close:
            path.move(to: point(3, 3, viewBox: 14))
            path.addLine(to: point(11, 11, viewBox: 14))
            path.move(to: point(11, 3, viewBox: 14))
            path.addLine(to: point(3, 11, viewBox: 14))

        case .sun:
            let centre = point(12, 12)
            let radius = rect.width * (4.0 / 24)
            path.append(UIBezierPath(
                arcCenter: centre, radius: radius,
                startAngle: 0, endAngle: .pi * 2, clockwise: true
            ))
            // The eight rays, at 45° steps.
            let inner = rect.width * (7.0 / 24)
            let outer = rect.width * (10.5 / 24)
            for step in 0..<8 {
                let angle = CGFloat(step) * .pi / 4
                path.move(to: CGPoint(
                    x: centre.x + cos(angle) * inner, y: centre.y + sin(angle) * inner
                ))
                path.addLine(to: CGPoint(
                    x: centre.x + cos(angle) * outer, y: centre.y + sin(angle) * outer
                ))
            }

        case .moon:
            // An open "C" — the long way round the circle, leaving a gap on the upper right.
            //
            // Not the design's two-circle crescent (`M12 3a6.364…`): filling one circle and
            // subtracting another needs a fill rule, and this icon is stroked like every other
            // one here. Traced as two arcs it renders as a comma at 14 pt, which was measured,
            // not guessed. A 290° arc reads unmistakably as a crescent at icon size.
            let centre = point(12, 12)
            let radius = rect.width * (7.5 / 24)
            path.addArc(
                withCenter: centre, radius: radius,
                startAngle: -.pi * 0.30, endAngle: .pi * 0.30, clockwise: false
            )

        case .pencil:
            // The shaft on the diagonal, its tip at the lower left, and the eraser band.
            path.move(to: point(4, 20))
            path.addLine(to: point(5, 15.5))
            path.addLine(to: point(16, 4.5))
            path.addLine(to: point(19.5, 8))
            path.addLine(to: point(8.5, 19))
            path.close()
            path.move(to: point(13.5, 7))
            path.addLine(to: point(17, 10.5))

        case .home:
            // Roof, then the walls with a door gap: Material's outline house, stroked.
            path.move(to: point(3, 11.5))
            path.addLine(to: point(12, 4))
            path.addLine(to: point(21, 11.5))
            path.move(to: point(5.5, 10))
            path.addLine(to: point(5.5, 20))
            path.addLine(to: point(10, 20))
            path.addLine(to: point(10, 14.5))
            path.addLine(to: point(14, 14.5))
            path.addLine(to: point(14, 20))
            path.addLine(to: point(18.5, 20))
            path.addLine(to: point(18.5, 10))

        case .videocam:
            path.append(UIBezierPath(
                roundedRect: CGRect(origin: point(2, 7), size: CGSize(width: rect.width * 13 / 24, height: rect.height * 10 / 24)),
                cornerRadius: rect.width * 2 / 24
            ))
            path.move(to: point(15, 10.5))
            path.addLine(to: point(21.5, 7))
            path.addLine(to: point(21.5, 17))
            path.addLine(to: point(15, 13.5))

        case .stop:
            path.append(UIBezierPath(
                roundedRect: CGRect(origin: point(6, 6), size: CGSize(width: rect.width / 2, height: rect.height / 2)),
                cornerRadius: rect.width * 1.5 / 24
            ))

        case .auto:
            let centre = point(12, 12)
            let radius = rect.width * (8.0 / 24)
            path.append(UIBezierPath(
                arcCenter: centre, radius: radius, startAngle: 0, endAngle: .pi * 2, clockwise: true
            ))
            path.move(to: CGPoint(x: centre.x, y: centre.y - radius))
            path.addLine(to: CGPoint(x: centre.x, y: centre.y + radius))
            // The left half's hatching: chords of the circle, left of the divider.
            for offset in [-0.55, 0, 0.55] as [CGFloat] {
                let y = centre.y + offset * radius
                let half = sqrt(max(0, radius * radius - (y - centre.y) * (y - centre.y)))
                path.move(to: CGPoint(x: centre.x - half, y: y))
                path.addLine(to: CGPoint(x: centre.x, y: y))
            }

        case .chevronUp:
            path.move(to: point(6, 14))
            path.addLine(to: point(12, 8))
            path.addLine(to: point(18, 14))

        case .sliders:
            path.move(to: point(2, 3, viewBox: 14))
            path.addLine(to: point(12, 3, viewBox: 14))
            path.move(to: point(4, 7, viewBox: 14))
            path.addLine(to: point(10, 7, viewBox: 14))
            path.move(to: point(6, 11, viewBox: 14))
            path.addLine(to: point(8, 11, viewBox: 14))

        case .trash:
            // Lid, then body. The design also draws two inner tally lines; at 14 pt they merge
            // into the outline, so they are left out rather than rendered as noise.
            path.move(to: point(3, 6))
            path.addLine(to: point(21, 6))
            path.move(to: point(9, 6))
            path.addLine(to: point(9, 4))
            path.addLine(to: point(15, 4))
            path.addLine(to: point(15, 6))
            path.move(to: point(5, 6))
            path.addLine(to: point(6, 20))
            path.addLine(to: point(18, 20))
            path.addLine(to: point(19, 6))

        case .chevronLeft:
            path.move(to: point(10, 3, viewBox: 16))
            path.addLine(to: point(5, 8, viewBox: 16))
            path.addLine(to: point(10, 13, viewBox: 16))

        // Mirrors of the two above, drawn rather than rotated: a `CGAffineTransform` on the image
        // view would make the state invisible to a test reading the glyph, and these are two
        // lines each.
        case .chevronDown:
            path.move(to: point(6, 10))
            path.addLine(to: point(12, 16))
            path.addLine(to: point(18, 10))

        case .chevronRight:
            path.move(to: point(6, 3, viewBox: 16))
            path.addLine(to: point(11, 8, viewBox: 16))
            path.addLine(to: point(6, 13, viewBox: 16))

        case .copy:
            // Front sheet, then the back one peeking out — the design's
            // `rect(9,9,13,13)` over `M5 15H4a2 2 0 0 1-2-2V4…`.
            path.append(UIBezierPath(
                roundedRect: CGRect(
                    x: point(9, 9).x, y: point(9, 9).y,
                    width: rect.width * (13.0 / 24), height: rect.height * (13.0 / 24)
                ),
                cornerRadius: rect.width * (2.0 / 24)
            ))
            path.move(to: point(5, 15))
            path.addLine(to: point(2, 15))
            path.addLine(to: point(2, 2))
            path.addLine(to: point(15, 2))
            path.addLine(to: point(15, 5))

        case .group:
            // A parent rule with two indented children under it — the shape of nesting.
            path.move(to: point(3, 5))
            path.addLine(to: point(21, 5))
            path.move(to: point(7, 5))
            path.addLine(to: point(7, 19))
            path.move(to: point(7, 12))
            path.addLine(to: point(21, 12))
            path.move(to: point(7, 19))
            path.addLine(to: point(21, 19))

        case .camera:
            // Body with the lens hood on top, then the lens.
            path.move(to: point(3, 8))
            path.addLine(to: point(8, 8))
            path.addLine(to: point(10, 5))
            path.addLine(to: point(14, 5))
            path.addLine(to: point(16, 8))
            path.addLine(to: point(21, 8))
            path.addLine(to: point(21, 19))
            path.addLine(to: point(3, 19))
            path.close()
            path.append(UIBezierPath(
                arcCenter: point(12, 13), radius: rect.width * (3.5 / 24),
                startAngle: 0, endAngle: .pi * 2, clockwise: true
            ))

        case .photo:
            path.append(UIBezierPath(
                roundedRect: CGRect(origin: point(3, 4), size: CGSize(
                    width: rect.width * (18.0 / 24), height: rect.height * (16.0 / 24)
                )),
                cornerRadius: rect.width * (2.5 / 24)
            ))
            path.append(UIBezierPath(
                arcCenter: point(8.5, 9.5), radius: rect.width * (1.6 / 24),
                startAngle: 0, endAngle: .pi * 2, clockwise: true
            ))
            // The hills, inside the frame: a tall one, then a smaller one to its right.
            path.move(to: point(3.5, 17.5))
            path.addLine(to: point(9, 12.5))
            path.addLine(to: point(13, 16))
            path.addLine(to: point(16, 13))
            path.addLine(to: point(20.5, 17.5))

        case .share:
            path.move(to: point(4, 12))
            path.addLine(to: point(4, 20))
            path.addLine(to: point(20, 20))
            path.addLine(to: point(20, 12))
            path.move(to: point(8, 7))
            path.addLine(to: point(12, 3))
            path.addLine(to: point(16, 7))
            path.move(to: point(12, 3))
            path.addLine(to: point(12, 14))

        case .torch:
            // The design's bulb-and-beam.
            path.move(to: point(9, 17))
            path.addLine(to: point(10.5, 11))
            path.addLine(to: point(13.5, 11))
            path.addLine(to: point(15, 17))
            path.close()
            path.move(to: point(6, 6))
            path.addLine(to: point(18, 6))
            path.addLine(to: point(16, 11))
            path.addLine(to: point(8, 11))
            path.close()

        case .tick:
            path.move(to: point(20, 6))
            path.addLine(to: point(9, 17))
            path.addLine(to: point(4, 12))

        case .info:
            path.append(UIBezierPath(
                arcCenter: point(8, 8, viewBox: 16), radius: rect.width * (7.0 / 16),
                startAngle: 0, endAngle: .pi * 2, clockwise: true
            ))
            path.move(to: point(8, 5, viewBox: 16))
            path.addLine(to: point(8, 9, viewBox: 16))
            // The design's `h.01` dot. Drawn as a stroked point rather than a line of zero length,
            // which renders nothing at all under `.round` caps in some contexts.
            path.move(to: point(8, 11, viewBox: 16))
            path.addLine(to: point(8.01, 11, viewBox: 16))

        case .lock:
            // The design's `rect x=2 y=5 w=12 h=9 rx=2` plus the shackle `M5 5V4a3 3 0 1 1 6 0v1`.
            let body = CGRect(
                x: point(2, 5, viewBox: 16).x, y: point(2, 5, viewBox: 16).y,
                width: rect.width * (12.0 / 16), height: rect.height * (9.0 / 16)
            )
            path.append(UIBezierPath(roundedRect: body, cornerRadius: rect.width * (2.0 / 16)))
            path.move(to: point(5, 5, viewBox: 16))
            path.addLine(to: point(5, 4, viewBox: 16))
            path.addArc(
                withCenter: point(8, 4, viewBox: 16), radius: rect.width * (3.0 / 16),
                startAngle: .pi, endAngle: 0, clockwise: true
            )
            path.addLine(to: point(11, 5, viewBox: 16))

        case .history:
            path.append(UIBezierPath(
                arcCenter: point(8, 8, viewBox: 16), radius: rect.width * (5.0 / 16),
                startAngle: 0, endAngle: .pi * 2, clockwise: true
            ))
            // The hands, drawn as one stroke up-then-right, exactly as the design's path.
            path.move(to: point(8, 5, viewBox: 16))
            path.addLine(to: point(8, 8, viewBox: 16))
            path.addLine(to: point(10, 10, viewBox: 16))

        case .pause:
            path.move(to: point(6, 3, viewBox: 16))
            path.addLine(to: point(6, 13, viewBox: 16))
            path.move(to: point(10, 3, viewBox: 16))
            path.addLine(to: point(10, 13, viewBox: 16))

        case .bolt:
            path.move(to: point(9.5, 2, viewBox: 16))
            path.addLine(to: point(4, 9, viewBox: 16))
            path.addLine(to: point(8, 9, viewBox: 16))
            path.addLine(to: point(6.5, 14, viewBox: 16))
            path.addLine(to: point(12, 7, viewBox: 16))
            path.addLine(to: point(8, 7, viewBox: 16))
            path.close()

        case .play:
            path.move(to: point(8, 5))
            path.addLine(to: point(19, 12))
            path.addLine(to: point(8, 19))
            path.close()

        case .warningOctagon:
            // An eight-sided ring — corners cut at a quarter of each 24pt edge — around the
            // design's `M12 8v4M12 16h.01` exclamation mark.
            let cut: CGFloat = 6
            path.move(to: point(cut, 2))
            path.addLine(to: point(24 - cut, 2))
            path.addLine(to: point(22, cut))
            path.addLine(to: point(22, 24 - cut))
            path.addLine(to: point(24 - cut, 22))
            path.addLine(to: point(cut, 22))
            path.addLine(to: point(2, 24 - cut))
            path.addLine(to: point(2, cut))
            path.close()
            path.move(to: point(12, 8))
            path.addLine(to: point(12, 13))
            path.move(to: point(12, 16))
            path.addLine(to: point(12.01, 16))

        case .bug:
            // `rect x=8 y=6 w=8 h=14 rx=4`, then the six legs and two antennae, in the order the
            // design file lists them.
            let body = CGRect(
                x: point(8, 6).x, y: point(8, 6).y,
                width: rect.width * (8.0 / 24), height: rect.height * (14.0 / 24)
            )
            path.append(UIBezierPath(roundedRect: body, cornerRadius: rect.width * (4.0 / 24)))
            for (from, to) in [
                ((19.0, 7.0), (16.0, 9.0)),    // m19 7-3 2
                ((5.0, 7.0), (8.0, 9.0)),      // m5 7 3 2
                ((19.0, 19.0), (16.0, 17.0)),  // m19 19-3-2
                ((5.0, 19.0), (8.0, 17.0)),    // m5 19 3-2
                ((20.0, 13.0), (16.0, 13.0)),  // M20 13h-4
                ((4.0, 13.0), (8.0, 13.0)),    // M4 13h4
                ((10.0, 4.0), (11.0, 6.0)),    // m10 4 1 2
                ((14.0, 4.0), (13.0, 6.0))     // m14 4-1 2
            ] {
                path.move(to: point(CGFloat(from.0), CGFloat(from.1)))
                path.addLine(to: point(CGFloat(to.0), CGFloat(to.1)))
            }
        }
        return path
    }
}

#endif
