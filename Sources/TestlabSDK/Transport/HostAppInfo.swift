import Foundation

/// Which app is streaming, sent in `hello` (device-desktop-ws **2.2.0**, ios-113; Android's
/// `HostAppInfo`, `8964501`).
///
/// A tester's device often has more than one app with the SDK in it. Without this the desktop
/// could say which *device* is connected but not which app or build, and a bug report had to
/// guess the build from a stack trace.
///
/// Android's rules, so both SDKs send the same shape: control characters stripped, lengths capped
/// (255 / 100 / 64 / 64), and a fallback rather than an absent field when the bundle has no value.
/// It is the host's identity, not the tester's; nothing here is personal data (FR-055).
struct HostAppInfo: Equatable {

    let appId: String
    let appName: String
    let appVersion: String
    let appBuild: String

    static let maxAppIdLength = 255
    static let maxAppNameLength = 100
    static let maxVersionLength = 64
    static let maxBuildLength = 64

    /// The running host's, read from its bundle. Cheap and fixed for a process's life.
    static let current = HostAppInfo(bundle: .main)

    init(appId: String, appName: String, appVersion: String, appBuild: String) {
        self.appId = appId
        self.appName = appName
        self.appVersion = appVersion
        self.appBuild = appBuild
    }

    /// - `app_id`: the bundle identifier, or `unknown`.
    /// - `app_name`: `CFBundleDisplayName`, then `CFBundleName`, then the id: what the home screen
    ///   shows, which is the label Android's `loadLabel` reads.
    /// - `app_version`: `CFBundleShortVersionString`, or `unknown`.
    /// - `app_build`: `CFBundleVersion`, or `0`.
    init(bundle: Bundle) {
        // Localised values win, as `object(forInfoDictionaryKey:)` would give them: the name a
        // tester sees on their home screen may be translated, and Android's `loadLabel` is too.
        var info = bundle.infoDictionary ?? [:]
        bundle.localizedInfoDictionary?.forEach { info[$0.key] = $0.value }
        self.init(bundleIdentifier: bundle.bundleIdentifier, info: info)
    }

    /// The rules above over plain values, so each fallback can be tested without a bundle.
    init(bundleIdentifier: String?, info: [String: Any]) {
        let string = { (key: String) in info[key] as? String }
        let id = HostAppInfo.sanitize(bundleIdentifier ?? "", maxLength: HostAppInfo.maxAppIdLength)
        let appId = id.isEmpty ? "unknown" : id
        let name = HostAppInfo.sanitize(
            string("CFBundleDisplayName") ?? string("CFBundleName") ?? appId,
            maxLength: HostAppInfo.maxAppNameLength
        )
        let version = HostAppInfo.sanitize(
            string("CFBundleShortVersionString") ?? "", maxLength: HostAppInfo.maxVersionLength
        )
        let build = HostAppInfo.sanitize(
            string("CFBundleVersion") ?? "", maxLength: HostAppInfo.maxBuildLength
        )
        self.init(
            appId: appId,
            appName: name.isEmpty ? appId : name,
            appVersion: version.isEmpty ? "unknown" : version,
            appBuild: build.isEmpty ? "0" : build
        )
    }

    /// A bug report's `app_build` (ios-184, Android `585ae24`'s `resolvedAppBuild`): `2.4.0 (1420)`
    /// when both are known, the build alone with no version, the version alone with no build.
    /// The bare build number said nothing a tester could match to a release.
    var bugReportBuild: String {
        let hasVersion = appVersion != "unknown"
        guard appBuild != "0" else { return appVersion }
        return hasVersion ? "\(appVersion) (\(appBuild))" : appBuild
    }

    /// Android's `sanitize`: drops control characters (below U+0020, and DEL), trims, then caps
    /// the length, so a newline in a display name cannot break a desktop's list.
    static func sanitize(_ input: String, maxLength: Int) -> String {
        let kept = input.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F }
        let cleaned = String(String.UnicodeScalarView(kept)).trimmingCharacters(in: .whitespaces)
        return String(cleaned.prefix(maxLength))
    }
}
