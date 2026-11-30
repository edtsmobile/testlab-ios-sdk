import Foundation

#if canImport(UIKit)
import UIKit
#endif

/// A colour in the overlay's palette, stored as components rather than a `UIColor`.
///
/// UIKit-free on purpose: the token table is the part of the theme most likely to drift from
/// `design/mobile-sdk-qa.html`, and a `UIColor` cannot be compared for equality in a test that
/// runs on macOS. Components can.
struct OverlayColor: Equatable {

    let red: CGFloat
    let green: CGFloat
    let blue: CGFloat
    let alpha: CGFloat

    /// Built from the same `#RRGGBB` literals the design file uses, so a token can be checked
    /// against the design by eye rather than by arithmetic.
    init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }

    init(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    /// The design expresses translucency as `color-mix(… n%, transparent)` and
    /// `rgba(r,g,b,a)` over an already-named token. Both land here.
    func withAlpha(_ alpha: CGFloat) -> OverlayColor {
        OverlayColor(red: red, green: green, blue: blue, alpha: alpha)
    }
}

/// The overlay's palette, taken from `design/mobile-sdk-qa.html`'s design tokens.
///
/// Two themes, exactly as the design names them: **Dev Dark** (the design's default `:root`) and
/// **Clean Pro** (its light theme). FR-027e requires both, switchable by the tester.
///
/// **Switching must not touch the host app.** Every colour here is explicit, and the overlay
/// pins `overrideUserInterfaceStyle` on its *own* window only — so a tester reading dark-themed
/// captures over a light host app changes nothing the host renders.
struct OverlayTheme: Equatable {

    /// Which of the design's two themes is in use. Raw values are persisted, so renaming one is
    /// a migration, not a rename.
    enum Appearance: String, CaseIterable {
        case devDark
        case cleanPro

        var isDark: Bool { self == .devDark }

    }

    let appearance: Appearance

    let background: OverlayColor
    let surface: OverlayColor
    let surfaceRaised: OverlayColor
    let surfaceHighest: OverlayColor
    let foreground: OverlayColor
    let muted: OverlayColor
    let border: OverlayColor
    let borderHigh: OverlayColor
    let accent: OverlayColor
    let warn: OverlayColor
    let danger: OverlayColor
    let success: OverlayColor
    let info: OverlayColor
    /// Foreground for content sitting *on* the accent — the design's `--text-on`.
    let textOnAccent: OverlayColor

    /// One `--method-*` pair from the design — not derivable from the semantic tokens above.
    struct MethodPill: Equatable {
        let foreground: OverlayColor
        let background: OverlayColor
        let border: OverlayColor
    }

    /// `--method-get/post/put/del/patch`. Each theme names these as bespoke hex literals — Dark
    /// mixes a semantic token at low alpha for the background, Light gives each an unrelated named
    /// pastel — so, unlike every other token on this type, they are not derived from `accent` /
    /// `success` / `warn` / `danger` / `info` and must be pinned by hand (ios-dp-014, folded into
    /// the ios-dp-003 status-colour work it sits next to in `InspectorRows.swift`).
    let methodGet: MethodPill
    let methodPost: MethodPill
    let methodPut: MethodPill
    let methodDelete: MethodPill
    let methodPatch: MethodPill

    static let devDark = OverlayTheme(
        appearance: .devDark,
        background: OverlayColor(hex: 0x0D1117),
        surface: OverlayColor(hex: 0x161B22),
        surfaceRaised: OverlayColor(hex: 0x21262D),
        surfaceHighest: OverlayColor(hex: 0x30363D),
        foreground: OverlayColor(hex: 0xE6EDF3),
        muted: OverlayColor(hex: 0x8B949E),
        border: OverlayColor(hex: 0x30363D),
        borderHigh: OverlayColor(hex: 0x484F58),
        accent: OverlayColor(hex: 0x388BFD),
        warn: OverlayColor(hex: 0xD29922),
        danger: OverlayColor(hex: 0xF85149),
        success: OverlayColor(hex: 0x3FB950),
        info: OverlayColor(hex: 0xBC8CFF),
        textOnAccent: OverlayColor(hex: 0xE6EDF3),
        methodGet: MethodPill(
            foreground: OverlayColor(hex: 0x79C0FF),
            background: OverlayColor(hex: 0x388BFD, alpha: 0.12),
            border: OverlayColor(hex: 0x388BFD, alpha: 0.25)
        ),
        methodPost: MethodPill(
            foreground: OverlayColor(hex: 0x7EE787),
            background: OverlayColor(hex: 0x3FB950, alpha: 0.10),
            border: OverlayColor(hex: 0x3FB950, alpha: 0.25)
        ),
        methodPut: MethodPill(
            foreground: OverlayColor(hex: 0xE3B341),
            background: OverlayColor(hex: 0xD29922, alpha: 0.10),
            border: OverlayColor(hex: 0xD29922, alpha: 0.25)
        ),
        methodDelete: MethodPill(
            foreground: OverlayColor(hex: 0xFF7B72),
            background: OverlayColor(hex: 0xF85149, alpha: 0.10),
            border: OverlayColor(hex: 0xF85149, alpha: 0.25)
        ),
        methodPatch: MethodPill(
            foreground: OverlayColor(hex: 0xD2A8FF),
            background: OverlayColor(hex: 0xBC8CFF, alpha: 0.10),
            border: OverlayColor(hex: 0xBC8CFF, alpha: 0.25)
        )
    )

    static let cleanPro = OverlayTheme(
        appearance: .cleanPro,
        background: OverlayColor(hex: 0xF5F7FA),
        surface: OverlayColor(hex: 0xFFFFFF),
        surfaceRaised: OverlayColor(hex: 0xEEF2F7),
        surfaceHighest: OverlayColor(hex: 0xE2E8F0),
        foreground: OverlayColor(hex: 0x111827),
        muted: OverlayColor(hex: 0x475569),
        border: OverlayColor(hex: 0xDDE3EB),
        borderHigh: OverlayColor(hex: 0xCBD5E1),
        accent: OverlayColor(hex: 0x1D4ED8),
        warn: OverlayColor(hex: 0xB45309),
        danger: OverlayColor(hex: 0xDC2626),
        success: OverlayColor(hex: 0x16A34A),
        info: OverlayColor(hex: 0x7C3AED),
        textOnAccent: OverlayColor(hex: 0xFFFFFF),
        methodGet: MethodPill(
            foreground: OverlayColor(hex: 0x1E40AF),
            background: OverlayColor(hex: 0xEFF6FF),
            border: OverlayColor(hex: 0xBFDBFE)
        ),
        methodPost: MethodPill(
            foreground: OverlayColor(hex: 0x166534),
            background: OverlayColor(hex: 0xF0FDF4),
            border: OverlayColor(hex: 0xBBF7D0)
        ),
        methodPut: MethodPill(
            foreground: OverlayColor(hex: 0x92400E),
            background: OverlayColor(hex: 0xFFFBEB),
            border: OverlayColor(hex: 0xFDE68A)
        ),
        methodDelete: MethodPill(
            foreground: OverlayColor(hex: 0x991B1B),
            background: OverlayColor(hex: 0xFEF2F2),
            border: OverlayColor(hex: 0xFECACA)
        ),
        methodPatch: MethodPill(
            foreground: OverlayColor(hex: 0x5B21B6),
            background: OverlayColor(hex: 0xF5F3FF),
            border: OverlayColor(hex: 0xDDD6FE)
        )
    )

    static func theme(for appearance: Appearance) -> OverlayTheme {
        appearance == .devDark ? .devDark : .cleanPro
    }

    // MARK: - Geometry, also from the design tokens

    /// `--r-sm` … `--r-xl`.
    enum Radius {
        static let small: CGFloat = 4
        static let medium: CGFloat = 6
        static let large: CGFloat = 10
        static let extraLarge: CGFloat = 16
    }
}

/// The tester's chosen theme mode, remembered across launches.
///
/// Persisted because the alternative is a tester re-picking their theme every launch of a build
/// they are re-launching constantly — and because a crash-and-relaunch cycle (ios-007) is a
/// normal part of using this SDK, not an exception.
///
/// **The tester's choice beats the host's `config.themeMode`** (ios-133), as Android's saved
/// preference beats its config: the host sets where the overlay starts, the person reading it
/// decides how it looks. With no choice stored, the config decides.
enum OverlayThemeStore {

    static let defaultsKey = "com.testlabsdk.overlay.appearance"

    /// What the tester chose, or `nil` if they never have.
    ///
    /// Same key as before ios-133, when the choice was one of the two appearances. Those raw
    /// values still read, as the mode that shows them, so nobody's choice is lost by the upgrade.
    static var chosenMode: TestlabSDKThemeMode? {
        get {
            switch UserDefaults.standard.string(forKey: defaultsKey) {
            case OverlayTheme.Appearance.devDark.rawValue?: return .dark
            case OverlayTheme.Appearance.cleanPro.rawValue?: return .light
            case let raw?: return TestlabSDKThemeMode(rawValue: raw)
            case nil: return nil
            }
        }
        set { UserDefaults.standard.set(newValue?.rawValue, forKey: defaultsKey) }
    }

    /// The mode in force: the tester's, else the host's, else the default.
    static func mode(config: TestlabSDKThemeMode?) -> TestlabSDKThemeMode {
        chosenMode ?? config ?? TestlabSDKConfig.defaultThemeMode
    }

    /// Which of the design's two themes a mode shows. `system` needs to know what iOS says.
    static func appearance(for mode: TestlabSDKThemeMode, systemIsDark: Bool) -> OverlayTheme.Appearance {
        switch mode {
        case .dark: return .devDark
        case .light: return .cleanPro
        case .system: return systemIsDark ? .devDark : .cleanPro
        }
    }
}

#if canImport(UIKit)

extension OverlayColor {
    var uiColor: UIColor {
        UIColor(red: red, green: green, blue: blue, alpha: alpha)
    }
}

extension OverlayTheme {
    /// Applied to the overlay's **own** window only, never `UIApplication`'s windows — pinning it
    /// app-wide is exactly the "affects the host app's appearance" FR-027e forbids.
    var userInterfaceStyle: UIUserInterfaceStyle {
        appearance.isDark ? .dark : .light
    }
}

extension TestlabSDKThemeMode {
    /// What the overlay's own window is pinned to. `system` pins nothing, so the window follows
    /// the appearance iOS gives the app and a change reaches the overlay as a trait change.
    func windowStyle(for theme: OverlayTheme) -> UIUserInterfaceStyle {
        self == .system ? .unspecified : theme.userInterfaceStyle
    }
}

#endif
