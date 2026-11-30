import Foundation

/// How the SDK presents itself inside the host app (FR-027).
public enum TestlabSDKMode: Sendable {
    /// The embedded debug overlay renders in its own window.
    case overlay
    /// No built-in UI at all. Capture and streaming still run fully (FR-027).
    case headless
}

/// The host-facing configuration surface, per `contracts/sdk-public-api.md` v1.1.0.
///
/// Every field here is part of a published, semantically-versioned contract: adding one is a
/// minor bump, changing the meaning or type of an existing one is a major bump (FR-000c/d).
/// The overlay's appearance (FR-027e, ios-133): Android's `ThemeMode`, with its values.
///
/// - `dark`: Dev Dark, the design's default.
/// - `light`: Clean Pro.
/// - `system`: whichever of the two matches the appearance iOS gives the app, and it follows a
///   change while the overlay is up.
///
/// Only the overlay's own window is ever styled; the host app's appearance is never touched.
public enum TestlabSDKThemeMode: String, CaseIterable, Sendable {
    case system
    case light
    case dark

    /// The tester's toggle, in Android's order: system, light, dark, and round again.
    public var next: TestlabSDKThemeMode {
        switch self {
        case .system: return .light
        case .light: return .dark
        case .dark: return .system
        }
    }
}

public struct TestlabSDKConfig: Sendable {

    /// Overlay or headless (FR-027). Defaults to the overlay — the common integration.
    public var mode: TestlabSDKMode

    /// Total on-device cap for the capture library, in bytes. Default 500 MB (FR-047).
    /// Enforced in ios-012; carried here so the config surface is contract-complete now.
    public var captureLibraryLimitBytes: Int

    /// How many sessions the history keeps. Default **20** (ios-058, ios-059).
    ///
    /// A session archive is *durable* data the tester chose to keep, so at the cap archiving
    /// **refuses** rather than evicting the oldest — unlike the capture library above, which is
    /// bytes-bounded and does evict. The host owns the number because "enough for a testing
    /// afternoon" depends on the app, matching Android's `TestLab.Builder.setMaxSessionLimit`.
    ///
    /// **Not clamped, on purpose.** `0` or less means nothing is ever archived, which is what the
    /// same value does on Android — a host that passes it gets the same observable behaviour on
    /// both SDKs (Principle II), rather than iOS quietly deciding it meant `1`.
    public var maxSessions: Int

    /// Maximum duration of a single screen recording. Default 5 minutes (FR-045a).
    ///
    /// This drives nothing and MUST drive nothing: **manual** recording is still gated behind
    /// EX-001 (ios-082). The crash dashcam, which EX-001 concluded for, has its own two fields. It is present only so the config surface matches the
    /// contract. If EX-001 fails, this field is removed in a major bump — it must never
    /// become a visible-but-inert recording control (FR-050b).
    public var recordingMaxDuration: TimeInterval

    /// Direct desktop endpoint, for development and troubleshooting only.
    ///
    /// Pairing's default flow is QR scan or short code (FR-016); manual entry MUST NOT be the
    /// default presented path. `nil` means "use the normal pairing flow".
    public var manualEndpoint: URL?

    /// Whether `start` reconnects to the last paired desktop on its own (FR-026, ios-117).
    /// Default `true`, which is what every earlier version did, and Android's
    /// `TestLabConfig.autoReconnectOnLaunch` default.
    ///
    /// `false` skips only the dial at launch. The stored desktop and its credential are **kept**,
    /// so the next pairing still needs no scan, and unsent crash reports still go out on the next
    /// connection. Opting out of an automatic connection is a different thing from forgetting
    /// the desktop, which is `unpair`.
    public var autoReconnectOnLaunch: Bool

    /// The crash dashcam (ios-060, FR-041): keep the last `screenRecordingDuration` seconds of the
    /// screen so a crash can be watched back. Default `true`, as Android's `enableScreenRecording`
    /// is, and the repo owner's choice (2026-09-24). **The system asks the tester for permission
    /// at `start`**; `false` means no prompt and no video. The overlay is never in the video.
    public var enableScreenRecording: Bool

    /// How much the dashcam keeps. Default 10 s, Android's `screenRecordingDuration` default.
    /// Distinct from `recordingMaxDuration`, which is for manual recording (still gated, ios-082).
    public var screenRecordingDuration: TimeInterval

    /// How the overlay looks until the tester chooses (ios-133, Android's
    /// `TestLabConfig.themeMode`). Default `.dark`, which is what every earlier version showed.
    /// **The tester's choice wins** once they have toggled, and it persists, as on Android: the
    /// person reading the overlay decides how it looks, the host only sets where it starts.
    public var themeMode: TestlabSDKThemeMode

    public init(
        mode: TestlabSDKMode = .overlay,
        captureLibraryLimitBytes: Int = TestlabSDKConfig.defaultCaptureLibraryLimitBytes,
        maxSessions: Int = TestlabSDKConfig.defaultMaxSessions,
        recordingMaxDuration: TimeInterval = TestlabSDKConfig.defaultRecordingMaxDuration,
        manualEndpoint: URL? = nil,
        autoReconnectOnLaunch: Bool = TestlabSDKConfig.defaultAutoReconnectOnLaunch,
        enableScreenRecording: Bool = TestlabSDKConfig.defaultEnableScreenRecording,
        screenRecordingDuration: TimeInterval = TestlabSDKConfig.defaultScreenRecordingDuration,
        themeMode: TestlabSDKThemeMode = TestlabSDKConfig.defaultThemeMode
    ) {
        self.mode = mode
        self.captureLibraryLimitBytes = captureLibraryLimitBytes
        self.maxSessions = maxSessions
        self.recordingMaxDuration = recordingMaxDuration
        self.manualEndpoint = manualEndpoint
        self.autoReconnectOnLaunch = autoReconnectOnLaunch
        self.enableScreenRecording = enableScreenRecording
        self.screenRecordingDuration = screenRecordingDuration
        self.themeMode = themeMode
    }

    /// 500 MB (FR-047).
    public static let defaultCaptureLibraryLimitBytes = 500 * 1024 * 1024

    /// 20 sessions — the number ios-058 fixed, and Android's `maxSessionLimit` default.
    ///
    /// The literal lives here rather than in `SessionStore` for the reason the byte cap above
    /// does: the default is part of the published contract, and the store takes it as a parameter.
    public static let defaultMaxSessions = 20

    /// 5 minutes (FR-045a).
    public static let defaultRecordingMaxDuration: TimeInterval = 5 * 60

    /// `true`: reconnecting on launch is the FR-026 behaviour, and Android's
    /// `DEFAULT_AUTO_RECONNECT_ON_LAUNCH`.
    public static let defaultAutoReconnectOnLaunch = true

    /// `true`: Android's `DEFAULT_ENABLE_SCREEN_RECORDING` (ios-060).
    public static let defaultEnableScreenRecording = true

    /// 10 s: Android's `DEFAULT_SCREEN_RECORDING_DURATION` (ios-060).
    public static let defaultScreenRecordingDuration: TimeInterval = 10

    public static let defaultThemeMode: TestlabSDKThemeMode = .dark
}
