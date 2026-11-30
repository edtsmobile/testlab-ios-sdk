import Foundation

/// The rolling backlog held while the desktop is unreachable (FR-026).
///
/// ## Bounded, and rolling in that order
///
/// A tester's device can be disconnected for a long time — a laptop sleeps, the Wi-Fi changes,
/// the desktop app is restarted. An unbounded queue would grow until the **host app** was
/// killed for memory, which is the SDK damaging the app it exists to observe.
///
/// So it drops the **oldest** frame when full, exactly like the live ring buffers upstream
/// (FR-035a). Dropping newest would be cheaper and is wrong: on reconnect the desktop would show
/// a stale window ending before the interesting part, and the tester is nearly always chasing
/// what just happened.
///
/// Deliberately a queue of already-encoded JSON, not of entities: encoding at enqueue time means
/// a frame that cannot be serialised is discovered while there is still context to log it, and
/// the flush path stays trivial.
struct TransportBacklog {

    /// Frames retained while disconnected.
    ///
    /// 2 000 — the same order as one live ring buffer, so a disconnect holds roughly what the
    /// device would have kept anyway. Wire-visible only in that a different value changes what a
    /// desktop receives after a long drop; worth confirming against Android before ios-018.
    static let defaultCapacity = 2_000

    private(set) var frames: [String] = []
    private(set) var droppedCount = 0
    let capacity: Int

    init(capacity: Int = TransportBacklog.defaultCapacity) {
        self.capacity = max(1, capacity)
    }

    var count: Int { frames.count }
    var isEmpty: Bool { frames.isEmpty }
    /// True once the backlog has wrapped, so the desktop can be told its window has a hole
    /// rather than being left to infer a quiet period that never happened.
    var hasOverflowed: Bool { droppedCount > 0 }

    mutating func append(_ frame: String) {
        frames.append(frame)
        while frames.count > capacity {
            frames.removeFirst()
            droppedCount += 1
        }
    }

    /// Takes everything, in the order it was recorded. Order matters beyond tidiness: the
    /// contract emits a `user_action` **before** the records it causes, and a flush that
    /// reordered them would make the desktop attribute records to the wrong group.
    mutating func drain() -> [String] {
        let drained = frames
        frames = []
        return drained
    }

    mutating func removeAll() {
        frames = []
        droppedCount = 0
    }
}

/// How long to wait before the next reconnect attempt (FR-026: "reconnect to a previously
/// trusted desktop automatically where possible").
///
/// Exponential with a ceiling and jitter. The ceiling matters because a device left on a desk
/// overnight must not be retrying every 30 ms by morning; the jitter matters because a lab full
/// of devices reconnecting to one desktop would otherwise arrive in lockstep every time it
/// restarts.
///
/// The ceiling is 15 s, as on Android (`5bfadf4`). After `WebSocketTransport.maxAutomaticRetries`
/// the transport stops (ios-176); the network returning or the app coming to the foreground dials
/// again (`RedialTriggers`).
struct ReconnectPolicy {

    let initialDelay: TimeInterval
    let maximumDelay: TimeInterval
    let multiplier: Double
    /// Fraction of the delay to randomise by, 0…1.
    let jitter: Double

    init(
        initialDelay: TimeInterval = 0.5,
        maximumDelay: TimeInterval = 15,
        multiplier: Double = 2,
        jitter: Double = 0.2
    ) {
        self.initialDelay = initialDelay
        self.maximumDelay = maximumDelay
        self.multiplier = multiplier
        self.jitter = jitter
    }

    /// - Parameter attempt: 0 for the first retry after a drop.
    /// - Returns: the delay before that attempt, jitter excluded — see `jittered(for:)`.
    func delay(forAttempt attempt: Int) -> TimeInterval {
        guard attempt > 0 else { return initialDelay }
        let raw = initialDelay * pow(multiplier, Double(attempt))
        return min(raw, maximumDelay)
    }

    /// The delay actually used, spread by `jitter` so devices do not synchronise.
    func jittered(for attempt: Int, random: (ClosedRange<Double>) -> Double = { Double.random(in: $0) }) -> TimeInterval {
        let base = delay(forAttempt: attempt)
        guard jitter > 0 else { return base }
        let spread = base * jitter
        return max(0, base + random(-spread...spread))
    }
}
