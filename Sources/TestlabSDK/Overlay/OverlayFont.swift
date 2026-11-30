#if canImport(UIKit)
import CoreText
import UIKit

/// The overlay's two faces: IBM Plex Sans for UI text, the design file's `--font-ui`
/// (ios-dp-012), and IBM Plex Mono for monospace content, its `--font-mono` (ios-dp-015).
///
/// **Registered at runtime, not through `UIAppFonts`.** That key lives in the *host's* `Info.plist`,
/// and an SDK that needs a host to edit its plist is one no host adds by accident (FR-000b). So the
/// files ship as a package resource and are registered for this process on first use.
///
/// **Four weights, because the design uses four:** 400/500/600/700. `.regular`, `.medium`,
/// `.semibold` and `.bold` map to them; anything else takes the nearest.
///
/// **Each falls back to the system's own** if a face can't be loaded, which is also the design's
/// fallback: `system-ui` for Sans, and "SF Mono" (`monospacedSystemFont`) for Mono.
///
/// **Which text is Mono is the design's call, class by class.** `monospacedDigitSystemFont` was
/// used for two different things: counts, the version, the session chip and the pills are
/// `--font-mono` in the design (`.summary-chip-val`, `.sdk-brand-version`, `.session-chip`,
/// `.log-method`), but the crash and record detail titles are not (`.cs-title`,
/// `.detail-page-title`), so those two are Sans.
extension UIFont {

    static func overlay(ofSize size: CGFloat, weight: UIFont.Weight = .regular) -> UIFont {
        _ = OverlayFontRegistration.once
        return UIFont(name: OverlayFontRegistration.postScriptName("IBMPlexSans", weight), size: size)
            ?? .systemFont(ofSize: size, weight: weight)
    }

    static func overlayMono(ofSize size: CGFloat, weight: UIFont.Weight = .regular) -> UIFont {
        _ = OverlayFontRegistration.once
        return UIFont(name: OverlayFontRegistration.postScriptName("IBMPlexMono", weight), size: size)
            ?? .monospacedSystemFont(ofSize: size, weight: weight)
    }
}

enum OverlayFontRegistration {

    /// Registers every bundled `.ttf` once, process-wide. A face the host already registered
    /// (say it bundles IBM Plex itself) fails with "already registered", which is fine: the name
    /// resolves either way.
    static let once: Void = {
        let urls = Bundle.module.urls(forResourcesWithExtension: "ttf", subdirectory: "Fonts") ?? []
        for url in urls {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }()

    static func postScriptName(_ family: String, _ weight: UIFont.Weight) -> String {
        switch weight.rawValue {
        case ..<UIFont.Weight.medium.rawValue: return family + "-Regular"
        case ..<UIFont.Weight.semibold.rawValue: return family + "-Medium"
        case ..<UIFont.Weight.bold.rawValue: return family + "-SemiBold"
        default: return family + "-Bold"
        }
    }
}

#endif
