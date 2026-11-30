import Foundation

/// What a device looks like, for a crash report a human is going to read (ios-055).
///
/// Android puts this in every shared crash — manufacturer, model, OS, screen, RAM, locale — and
/// iOS collected **none of it**: a `CrashReport` carries `appBuild` and `osVersion` and nothing
/// else about the machine. "It only reproduces on one device" is the most common thing a tester
/// has to say about a crash, and until now the report they shared could not say which device.
///
/// A plain value with an injectable initialiser, so the formatting below is testable without a
/// device: `.current` is the only part that has to run on one.
struct DeviceInfo: Equatable {

    /// The hardware identifier — `iPhone16,2`, not "iPhone 15 Pro Max". Deliberately raw: the
    /// marketing-name table would need updating with every device Apple ships, and a stale table
    /// that says "unknown" for the newest phone is worse than an identifier a developer can look
    /// up. Android has it easy here — `Build.MANUFACTURER` and `Build.MODEL` are strings the OS
    /// hands over.
    let model: String
    let systemName: String
    let systemVersion: String
    /// Points, not pixels, with the scale beside it — the units UIKit lays out in, and the ones a
    /// screenshot in the same ticket will have been taken in.
    let screenResolution: String
    let screenScale: String
    let totalMemory: String
    let locale: String

    /// Formatted like Android's `RAM / Locale` line — GB with one decimal, because a tester
    /// comparing "6.0 GB" against "3.9 GB" cares about the class of device, not the byte count.
    static func formattedMemory(bytes: UInt64) -> String {
        let gigabytes = Double(bytes) / 1_073_741_824
        return String(format: "%.1f GB", gigabytes)
    }
}

extension DeviceInfo {

    private static let snapshotLock = NSLock()
    private static var snapshot: DeviceInfo?

    /// The device this process is running on, **read once while the SDK started** — not now.
    ///
    /// That is the whole point, not an optimisation. `TransportFrame.crashReport` is built on the
    /// transport queue: `streamPendingCrashes` runs from `WebSocketTransport.onStateChange`, which
    /// fires on `com.testlabsdk.transport`, and `UIScreen.main` / `UIDevice.current` are main-thread
    /// only. A live read here would put UIKit on a background queue at exactly the moment a crash
    /// is being reported — the one moment an SDK must not be the thing that crashes the host.
    /// Hopping to main instead is worse: the transport holds its lock across `send`, so a
    /// synchronous hop is a deadlock waiting for a main thread that may be waiting for capture.
    ///
    /// Nothing is lost by reading early. Model, screen, scale and RAM are fixed for the life of
    /// the process; the locale is the one field that can change under it, and ios-055 already
    /// records it as the field this can get wrong.
    ///
    /// `nil` off device, in a unit test, and before `start` — and all three say the same thing to
    /// the desktop, which is that nothing is claimed about the hardware (FR-000d).
    static var currentIfAvailable: DeviceInfo? {
        snapshotLock.lock()
        defer { snapshotLock.unlock() }
        return snapshot
    }

    /// Reads the device once, from `TestlabSDKCore.start` — on the main thread, where a host calls it
    /// from `didFinishLaunchingWithOptions`. A no-op where there is no UIKit to read.
    static func captureSnapshot() {
        #if canImport(UIKit)
        let read = DeviceInfo.current
        snapshotLock.lock()
        snapshot = read
        snapshotLock.unlock()
        #endif
    }

    // MARK: - Test seams

    /// Stands a known device in for the real one, so a frame test asserts the *frame* rather than
    /// whatever machine the suite happens to run on.
    static func setSnapshotForTesting(_ device: DeviceInfo?) {
        snapshotLock.lock()
        snapshot = device
        snapshotLock.unlock()
    }

    /// Cleared with the rest of the SDK, or a test that started it leaks a real device into the
    /// next one — which would show up as a frame carrying hardware no test asked for.
    static func resetSnapshotForTesting() {
        setSnapshotForTesting(nil)
    }
}

#if canImport(UIKit)
import UIKit

extension DeviceInfo {

    /// The hardware identifier, **or the simulated one plus a marker**.
    ///
    /// `uname().machine` is the device model on hardware (`iPhone16,2`) and the *host
    /// architecture* in a simulator — `arm64` on an Apple-silicon Mac. Found by printing a real
    /// shared report rather than by reading the code: a QA tester lives in simulators, and
    /// "Model: arm64" in a ticket is worse than useless, because nobody can tell whether it is the
    /// device or a bug in this SDK.
    ///
    /// `SIMULATOR_MODEL_IDENTIFIER` is what the simulator sets instead, and saying so out loud
    /// matters for the line under it too: the RAM a simulator reports is the Mac's.
    static func modelIdentifier() -> String {
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] {
            return "\(simulated) (Simulator)"
        }
        var system = utsname()
        uname(&system)
        let machine = withUnsafePointer(to: &system.machine) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) }
        }
        return machine.isEmpty ? "unknown" : machine
    }

    /// Read from the running device.
    ///
    /// **Read now, not at crash time**, and that is not a shortcut — it is what `appBuild` and
    /// `osVersion` on `CrashReport` already do: a signal handler cannot safely allocate, so those
    /// are filled in when the pending crash is promoted on the next launch. Model, screen and RAM
    /// cannot change between a crash and the launch that follows it; a locale can, and that is the
    /// one field this could in principle get wrong.
    ///
    /// The **OS version still comes from the crash record**, not from here — see `build`. If a
    /// tester updated iOS between the crash and reading it, the report says the version that
    /// crashed.
    static var current: DeviceInfo {
        let model = DeviceInfo.modelIdentifier()
        let screen = UIScreen.main.bounds.size
        return DeviceInfo(
            model: model,
            systemName: UIDevice.current.systemName,
            systemVersion: UIDevice.current.systemVersion,
            screenResolution: "\(Int(screen.width))×\(Int(screen.height)) pt",
            screenScale: "@\(Int(UIScreen.main.scale))x",
            totalMemory: DeviceInfo.formattedMemory(bytes: ProcessInfo.processInfo.physicalMemory),
            locale: Locale.current.identifier
        )
    }
}

#endif
