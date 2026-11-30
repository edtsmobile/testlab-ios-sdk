import Foundation

/// What the OS reported about a failure this SDK could not observe from inside the process
/// (ios-061).
///
/// `CrashCapture` sees two things: an uncaught `NSException`, and a fatal signal. Both happen
/// **in** the process, with the SDK's handler installed. A whole class of failure is invisible to
/// it:
///
/// - a **hang** — the app is alive and unresponsive, so there is no exception and no signal;
/// - a crash the in-process handler could not catch — killed by the watchdog, jetsam, or a failure
///   before `start()` ever ran.
///
/// Android reads `ApplicationExitInfo` for exactly this (`QaProcessExitMonitor`). iOS's analogue is
/// **MetricKit**, which delivers `MXHangDiagnostic` and `MXCrashDiagnostic` on a *later* launch —
/// the same shape as the pending-crash path, which also reports what happened last time.
///
/// **This type is the testable half.** MetricKit's diagnostics cannot be constructed outside the
/// framework, so the adapter that reads them is thin by design and everything that decides *what a
/// diagnostic becomes* lives here, as a function of a value.
struct DiagnosticRecord: Equatable {

    enum Kind: String, Equatable {
        case hang
        case crash
    }

    let kind: Kind
    /// How long the app was unresponsive, for a hang. `nil` for a crash.
    let hangDurationSeconds: Double?
    /// The OS's own words for why the process ended, for a crash.
    let terminationReason: String?
    let callStack: String
    let appBuild: String
    let osVersion: String
    let occurredAt: Date

    /// Named so nobody reads a hang as a crash. `exception_type` is already a free-form string on
    /// the wire (`NSInvalidArgumentException`, `SIGSEGV`), so a new value is additive under
    /// FR-000d and needs no contract change — a desktop that does not know "Hang" shows the string.
    var exceptionType: String {
        switch kind {
        case .hang:  return "Hang"
        case .crash: return "Crash (reported by the OS)"
        }
    }

    /// What the tester reads first. A duration is the whole story for a hang, so it leads.
    var message: String {
        switch kind {
        case .hang:
            guard let seconds = hangDurationSeconds else {
                return "The app was unresponsive. Duration not reported."
            }
            return String(format: "The app was unresponsive for %.1f s.", seconds)
        case .crash:
            guard let reason = terminationReason, !reason.isEmpty else {
                return "The app was terminated. The OS reported no reason."
            }
            return reason
        }
    }

    /// The log window is **empty on purpose.**
    ///
    /// A MetricKit diagnostic arrives on a later launch, describing a run whose buffers are gone —
    /// the crash-window mirror belongs to the signal path and is truncated at startup. Attaching
    /// *this* run's activity would be worse than attaching none: it would read as the traffic
    /// around the hang and be the traffic around something else entirely.
    func crashReport(deviceId: String, sessionId: UUID? = nil) -> CrashReport {
        CrashReport(
            deviceId: deviceId,
            sessionId: sessionId,
            exceptionType: exceptionType,
            message: message,
            stackTrace: callStack.isEmpty ? "No call stack was reported." : callStack,
            appBuild: appBuild,
            osVersion: osVersion,
            crashedAt: occurredAt,
            logWindow: LogWindow(apiLogEvents: [], appLogEvents: [], userActions: []),
            // The OS reported this after the fact; nothing was chained, because there was nothing
            // for this SDK to chain to at the time.
            handledByHost: false
        )
    }
}
