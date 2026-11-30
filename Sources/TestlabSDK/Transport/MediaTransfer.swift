import Foundation
import CryptoKit

/// What a transfer needs from the transport, so the send loop can be driven without a socket.
///
/// A protocol rather than the concrete coordinator because resumption is only testable if a test
/// can decide exactly when the connection goes away — with a real socket the interruption lands
/// wherever timing puts it, and a test that sometimes interrupts a completed transfer proves
/// nothing.
protocol MediaTransferPeer: AnyObject {
    var isPaired: Bool { get }
    /// - Parameter completion: whether the chunk reached the socket. A chunk is only counted as
    ///   sent when this says so (ios-130).
    func sendMediaChunk(_ control: [String: Any], payload: Data, completion: @escaping (Bool) -> Void)
}

/// Sends a bug-attached capture's bytes to the paired desktop, chunked and resumable
/// (FR-044, FR-044a, research R16).
///
/// ## The three rules this type exists to keep
///
/// - **The desktop is the only upload target.** There is no code path here that talks to a
///   backend, and there must never be one (FR-044a). The device may not even have internet.
/// - **Nothing leaves automatically.** A capture is queued only by an explicit attach (FR-048);
///   `enqueue` is not called from any capture path.
/// - **Metadata is independent of bytes.** The capture's record — including its `pending` upload
///   state — is already durable and already synced; this moves only the binary, so a Bug is never
///   blocked on a large file (FR-044b).
final class MediaTransfer {

    /// The contract's example chunk size, and a **cross-SDK value**: the desktop reassembles by
    /// offset, so a different constant on Android is not a platform difference. Confirm before
    /// ios-018, alongside the heartbeat interval and the backlog cap.
    static let chunkSize = 65_536

    private let lock = NSLock()
    /// Captures waiting to go, oldest first. Attaching while unpaired is normal — the tester is
    /// in a lab with no desktop in reach — so this is a queue, not an error (FR-044a).
    private var pending: [UUID] = []
    /// How far each capture has been handed to the socket, so an interrupted transfer resumes
    /// rather than restarts (R16).
    private var offsets: [UUID: Int] = [:]
    private var inFlight: UUID?
    /// The desktop's latest `media_chunk_ack` per capture: the bytes it holds, and when it said so
    /// (ios-168). **Authoritative over `offsets`**, which only says what the socket took: a resume
    /// starts from what the desktop has, and a transfer is done only when it has all of it.
    private var acks: [UUID: (offset: Int, at: Date)] = [:]
    /// Whole passes over a capture this connection, so a desktop that keeps refusing the object
    /// cannot keep this device sending it for ever. The next pairing starts again.
    private var passes: [UUID: Int] = [:]

    private unowned let peer: MediaTransferPeer
    /// Serial and off the main thread. A transfer reads a whole capture off disk and pushes it out
    /// in chunks; doing that on the thread that called `attach` — the main thread, from the
    /// overlay — would block the host app's UI on a multi-megabyte file (FR-029's spirit).
    private let sendQueue: DispatchQueue

    init(peer: MediaTransferPeer, queue: DispatchQueue = DispatchQueue(label: "com.testlabsdk.media", qos: .utility)) {
        self.peer = peer
        self.sendQueue = queue
    }

    /// Queues an attached capture. Safe to call when unpaired, disconnected, or already queued.
    func enqueue(_ captureId: UUID) {
        lock.lock()
        if !pending.contains(captureId) { pending.append(captureId) }
        lock.unlock()
        pump()
    }

    /// Queues every attached capture the desktop has not confirmed (ios-168). Called on pairing, so
    /// a transfer from an earlier launch, whose queue was only in memory, goes again, as Android's
    /// `uploadAllPending` does. Resent from the start: the desktop overwrites the same offsets.
    func enqueueUnconfirmed(from captures: [ScreenCapture]) {
        lock.lock()
        passes = [:]
        for capture in captures where capture.bugId != nil && capture.uploadState == .pending {
            if !pending.contains(capture.captureId), inFlight != capture.captureId {
                pending.append(capture.captureId)
            }
        }
        lock.unlock()
    }

    /// A `media_chunk_ack` (ios-168). At or past the size, the desktop holds the whole object,
    /// checksum verified (it acks 0 after a failed checksum), so the capture is `stored`.
    func recordAck(captureId: UUID, offset: Int, totalSize: Int) {
        lock.lock()
        acks[captureId] = (offset, Date())
        lock.unlock()
        if totalSize > 0, offset >= totalSize {
            TestlabSDKCore.shared.deviceStore?.captures.markStored(captureId: captureId)
        }
    }

    /// Called when the transport reaches `.paired`. Anything queued goes now.
    func resume() {
        lock.lock()
        // A capture interrupted mid-flight goes back to the front of the queue: it is the one the
        // tester is waiting on, and its offset is already recorded.
        if let interrupted = inFlight {
            inFlight = nil
            if !pending.contains(interrupted) { pending.insert(interrupted, at: 0) }
        }
        lock.unlock()
        pump()
    }

    /// The bytes the desktop has acked for a capture (ios-179's progress), 0 before any ack.
    func ackedBytes(captureId: UUID) -> Int {
        lock.lock(); defer { lock.unlock() }
        return acks[captureId]?.offset ?? 0
    }

    /// What is waiting, for the library to show "pending upload" honestly.
    var queuedCount: Int {
        lock.lock(); defer { lock.unlock() }
        return pending.count + (inFlight == nil ? 0 : 1)
    }

    // MARK: - Sending

    private func pump() {
        lock.lock()
        guard inFlight == nil, !pending.isEmpty else {
            lock.unlock()
            return
        }
        // Only while paired. Not queued into the transport's frame backlog: that is bounded at
        // 2 000 frames and holds *records* — a single 2 MB capture is 32 chunks that would evict
        // a session's worth of log frames to send bytes nobody is waiting on yet.
        guard peer.isPaired else {
            lock.unlock()
            return
        }
        let captureId = pending.removeFirst()
        inFlight = captureId
        let startOffset = offsets[captureId] ?? 0
        lock.unlock()

        sendQueue.async { [weak self] in self?.send(captureId, from: startOffset) }
    }

    private func send(_ captureId: UUID, from startOffset: Int) {
        guard let store = TestlabSDKCore.shared.deviceStore,
              let capture = store.captures.all.first(where: { $0.captureId == captureId }),
              let bugId = capture.bugId,
              let data = store.captures.files.data(for: captureId)
        else {
            // The capture, its bug link or its bytes are gone — deleted by the tester between
            // attaching and sending. Dropped rather than retried forever against nothing.
            finish(captureId)
            return
        }

        // Over the **whole object**, once. The desktop marks a capture complete only after this
        // verifies, which is what stops a truncated transfer presenting as a complete file.
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let runStartedAt = Date()
        // From what the desktop holds when it has said, else from what the socket took. On a chunk
        // boundary, so a resend repeats whole chunks the desktop can file.
        var offset = min(resumeOffset(captureId, local: startOffset), data.count)

        var attempts = 0
        while offset < data.count {
            guard peer.isPaired else {
                // Dropped mid-transfer. The capture goes back to the **front of the queue** with
                // its offset kept, so `resume` continues from here rather than from zero — and so
                // it is not lost by being neither queued nor in flight, which is what happens if
                // you only clear `inFlight`.
                requeue(captureId, at: offset)
                return
            }
            // Re-checked *after* the lock on every chunk, not only at the start: a teardown that
            // cancels this transfer while it is mid-loop must be able to stop it. Cancelling a
            // worker is a request, not a barrier — the 2026-08-07 Decision, applied here.
            lock.lock()
            let stillRunning = inFlight == captureId
            lock.unlock()
            guard stillRunning else { return }

            let end = min(offset + MediaTransfer.chunkSize, data.count)
            let chunk = data.subdata(in: offset..<end)

            // Wait for the socket to take it before counting it (ios-130, Android `c3818d6`).
            // Advancing first meant a chunk that failed in flight was simply skipped: the resume
            // began after it, and the desktop got a file with a hole that failed its checksum.
            let delivered = DispatchSemaphore(value: 0)
            var ok = false
            peer.sendMediaChunk(
                TransportFrame.mediaChunk(
                    captureId: captureId,
                    bugId: bugId,
                    offset: offset,
                    chunkSize: chunk.count,
                    totalSize: data.count,
                    contentType: MediaTransfer.contentType(forPath: capture.localPath),
                    sha256: digest
                ),
                payload: chunk
            ) { success in
                ok = success
                delivered.signal()
            }
            if delivered.wait(timeout: .now() + MediaTransfer.sendTimeout) == .timedOut { ok = false }

            guard ok else {
                // Still paired: retry this same chunk, a few times, rather than abandoning the
                // transfer. Not paired, or out of tries: back to the queue at **this** offset, so
                // the resume re-sends it.
                attempts += 1
                if peer.isPaired, attempts < MediaTransfer.maxSendAttempts {
                    Thread.sleep(forTimeInterval: MediaTransfer.retryDelay)
                    continue
                }
                requeue(captureId, at: offset)
                return
            }
            attempts = 0
            offset = end
            lock.lock(); offsets[captureId] = offset; lock.unlock()
        }

        // Every byte reached the socket, which is not the desktop holding them (ios-168, Android
        // `finalAckConfirmed`). A chunk lost on the way, or a drop after the last send, leaves the
        // desktop short or with a failed checksum, and it then waits for a resend that used to
        // never come: the tester saw a broken image.
        guard isCurrent(captureId) else { return }
        if let held = shortfall(captureId, totalSize: data.count, since: runStartedAt) {
            lock.lock()
            let pass = (passes[captureId] ?? 1) + 1
            passes[captureId] = pass
            lock.unlock()
            if peer.isPaired, pass <= MediaTransfer.maxPasses {
                requeue(captureId, at: MediaTransfer.chunkBoundary(below: held))
                pump()
                return
            }
            // Out of passes, or the desktop is gone: the capture stays `pending`, and the next
            // pairing sends it again.
        }
        finish(captureId)
    }

    /// `nil` when the desktop confirmed the whole object, or never acks at all (an older desktop:
    /// acks are additive), else how many bytes it says it holds.
    private func shortfall(_ captureId: UUID, totalSize: Int, since start: Date) -> Int? {
        // The final ack trails the final chunk: give an acking desktop a moment to show itself.
        let probeEnd = Date().addingTimeInterval(MediaTransfer.ackProbe)
        while ack(captureId, since: start) == nil, Date() < probeEnd, isCurrent(captureId) {
            Thread.sleep(forTimeInterval: 0.02)
        }
        guard ack(captureId, since: start) != nil else { return nil }
        let waitEnd = Date().addingTimeInterval(MediaTransfer.finalAckWait)
        while Date() < waitEnd {
            if let held = ack(captureId, since: start), held >= totalSize { return nil }
            guard peer.isPaired, isCurrent(captureId) else { break }
            Thread.sleep(forTimeInterval: 0.02)
        }
        let held = ack(captureId, since: start) ?? 0
        return held >= totalSize ? nil : held
    }

    /// Whether this capture is still the one in flight; a cancel or a reset takes it away.
    private func isCurrent(_ captureId: UUID) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return inFlight == captureId
    }

    private func ack(_ captureId: UUID, since start: Date) -> Int? {
        lock.lock(); defer { lock.unlock() }
        guard let seen = acks[captureId], seen.at >= start else { return nil }
        return seen.offset
    }

    private func resumeOffset(_ captureId: UUID, local: Int) -> Int {
        lock.lock()
        let acked = acks[captureId]?.offset
        lock.unlock()
        return MediaTransfer.chunkBoundary(below: acked ?? local)
    }

    static func chunkBoundary(below offset: Int) -> Int {
        max(0, offset) / chunkSize * chunkSize
    }

    /// How long a desktop has to show it acks once the last chunk is out (Android's 400 ms).
    static var ackProbe: TimeInterval = 0.4
    /// How long an acking desktop has to confirm the whole object (Android's 4 s).
    static var finalAckWait: TimeInterval = 4
    /// Whole passes over one capture per connection: the first, and two resends.
    static let maxPasses = 3

    /// Back to the front of the queue at `offset`, for `resume` to continue from.
    private func requeue(_ captureId: UUID, at offset: Int) {
        lock.lock()
        // Only its own slot: a transfer cancelled while it waited must neither clear the one that
        // replaced it nor queue itself again.
        guard inFlight == captureId else {
            lock.unlock()
            return
        }
        offsets[captureId] = offset
        inFlight = nil
        if !pending.contains(captureId) { pending.insert(captureId, at: 0) }
        lock.unlock()
    }

    /// Android's `sendRetryMaxAttempts` shape: a chunk that fails while paired is tried again.
    static let maxSendAttempts = 3
    static var retryDelay: TimeInterval = 0.2
    /// How long a chunk may take to reach the socket before it counts as failed.
    static var sendTimeout: TimeInterval = 15

    /// Done sending. The capture is **not** marked `stored` here: that is the desktop's word, which
    /// arrives as a `media_chunk_ack` for the whole object (`recordAck`). A desktop that never acks
    /// leaves it `pending`, which is the honest state.
    private func finish(_ captureId: UUID) {
        lock.lock()
        if inFlight == captureId { inFlight = nil }
        offsets[captureId] = nil
        passes[captureId] = nil
        lock.unlock()
        pump()
    }

    static func contentType(forPath path: String) -> String {
        switch (path as NSString).pathExtension.lowercased() {
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "mp4": return "video/mp4"
        default: return "application/octet-stream"
        }
    }

    // MARK: - Test seams

    func resetForTesting() {
        lock.lock(); pending = []; offsets = [:]; inFlight = nil; acks = [:]; passes = [:]; lock.unlock()
    }
    func offsetForTesting(_ captureId: UUID) -> Int? {
        lock.lock(); defer { lock.unlock() }
        return offsets[captureId]
    }
}
