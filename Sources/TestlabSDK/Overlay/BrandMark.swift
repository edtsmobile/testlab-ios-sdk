#if canImport(UIKit)
import UIKit

/// The TestLab brand mark — the flask with green liquid and a white checkmark badge, on a rounded
/// blue gradient tile.
///
/// Traced from `design/brand/testlab-icon.svg`, which is byte-identical to the copy in the Android
/// repo. Android renders the same artwork as `testlab_icon_flask_checkmark.xml`, a hand-converted
/// VectorDrawable of that file; both SDKs therefore draw one asset rather than two lookalikes
/// that drift.
///
/// **Drawn, not shipped as a resource**, for the same reason `OverlayGlyph` is: this package
/// declares no `resources:` at all, and adding one for a single icon would give an embeddable SDK
/// a resource bundle — a `Bundle.module` that every host app then has to carry through its own
/// packaging, for artwork that is 40 lines of Core Graphics.
///
/// Unlike `OverlayGlyph` this is **not** a template image. The mark is a fixed-colour brand asset:
/// it keeps its blue tile and green liquid in both themes, exactly as Android's does, so it is
/// rendered `.alwaysOriginal` and no call site tints it.
enum BrandMark {

    /// The design's viewBox. Every coordinate below is read straight off the SVG at this scale.
    private static let viewBox: CGFloat = 256

    /// - Parameter size: the drawn box. The sheet header uses 30 × 30, matching the design's
    ///   `.sdk-logo-mark` and Android's `Modifier.size(30.dp)`.
    static func image(size: CGSize) -> UIImage? {
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { context in
            let cg = context.cgContext
            cg.scaleBy(x: size.width / viewBox, y: size.height / viewBox)
            draw(in: cg)
        }
        .withRenderingMode(.alwaysOriginal)
    }

    private static func draw(in cg: CGContext) {
        // The tile: `rx="56"` with the #2563EB → #1D4ED8 diagonal.
        cg.saveGState()
        cg.addPath(
            UIBezierPath(
                roundedRect: CGRect(x: 0, y: 0, width: viewBox, height: viewBox),
                cornerRadius: 56
            ).cgPath
        )
        cg.clip()
        fillGradient(
            in: cg, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 256, y: 256),
            colors: [rgb(0x2563EB), rgb(0x1D4ED8)]
        )
        cg.restoreGState()

        let flask = flaskPath()

        // Flask body, white.
        cg.addPath(flask.cgPath)
        cg.setFillColor(UIColor.white.cgColor)
        cg.fillPath()

        // Liquid, clipped to the flask so it stops at the glass rather than at its own rectangle.
        cg.saveGState()
        cg.addPath(flask.cgPath)
        cg.clip()
        cg.saveGState()
        cg.clip(to: CGRect(x: 40, y: 150, width: 176, height: 70))
        fillGradient(
            in: cg, from: CGPoint(x: 0, y: 150), to: CGPoint(x: 0, y: 210),
            colors: [rgb(0x34D399), rgb(0x10B981)]
        )
        cg.restoreGState()
        for (x, y, radius, alpha) in [
            (96.0, 176.0, 6.0, 0.55),
            (150.0, 190.0, 8.0, 0.45),
            (120.0, 196.0, 4.0, 0.60)
        ] {
            cg.setFillColor(UIColor.white.withAlphaComponent(CGFloat(alpha)).cgColor)
            cg.fillEllipse(
                in: CGRect(
                    x: CGFloat(x - radius), y: CGFloat(y - radius),
                    width: CGFloat(radius * 2), height: CGFloat(radius * 2)
                )
            )
        }
        cg.restoreGState()

        // Neck lip.
        cg.addPath(
            UIBezierPath(
                roundedRect: CGRect(x: 100, y: 48, width: 56, height: 16), cornerRadius: 8
            ).cgPath
        )
        cg.setFillColor(UIColor.white.cgColor)
        cg.fillPath()

        // Checkmark badge — `M104 182 L120 198 L154 162`, stroke 14, round.
        cg.setStrokeColor(UIColor.white.cgColor)
        cg.setLineWidth(14)
        cg.setLineCap(.round)
        cg.setLineJoin(.round)
        cg.move(to: CGPoint(x: 104, y: 182))
        cg.addLine(to: CGPoint(x: 120, y: 198))
        cg.addLine(to: CGPoint(x: 154, y: 162))
        cg.strokePath()
    }

    /// `M108 60 L108 112 L64 186 C58 196 65 208 77 208 L179 208 C191 208 198 196 192 186 L148 112
    /// L148 60 Z` — the body and both shoulders, used twice: filled white, then as the liquid's
    /// clip. One path, so the two can never disagree about where the glass is.
    private static func flaskPath() -> UIBezierPath {
        let path = UIBezierPath()
        path.move(to: CGPoint(x: 108, y: 60))
        path.addLine(to: CGPoint(x: 108, y: 112))
        path.addLine(to: CGPoint(x: 64, y: 186))
        path.addCurve(
            to: CGPoint(x: 77, y: 208),
            controlPoint1: CGPoint(x: 58, y: 196), controlPoint2: CGPoint(x: 65, y: 208)
        )
        path.addLine(to: CGPoint(x: 179, y: 208))
        path.addCurve(
            to: CGPoint(x: 192, y: 186),
            controlPoint1: CGPoint(x: 191, y: 208), controlPoint2: CGPoint(x: 198, y: 196)
        )
        path.addLine(to: CGPoint(x: 148, y: 112))
        path.addLine(to: CGPoint(x: 148, y: 60))
        path.close()
        return path
    }

    private static func fillGradient(
        in cg: CGContext, from start: CGPoint, to end: CGPoint, colors: [UIColor]
    ) {
        guard let gradient = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: colors.map { $0.cgColor } as CFArray,
            locations: [0, 1]
        ) else { return }
        cg.drawLinearGradient(
            gradient, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        )
    }

    private static func rgb(_ hex: UInt32) -> UIColor {
        UIColor(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}

#endif
