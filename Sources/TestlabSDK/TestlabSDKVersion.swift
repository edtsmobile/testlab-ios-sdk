import Foundation

/// The contract versions this build implements (FR-000c, R18).
///
/// These are **contract** versions, not a marketing version for the package. R18 gives each
/// contract the SDK participates in its own independent semver, and the WS handshake (ios-013)
/// exchanges them: same major → connect, newer minor → the older peer ignores what it does not
/// know, major mismatch → refuse and name which peer is out of date.
///
/// Kept here rather than inline at each use so the overlay's header, the handshake and any
/// future release check cannot disagree about what this build is. The design file shows
/// `SDK v1.4.0` in its header, but that is mock content — the real number is the contract's.
enum TestlabSDKVersion {

    /// The package's release version: the git tag a host resolves in the distribution repo
    /// (`scripts/sync-distribution.sh` tags with it). Independent of the contract versions below,
    /// which keep their own semver history (ios-187, 2026-11-23). Below 1.0.0 a minor bump may
    /// break, and SwiftPM's `from:` only follows patches.
    static let release = "0.1.0"

    /// `contracts/sdk-public-api.md`. Raising the iOS floor makes this a **major** bump
    /// (FR-050c), because it can strand a host app that cannot move.
    ///
    /// Stayed at `1.0.0` through ios-059's `1.1.0` bump by mistake, so the overlay header
    /// understated the contract. Corrected at ios-117 (`1.2.0`).
    static let publicAPI = "2.0.0"

    /// `contracts/device-desktop-ws.md`. Unused until ios-013 performs the handshake; declared
    /// here so both contract versions live in one place from the start.
    static let deviceDesktopWS = "2.3.0"
}
