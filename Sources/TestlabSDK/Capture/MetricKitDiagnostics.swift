#if canImport(MetricKit) && !targetEnvironment(macCatalyst) && os(iOS)
import Foundation
import MetricKit

/// The MetricKit adapter (ios-061) — deliberately thin.
///
/// Everything that decides *what a diagnostic means* is in `DiagnosticRecord`, which is a value and
/// is tested. This file only reads framework objects that cannot be constructed outside MetricKit,
/// and hands values on. **It is therefore the part that cannot be proved here**: MetricKit delivers
/// payloads on its own schedule, on a device, and effectively never on a simulator. What a test can
/// prove is that the subscriber is registered on a supporting OS and absent below it; that a real
/// hang produces a report is a device check, recorded as owed.
@available(iOS 14.0, *)
final class MetricKitDiagnostics: NSObject, MXMetricManagerSubscriber {

    /// Handed each diagnostic as a value. Set by `TestlabSDKCore` to the crash history's `record`.
    var onDiagnostic: ((DiagnosticRecord) -> Void)?

    private let appBuild: String
    private let osVersion: String

    init(appBuild: String, osVersion: String) {
        self.appBuild = appBuild
        self.osVersion = osVersion
        super.init()
    }

    func start() { MXMetricManager.shared.add(self) }
    func stop() { MXMetricManager.shared.remove(self) }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for payload in payloads {
            for hang in payload.hangDiagnostics ?? [] {
                onDiagnostic?(record(from: hang, at: payload.timeStampEnd))
            }
            for crash in payload.crashDiagnostics ?? [] {
                onDiagnostic?(record(from: crash, at: payload.timeStampEnd))
            }
        }
    }

    /// `MXMetricPayload` is not a diagnostic — metrics are not this SDK's business, and taking them
    /// would put the host's performance telemetry through a QA tool that never asked for it.
    func didReceive(_ payloads: [MXMetricPayload]) {}

    // MARK: - Framework objects → values

    private func record(from hang: MXHangDiagnostic, at time: Date) -> DiagnosticRecord {
        DiagnosticRecord(
            kind: .hang,
            hangDurationSeconds: hang.hangDuration.converted(to: .seconds).value,
            terminationReason: nil,
            callStack: MetricKitDiagnostics.text(of: hang.callStackTree),
            // The payload's own metadata, not this process's: the diagnostic describes an earlier
            // run, and reporting the build running *now* would misattribute it after an update.
            appBuild: hang.metaData.applicationBuildVersion,
            osVersion: hang.metaData.osVersion,
            occurredAt: time
        )
    }

    private func record(from crash: MXCrashDiagnostic, at time: Date) -> DiagnosticRecord {
        DiagnosticRecord(
            kind: .crash,
            hangDurationSeconds: nil,
            terminationReason: crash.terminationReason,
            callStack: MetricKitDiagnostics.text(of: crash.callStackTree),
            appBuild: crash.metaData.applicationBuildVersion,
            osVersion: crash.metaData.osVersion,
            occurredAt: time
        )
    }

    /// MetricKit hands over a call-stack tree as JSON, not as text. Kept as the JSON it is rather
    /// than half-parsed into something that looks like a symbolicated trace and is not.
    static func text(of tree: MXCallStackTree) -> String {
        String(data: tree.jsonRepresentation(), encoding: .utf8) ?? ""
    }
}

#endif
