import Foundation

/// Which live buffer a clear applies to (FR-035a).
///
/// Public because `sdk-public-api.md` v1.0.0 publishes `TestlabSDK.clearLog(tab:)` and Android's
/// `clearLog(tab)` takes the same three values — the names are part of the shared surface, not an
/// implementation detail. Declared here, beneath every layer that uses it, so `Storage/` does not
/// have to reach up into `Integration/` for the type: the same repair `SDKOwnedWindow` made for
/// capture (2026-08-10 Decision).
public enum QACaptureTab: String, CaseIterable {
    case apiTraffic
    case appLogs
    case userActions
}

/// Whether automatic capture is running or paused (FR-027).
///
/// ## What pause means here
///
/// Pause stops the SDK capturing the host's activity **by itself**. It deliberately does not:
///
/// - **disconnect.** The desktop is what resumes capture (`command`), so a pause that dropped the
///   socket could never be undone from there.
/// - **stop crash capture.** A crash is not activity the tester chose to record, and a QA SDK that
///   silently stopped reporting crashes for the rest of the session is the failure FR-038b exists
///   to prevent. What a crash report loses while paused is its *window*, honestly — the buffers
///   simply have nothing new in them.
/// - **block an explicit screenshot.** `TestlabSDK.captureScreenshot()` and the desktop's
///   `request_screenshot` are both somebody asking for one **now** (FR-040). Refusing them while
///   paused would be a control that looks available and does nothing — FR-050b's shape.
///
/// Pause is therefore about the three ephemeral kinds FR-035a names: API traffic, app logs and
/// user actions.
final class CaptureGate {

    private let lock = NSLock()
    private var paused = false

    /// Called whenever the state actually changes, so the overlay can say so. Paused capture that
    /// looked like capture would be the worst of both: a tester reading an empty list as a broken
    /// SDK (FR-050b).
    var onChange: ((Bool) -> Void)?

    var isPaused: Bool {
        lock.lock(); defer { lock.unlock() }
        return paused
    }

    /// - Returns: whether this call changed anything. Idempotent: pausing twice is one pause, and
    ///   the desktop may legitimately send `pause_capture` to a device that is already paused.
    @discardableResult
    func setPaused(_ next: Bool) -> Bool {
        lock.lock()
        guard next != paused else {
            lock.unlock()
            return false
        }
        paused = next
        lock.unlock()
        // Outside the lock: the handler is the overlay, which lays out and may read back.
        onChange?(next)
        return true
    }

    /// Test seam — and what `TestlabSDKCore.resetForTesting` calls, so a test that paused cannot leak
    /// a paused SDK into the next one.
    func resetForTesting() {
        lock.lock()
        paused = false
        lock.unlock()
        onChange = nil
    }
}
