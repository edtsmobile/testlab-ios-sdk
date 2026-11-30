import Darwin
import Foundation

/// The file a signal handler writes, and the parser that reads it back on the next launch.
///
/// ## The constraint everything here bends to
///
/// A signal handler may call only **async-signal-safe** functions. `malloc` is not one of them,
/// and neither is anything that takes a lock — which rules out Swift string interpolation, `Data`,
/// `JSONEncoder`, `NSLog`, and reading any of the SDK's own buffers. Allocating inside a signal
/// handler is the textbook way a crash reporter becomes the crash (R13, FR-038b).
///
/// So the write path uses `write(2)`, `backtrace(3)` and `backtrace_symbols_fd(3)` — the last of
/// which exists precisely because `backtrace_symbols` allocates and cannot be used here — over a
/// file descriptor and a scratch buffer that are both **opened and allocated at install time**,
/// while allocation is still legal.
///
/// The read path has no such constraint: it runs on the next launch, in a healthy process.
///
/// ## Format
///
/// Line-oriented text, because a signal handler can emit it without formatting anything more
/// complex than an integer:
///
/// ```
/// TestlabSDK-CRASH-2
/// <signal number>
/// <epoch seconds>
/// <1 if a host handler was chained to, else 0>
/// <session UUID, or `-` if unknown>
/// ---
/// <backtrace_symbols_fd output>
/// ```
///
/// **Version 1 files are still read** (they have no session line). A pending file is written by the
/// *previous* launch, so the launch right after an SDK upgrade can legitimately find one — and
/// discarding it would lose a real crash at exactly the moment a tester is most likely to be
/// looking for it.
enum PendingCrash {

    static let fileName = "pending-crash.txt"
    /// What this build writes. `supportedMarkers` is what it reads.
    static let formatMarker = "TestlabSDK-CRASH-2"
    static let legacyMarker = "TestlabSDK-CRASH-1"
    static let separator = "---"

    /// Frames captured. Deep enough to cross a few framework boundaries and still reach the host
    /// code that actually failed; bounded because the buffer is pre-allocated.
    static let maximumFrames = 128

    /// The length of a UUID string — `8-4-4-4-12` plus four hyphens.
    static let sessionIdLength = 36

    /// Pre-renders `sessionId` for the signal handler, or clears it with `nil`.
    ///
    /// Called at install and whenever a new session starts. The ready flag is cleared **first** and
    /// set **last**, so a crash in the middle finds no id rather than half of two.
    static func setSessionIdForSignalHandler(_ sessionId: UUID?) {
        guard let buffer = qaCrashSessionId else { return }
        qaCrashSessionIdReady = 0
        guard let sessionId = sessionId else { return }
        var written = 0
        for byte in sessionId.uuidString.utf8 where written < sessionIdLength {
            buffer[written] = CChar(bitPattern: byte)
            written += 1
        }
        guard written == sessionIdLength else { return }
        qaCrashSessionIdReady = 1
    }

    // MARK: - Reading (next launch, normal context)

    struct Record {
        var signalNumber: Int32
        var crashedAt: Date
        var handledByHost: Bool
        var stackTrace: String
        /// The session the app was in **when it died** — not the one that promotes this file on the
        /// next launch, which is a different session entirely (ios-026). `nil` for a v1 file, or
        /// when the id could not be written safely.
        var sessionId: UUID?

        /// The name the crash is reported under. Signal crashes have no exception type, and
        /// inventing one would misreport them as `NSException`s.
        var exceptionType: String { PendingCrash.name(of: signalNumber) }

        var message: String {
            "Terminated by \(exceptionType) (signal \(signalNumber))"
        }
    }

    static func read(at url: URL) -> Record? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return parse(text)
    }

    static func parse(_ text: String) -> Record? {
        let parts = text.components(separatedBy: "\n\(separator)\n")
        let header = parts[0].components(separatedBy: "\n").filter { !$0.isEmpty }

        // A file truncated by the crash landing mid-write is expected, not exceptional — the
        // process was dying. Anything short of a complete header is discarded rather than
        // reported as a crash with invented fields.
        guard header.count >= 4,
              header[0] == formatMarker || header[0] == legacyMarker,
              let signalNumber = Int32(header[1]),
              let epoch = TimeInterval(header[2])
        else { return nil }

        // Absent in a v1 file, and `-` when the handler had no id it could write safely. Both mean
        // "no session", which is the honest answer — never a guess at the current one, which by
        // then belongs to the launch doing the reading.
        let sessionId = header.count >= 5 ? UUID(uuidString: header[4]) : nil

        return Record(
            signalNumber: signalNumber,
            crashedAt: Date(timeIntervalSince1970: epoch),
            handledByHost: header[3] == "1",
            stackTrace: parts.count > 1
                ? parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
                : "",
            sessionId: sessionId
        )
    }

    /// Whether an `exceptionType` is one **this** type produced — i.e. the report came through the
    /// signal path rather than from an `NSException`.
    ///
    /// Asked by the crash report screen, which has an honest caveat to show for a signal crash and
    /// not for an exception one: only the signal path takes its activity window from the
    /// pre-serialised mirror, so only that one can lag the crash. Matched against the names this
    /// file generates rather than sniffed for a "SIG" prefix — the vocabulary is ours, so checking
    /// it against itself is not a guess.
    static func isSignalName(_ name: String) -> Bool {
        if CrashCapture.handledSignals.contains(where: { name == PendingCrash.name(of: $0) }) {
            return true
        }
        // The `default:` arm below, for a signal outside the handled set.
        guard name.hasPrefix("SIG") else { return false }
        let digits = name.dropFirst(3)
        return !digits.isEmpty && digits.allSatisfy(\.isNumber)
    }

    static func name(of signalNumber: Int32) -> String {
        switch signalNumber {
        case SIGABRT: return "SIGABRT"
        case SIGBUS:  return "SIGBUS"
        case SIGFPE:  return "SIGFPE"
        case SIGILL:  return "SIGILL"
        case SIGSEGV: return "SIGSEGV"
        case SIGSYS:  return "SIGSYS"
        case SIGTRAP: return "SIGTRAP"
        default:      return "SIG\(signalNumber)"
        }
    }
}

// MARK: - Writing (signal context — async-signal-safe only)

/// Pre-opened at install. `open(2)` inside a handler would be legal, but the path string would
/// have to be built there, and building it means allocating.
var qaCrashFileDescriptor: Int32 = -1

/// Pre-allocated at install: the frame buffer `backtrace` fills, and scratch space for rendering
/// integers as decimal text.
var qaCrashFrames: UnsafeMutablePointer<UnsafeMutableRawPointer?>?
var qaCrashScratch: UnsafeMutablePointer<CChar>?

/// The current session's UUID, **pre-rendered** into 36 bytes (ios-026).
///
/// A signal handler cannot format a `UUID`: that is string interpolation, which allocates. So the
/// id is written here whenever the session changes, while allocation is still legal, and the
/// handler only ever copies bytes out.
var qaCrashSessionId: UnsafeMutablePointer<CChar>?

/// Whether `qaCrashSessionId` currently holds a complete id.
///
/// Cleared before the bytes are copied in and set after, so a crash landing **mid-copy** finds 0
/// and writes `-`. Without it a torn write would still be a syntactically valid UUID string — a
/// crash confidently attributed to a session that never existed, which is worse than a crash
/// attributed to none. `sig_atomic_t` because a handler reads it.
var qaCrashSessionIdReady: sig_atomic_t = 0

/// Writes bytes already in memory — no formatting, no allocation.
func qaWriteBytes(_ pointer: UnsafePointer<CChar>, _ count: Int) {
    guard qaCrashFileDescriptor >= 0 else { return }
    _ = write(qaCrashFileDescriptor, pointer, count)
}

/// Set once a crash has been recorded, so the same death is not written twice.
///
/// `sig_atomic_t` because it is read and written from a signal handler. It matters in practice:
/// an uncaught `NSException` is followed by `abort()`, so the exception path and the `SIGABRT`
/// handler both fire for one crash.
var qaCrashRecorded: sig_atomic_t = 0

/// Writes a `StaticString` — no allocation, because the bytes are already in the binary.
func qaWrite(_ string: StaticString) {
    guard qaCrashFileDescriptor >= 0 else { return }
    string.withUTF8Buffer { buffer in
        _ = write(qaCrashFileDescriptor, buffer.baseAddress, buffer.count)
    }
}

/// Renders a non-negative integer as decimal into the pre-allocated scratch buffer and writes it.
/// Swift's own integer-to-string would allocate.
func qaWriteInt(_ value: Int) {
    guard qaCrashFileDescriptor >= 0, let scratch = qaCrashScratch else { return }

    let capacity = 24
    var index = capacity
    var remaining = value < 0 ? 0 : value

    repeat {
        index -= 1
        scratch[index] = CChar(48 + (remaining % 10))
        remaining /= 10
    } while remaining > 0 && index > 0

    _ = write(qaCrashFileDescriptor, scratch + index, capacity - index)
}

/// The whole signal-context write, in the order it must happen.
///
/// Called from a signal handler: every call below is async-signal-safe, and nothing here reads
/// SDK state beyond the pre-allocated globals above.
func qaWritePendingCrash(signalNumber: Int32, handledByHost: Bool) {
    // The marker is a literal because `qaWrite` takes a `StaticString` — bytes already in the
    // binary, so there is nothing to allocate. Keep it in step with `PendingCrash.formatMarker`,
    // which the parser checks and `testTheWriterAndTheParserAgreeOnTheFormatMarker` pins.
    qaWrite("TestlabSDK-CRASH-2\n")
    qaWriteInt(Int(signalNumber))
    qaWrite("\n")
    // `time(2)` is async-signal-safe; `Date()` is not.
    qaWriteInt(Int(time(nil)))
    qaWrite("\n")
    qaWrite(handledByHost ? "1\n" : "0\n")
    // The session that is dying. `-` when it is unknown or half-written — see
    // `qaCrashSessionIdReady`.
    if qaCrashSessionIdReady == 1, let sessionId = qaCrashSessionId {
        qaWriteBytes(sessionId, PendingCrash.sessionIdLength)
    } else {
        qaWrite("-")
    }
    qaWrite("\n")
    qaWrite("---\n")

    if let frames = qaCrashFrames {
        let count = backtrace(frames, Int32(PendingCrash.maximumFrames))
        // The reason this function exists in libc at all: `backtrace_symbols` allocates, this
        // one writes straight to a descriptor.
        backtrace_symbols_fd(frames, count, qaCrashFileDescriptor)
    }

    // The process is about to die; make sure the bytes are on disk rather than in a buffer that
    // dies with it.
    fsync(qaCrashFileDescriptor)
}
