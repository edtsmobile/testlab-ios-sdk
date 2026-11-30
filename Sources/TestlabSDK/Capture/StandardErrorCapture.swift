import Foundation

/// Captures `NSLog` and `print` by intercepting `stderr` (R12).
///
/// With the log facade, this is the **primary** app-log path and it works at **iOS 13**. That
/// ordering is the whole point of Delta D1: `OSLogStore` is the obvious way to read a host's
/// logs and does not exist before iOS 15, so making it the mechanism would have silently
/// violated FR-050a on every iOS 13/14 device — the quiet degradation FR-050b forbids.
///
/// **The host's own output must survive.** Everything read is written straight back to the real
/// `stderr`, so Xcode's console, `os_log` redirection, and any log-collection tooling the host
/// uses keep working. A QA SDK that swallowed the developer's `print` statements would be
/// uninstalled the same day.
final class StandardErrorCapture {

    static let shared = StandardErrorCapture()

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "testlabsdk.stderr-capture", qos: .utility)

    /// A dup of the real `stderr`, kept so captured output can be forwarded and the original
    /// restored on `stop`.
    private var originalStderr: Int32 = -1
    private var pipe: Pipe?
    private var source: DispatchSourceRead?
    private var buffer = Data()
    private var isRunning = false

    private init() {}

    // MARK: - Lifecycle

    /// Idempotent — redirecting `stderr` twice would leak the first pipe and lose its output.
    func start() {
        lock.lock()
        defer { lock.unlock() }
        guard !isRunning else { return }

        let pipe = Pipe()
        self.pipe = pipe
        // A write already headed into this pipe when `stop()` releases it lands with no reader.
        // By default that raises SIGPIPE and kills the process; with this flag it fails as EPIPE
        // (ios-121). The flag lives on the open file, so the `dup2` onto `stderr` below shares it.
        // Only this pipe is affected: the host's own sockets and pipes keep their behaviour.
        _ = fcntl(pipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)

        // Keep a handle on the real stderr before replacing it.
        originalStderr = dup(STDERR_FILENO)
        guard originalStderr >= 0 else { self.pipe = nil; return }

        // Point stderr at the pipe's write end.
        guard dup2(pipe.fileHandleForWriting.fileDescriptor, STDERR_FILENO) >= 0 else {
            close(originalStderr)
            originalStderr = -1
            self.pipe = nil
            return
        }

        let readFD = pipe.fileHandleForReading.fileDescriptor
        let source = DispatchSource.makeReadSource(fileDescriptor: readFD, queue: queue)
        // `pipe` captured strongly on purpose: it owns `readFD`, and a handler already running
        // when `stop()` releases the pipe would otherwise read from a descriptor number that has
        // since been reissued to something else. Released when `stop()` drops the source.
        source.setEventHandler { [weak self, pipe] in
            _ = pipe
            self?.drain(readFD)
        }
        source.resume()
        self.source = source

        isRunning = true
    }

    func stop() {
        lock.lock()
        defer { lock.unlock() }
        guard isRunning else { return }

        source?.cancel()
        source = nil

        // Put the real stderr back before tearing the pipe down, so nothing logged during
        // teardown disappears.
        if originalStderr >= 0 {
            dup2(originalStderr, STDERR_FILENO)
            close(originalStderr)
            originalStderr = -1
        }

        pipe = nil
        buffer = Data()
        isRunning = false
    }

    var isCapturing: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isRunning
    }

    // MARK: - Reading

    /// Runs on `queue`, never the host's main thread (FR-029).
    ///
    /// `buffer` and `originalStderr` are touched under `lock` because **`stop()` can run
    /// concurrently with a drain already in flight**: `source.cancel()` does not wait for the
    /// handler to finish, so a queued drain outlives the `stop` that cancelled it. Without the
    /// lock this mutates a `Data` while another thread reassigns it, and writes to a descriptor
    /// `stop` has already closed — an SDK crashing the host it is meant to observe.
    private func drain(_ fileDescriptor: Int32) {
        var chunk = [UInt8](repeating: 0, count: 4096)
        let count = read(fileDescriptor, &chunk, chunk.count)
        guard count > 0 else { return }

        let data = Data(chunk[0..<count])

        lock.lock()
        // `stop()` won the race. The pipe is torn down and `originalStderr` is closed; forwarding
        // now would write to whatever descriptor number has since been handed out.
        guard isRunning else {
            lock.unlock()
            return
        }

        // Forward verbatim, first and unconditionally. A raw `write` to the dup'd descriptor —
        // not `FileHandle.standardError` — because that now points at the pipe and would loop.
        if originalStderr >= 0 {
            data.withUnsafeBytes { raw in
                _ = write(originalStderr, raw.baseAddress, raw.count)
            }
        }

        buffer.append(data)
        let lines = takeCompleteLines()
        lock.unlock()

        // Emitted outside the lock: `emit` reaches the store, and holding a capture path's own
        // lock across a write into another subsystem is how lock-ordering bugs get built.
        for line in lines { emit(line) }
    }

    /// A read can land mid-line, so only whole lines are returned; the remainder waits for the
    /// next chunk. Emitting partial lines would split one `NSLog` across two log entries.
    ///
    /// Caller must hold `lock`.
    private func takeCompleteLines() -> [String] {
        let newline = UInt8(ascii: "\n")
        var lines: [String] = []

        while let index = buffer.firstIndex(of: newline) {
            let lineData = Data(buffer[buffer.startIndex..<index])
            // Re-wrapped in a fresh `Data` so the remainder is zero-based. A `Data` slice keeps
            // its parent's indices, and a re-sliced-then-appended buffer is a well-known way to
            // end up indexing outside your own bytes.
            buffer = Data(buffer[buffer.index(after: index)...])

            guard let raw = String(data: lineData, encoding: .utf8) else { continue }
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }

            lines.append(line)
        }
        return lines
    }

    private func emit(_ line: String) {
        guard let ingress = TestlabSDKCore.shared.captureIngress else { return }
        // Remembered before it is recorded, so the `OSLogStore` reader can recognise its own echo
        // of this line rather than filing it a second time (ios-021).
        PlatformLogEcho.shared.record(line)

        ingress.record(AppLogEvent(
            actionId: TestlabSDKCore.shared.currentActionId,
            deviceId: TestlabSDKCore.shared.deviceId,
            // `stderr` carries no severity: `NSLog` and `print` have no level to read. Inferring
            // one from the text would be invention, and a wrong level is worse than a neutral
            // one because it drives the level filter (FR-037a).
            level: .info,
            tag: StandardErrorCapture.platformTag,
            message: StandardErrorCapture.strippingNSLogPrefix(from: line),
            source: .platform
        ))
    }

    /// Tag applied to platform-logger lines. Fixed, because `stderr` gives no subsystem to read.
    static let platformTag = "stderr"

    /// Strips `NSLog`'s `2026-08-13 14:29:39.190354+0700 App[123:456] ` preamble.
    ///
    /// The timestamp duplicates `logged_at` and the pid/tid noise crowds out the message in a
    /// narrow overlay list. `print` output has no preamble and is returned untouched.
    ///
    /// **The UTC offset is not optional in practice** — it is in every line this platform actually
    /// emits, and a pattern without it matched nothing at all (ios-027). It is written as optional
    /// here anyway, because a fixture, a redirected log, or another platform may not carry one, and
    /// the cost of allowing it is nothing.
    ///
    /// Safe for parity: R12 scopes the conformance guarantee to **facade-written** logs, so
    /// platform-line formatting is free to differ from Android's.
    static func strippingNSLogPrefix(from line: String) -> String {
        let pattern =
            #"^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}\.\d{3,}(?:[+-]\d{4})? \S+\[\d+:[0-9a-fx]+\]\s*"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
        else { return line }

        let range = NSRange(line.startIndex..., in: line)
        guard let match = regex.firstMatch(in: line, options: [], range: range),
              let matched = Range(match.range, in: line) else { return line }

        return String(line[matched.upperBound...])
    }
}
