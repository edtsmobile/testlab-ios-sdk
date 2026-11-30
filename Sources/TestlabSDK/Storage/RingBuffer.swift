import Foundation

/// A fixed-capacity buffer that overwrites its oldest element when full.
///
/// This is the *bounded* half of FR-035a. Live capture on a busy host app is unbounded in
/// principle — a growing array would turn the SDK into a memory leak that eventually kills the
/// host, which is exactly the "no user-perceptible degradation" failure SC-017 forbids.
/// Overwriting the oldest entry is the deliberate trade: the SDK loses the far past rather than
/// the host losing memory.
///
/// Not thread-safe by itself. `EphemeralLogStore` owns the locking.
struct RingBuffer<Element> {

    private var storage: [Element?]
    private var writeIndex = 0

    /// Total elements written over the buffer's lifetime, including overwritten ones. Kept so
    /// callers can tell "nothing was captured" from "the window scrolled past it".
    private(set) var totalWritten = 0

    let capacity: Int

    init(capacity: Int) {
        precondition(capacity > 0, "A ring buffer with no capacity would silently discard everything.")
        self.capacity = capacity
        self.storage = Array(repeating: nil, count: capacity)
    }

    /// Number of elements currently retained — never more than `capacity`.
    var count: Int { min(totalWritten, capacity) }

    var isEmpty: Bool { count == 0 }

    /// True once the buffer has wrapped and begun overwriting.
    var hasOverflowed: Bool { totalWritten > capacity }

    mutating func append(_ element: Element) {
        storage[writeIndex] = element
        writeIndex = (writeIndex + 1) % capacity
        totalWritten += 1
    }

    /// Retained elements, oldest first.
    var elements: [Element] {
        guard totalWritten > 0 else { return [] }
        if totalWritten < capacity {
            return storage[0..<totalWritten].compactMap { $0 }
        }
        // Wrapped: the oldest element is the one about to be overwritten.
        let tail = storage[writeIndex..<capacity].compactMap { $0 }
        let head = storage[0..<writeIndex].compactMap { $0 }
        return tail + head
    }

    /// Clears the buffer. Both the SDK and the desktop may do this to live working data
    /// (FR-035a) — it must never be able to reach durable evidence.
    mutating func removeAll() {
        storage = Array(repeating: nil, count: capacity)
        writeIndex = 0
        totalWritten = 0
    }
}
