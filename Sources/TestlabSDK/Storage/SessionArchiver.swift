import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// Decides *when* a session's records are written down (FR-027d).
///
/// ## Why this moment and not another
///
/// A past session can only be reopened if its records were archived while it was still running —
/// the live buffers are in-memory and go with the process. The choices were:
///
/// - **On every record.** File I/O on every capture path, which FR-029 forbids and which would
///   make the SDK the slowest thing in the host app.
/// - **On a timer.** Work at moments nothing asked for, and still an arbitrary tail lost.
/// - **When the host app leaves the foreground** — the last point iOS reliably gives an app before
///   it may be killed, and the point at which a tester has stopped generating records anyway.
///
/// The third is what this does, plus `willTerminate` for the orderly case. The honest cost is
/// stated in `SessionStore.archiveCurrent`: a session killed while in the *foreground* keeps only
/// what its last snapshot held.
final class SessionArchiver {

    static let shared = SessionArchiver()

    private let lock = NSLock()
    private var isInstalled = false
    private var observers: [NSObjectProtocol] = []

    private init() {}

    /// - Parameter store: injectable so a test can drive the real archiving path against a
    ///   temporary directory instead of the host's.
    func install(store: DeviceStore) {
        lock.lock()
        guard !isInstalled else {
            lock.unlock()
            return
        }
        isInstalled = true
        lock.unlock()

        #if canImport(UIKit)
        let centre = NotificationCenter.default
        for name in [
            UIApplication.didEnterBackgroundNotification,
            UIApplication.willTerminateNotification
        ] {
            let observer = centre.addObserver(forName: name, object: nil, queue: nil) {
                [weak store] _ in
                guard let store = store else { return }
                SessionArchiver.archive(store)
            }
            lock.lock()
            observers.append(observer)
            lock.unlock()
        }
        #endif
    }

    /// Archives the live window under the current session. Safe to call more than once — the
    /// archive is overwritten, not appended to.
    static func archive(_ store: DeviceStore) {
        // An empty session is not written at all: a list full of "0 entries" rows from launches
        // where nothing happened would bury the runs the tester actually wants.
        let window = store.live.snapshot()
        let count = window.apiLogEvents.count + window.appLogEvents.count + window.userActions.count
        guard count > 0 else { return }
        if store.sessions.archiveCurrent(window) == nil {
            // Refused because the history is full (ios-058). Said out loud rather than swallowed:
            // this runs as the app leaves the foreground, so without this the tester comes back to
            // a session that simply is not in the list and no reason given.
            onArchiveRefused?()
        }
    }

    /// Called when a session could not be archived because the history is full. Set by the
    /// overlay; `nil` in headless mode, where there is nobody to tell.
    static var onArchiveRefused: (() -> Void)?

    func uninstall() {
        lock.lock()
        isInstalled = false
        let toRemove = observers
        observers = []
        lock.unlock()
        toRemove.forEach(NotificationCenter.default.removeObserver)
    }
}
