import Foundation

/// The only sanctioned way into the device store's live buffers.
///
/// **Every record leaves here with the live session's id** (ios-161, as Android does). The desktop
/// files a record under its `session_id`, and one sent with `null` lands in a row whose id is empty,
/// which the runner's Network Log never reads. Stamped here, the one door, so the stored and the
/// streamed record stay identical and no capture path can forget.
///
/// Protocol v2 requires full-fidelity capture: API fields and app-log messages are stored and
/// streamed exactly as the host produced them (TC-003, FR-024, FR-037b). Keeping both writes in
/// this one ingress makes that identity structural rather than a convention each capture path
/// can accidentally violate.
///
/// Receives records on their way to the desktop. Implemented by the transport (ios-013/014).
/// A protocol rather than a direct reference keeps `Capture/` independent of `Transport/`.
protocol CaptureStreamSink: AnyObject {
    func stream(_ event: APILogEvent)
    func stream(_ event: AppLogEvent)
    func stream(_ action: UserAction)
}

struct CaptureIngress {

    private let store: DeviceStore

    /// Whether capture is paused (FR-027). Held here because this is the one door every capture
    /// path already goes through, so a new path cannot forget to ask.
    ///
    /// **API traffic is deliberately not gated here** — see `record(_ event: APILogEvent)`.
    private let gate: CaptureGate?

    /// Where records go on the wire, once paired. `nil` unpaired — which is the normal state,
    /// since the whole overlay works with no desktop at all (US6).
    weak var sink: CaptureStreamSink?

    init(
        store: DeviceStore,
        sink: CaptureStreamSink? = nil,
        gate: CaptureGate? = nil
    ) {
        self.store = store
        self.sink = sink
        self.gate = gate
    }

    /// **Not gated by pause, on purpose.** Traffic is stopped one step earlier, at
    /// `TrafficInterceptor.canInit`, so while paused the SDK never claims a *new* request at all.
    /// The only events that can arrive here during a pause therefore belong to a request that was
    /// already being captured — and dropping those would leave its row in the inspector reporting
    /// "in progress" forever for a request that finished.
    func record(_ event: APILogEvent) {
        var event = event
        if event.sessionId == nil { event.sessionId = store.sessions.currentSessionId }
        store.live.record(event)
        sink?.stream(event)
    }

    func record(_ event: AppLogEvent) {
        guard gate?.isPaused != true else { return }
        var event = event
        if event.sessionId == nil { event.sessionId = store.sessions.currentSessionId }
        store.live.record(event)
        sink?.stream(event)
    }

    /// User actions never record the content of secure text entry (FR-039g). Routed through the
    /// ingress so every capture path still has exactly one door.
    func record(_ action: UserAction) {
        guard gate?.isPaused != true else { return }
        var action = action
        if action.sessionId == nil { action.sessionId = store.sessions.currentSessionId }
        store.live.record(action)
        sink?.stream(action)
    }
}
