import Foundation

/// A semver contract version, and the negotiation rule R18 defines (FR-000c/d/e).
///
/// ## The rule
///
/// - **Same major** → connect.
/// - **Newer minor** from either side → connect; the older peer ignores fields and message types
///   it does not know (FR-000d). That is what makes the four projects independently releasable.
/// - **Major mismatch** → refuse, **naming which peer is out of date** (FR-000c, SC-020). No
///   partial connection.
///
/// Naming the out-of-date peer is the part worth getting right: "version mismatch" sends a tester
/// to the wrong team half the time, and this protocol has two independently-released ends.
struct ContractVersion: Equatable, Comparable, CustomStringConvertible {

    let major: Int
    let minor: Int
    let patch: Int

    var description: String { "\(major).\(minor).\(patch)" }

    init(major: Int, minor: Int, patch: Int) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    /// Parses `MAJOR.MINOR.PATCH`. Returns `nil` for anything else — a version that cannot be
    /// read is not treated as compatible.
    init?(_ string: String) {
        let parts = string.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        guard let major = Int(parts[0]), let minor = Int(parts[1]), let patch = Int(parts[2]),
              major >= 0, minor >= 0, patch >= 0
        else { return nil }
        self.init(major: major, minor: minor, patch: patch)
    }

    static func < (lhs: ContractVersion, rhs: ContractVersion) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }

    /// What this build speaks.
    static let current = ContractVersion(TestlabSDKVersion.deviceDesktopWS)!

    // MARK: - Negotiation

    enum Compatibility: Equatable {
        case compatible
        /// Refuse and close. `reason` is shown to a human, so it names the out-of-date side.
        case refuse(reason: String)
    }

    /// - Parameter peer: the `contract_version` the desktop reported, or `nil` when it reported
    ///   none or an unparseable one.
    static func negotiate(ours: ContractVersion = .current, peer: String?) -> Compatibility {
        guard let peer = peer, let theirs = ContractVersion(peer) else {
            // A peer that will not say what it speaks cannot be negotiated with. Refusing beats
            // guessing: the alternative is a connection that appears to work and silently
            // mis-parses.
            return .refuse(
                reason: "The desktop did not report a usable protocol version"
                    + (peer.map { " (got \"\($0)\")" } ?? "")
                    + ". This SDK speaks \(ours)."
            )
        }

        guard theirs.major == ours.major else {
            let outOfDate = theirs.major < ours.major ? "desktop" : "SDK"
            return .refuse(
                reason: "Protocol major version mismatch: this SDK speaks \(ours), the desktop "
                    + "speaks \(theirs). The \(outOfDate) is out of date. Update it to connect."
            )
        }
        return .compatible
    }
}
