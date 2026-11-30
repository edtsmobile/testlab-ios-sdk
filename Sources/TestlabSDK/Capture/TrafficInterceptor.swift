import Foundation

/// Captures the host app's `URLSession` traffic (FR-023, R5).
///
/// A `URLProtocol` subclass is the standard non-invasive way to observe `URLSession` without
/// the host rewriting its networking, and it runs off the main thread (FR-029). R5 rejected
/// swizzling `URLSession` (fragile, ABI-risky) and requiring the host to inject a custom
/// session (invasive, and misses third-party SDK traffic).
///
/// **This class sits in the request path.** Every host request it claims, it must also perform
/// and replay faithfully — same bytes, same status, same error, same ordering. A capture tool
/// that changes the behaviour of the app it observes is worse than no capture tool, so the
/// forwarding below is deliberately dumb: observe, and otherwise get out of the way.
final class TrafficInterceptor: URLProtocol {

    /// Marks a request as already claimed, so the internal fetch below is not re-captured.
    /// Without this the protocol would claim its own outbound request forever.
    private static let handledKey = "com.testlabsdk.TrafficInterceptor.handled"

    /// How much of a body is kept as a preview. Bodies are previews by contract
    /// ("string (verbatim, length-truncated)"), never full payloads — a 10 MB upload must not become
    /// 10 MB of ring buffer.
    ///
    /// **Parity note:** the contract says "truncated" without a number, so this constant must
    /// match the Android SDK's or the conformance suite will see different previews for the
    /// same fixture. Flagged in `CONSTITUTION.md` alongside other cross-SDK constants.
    static let bodyPreviewLimitBytes = 8 * 1024

    /// How much of a body is kept **whole**, on disk beside the record, for the detail to show,
    /// beautify and build cURL from (ios-147). Android's interceptor reads a request body whole
    /// and peeks a response up to 1 MB (`peekBody(1024 * 1024)`); this is that 1 MB, for both.
    /// The record keeps the 8 KB preview above, so the wire and the crash window do not change.
    static let fullBodyLimitBytes = 1024 * 1024

    /// The longest prefix of `data` within `limit` bytes that is valid UTF-8, or `nil` if even
    /// that is not text. A cut at exactly `limit` can land inside a multi-byte character, which
    /// made a long body of Indonesian text or emoji read as `<N bytes, not UTF-8>` (ios-147).
    static func utf8Text(_ data: Data, limit: Int) -> String? {
        let cut = min(limit, data.count)
        for trim in 0...3 where cut - trim >= 0 {
            if let text = String(data: data.prefix(cut - trim), encoding: .utf8) { return text }
            if cut == data.count { break }
        }
        return nil
    }

    /// Whether a text body is long enough to need its whole self kept (ios-147).
    static func shouldKeepFullText(of body: Data) -> Bool {
        body.count > bodyPreviewLimitBytes && utf8Text(body, limit: bodyPreviewLimitBytes) != nil
    }

    private var session: URLSession?
    private var dataTask: URLSessionDataTask?

    // Capture state. Only ever touched from the internal session's serial delegate queue and
    // `startLoading`, so no additional locking is needed.
    private var requestId = UUID()
    private var startedAt = Date()
    private var attributedActionId: UUID?
    /// Capped at `bodyPreviewLimitBytes` — this is the preview, not the payload.
    private var responseBody = Data()
    /// The true byte count. Tracked separately because `responseBody` stops growing at the
    /// preview cap, and reporting the cap as the response size would understate every large
    /// response by exactly the amount that made it interesting.
    private var bytesReceived = 0
    private var capturedResponse: HTTPURLResponse?

    // MARK: - URLProtocol

    override class func canInit(with request: URLRequest) -> Bool {
        guard URLProtocol.property(forKey: handledKey, in: request) == nil else { return false }
        // Only HTTP(S). Claiming file:// or data:// would put the SDK in the path of loads it
        // has no business observing.
        guard let scheme = request.url?.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return false }
        // No store means the SDK is not started; stay out of the request path entirely.
        guard TestlabSDKCore.shared.captureIngress != nil else { return false }
        // Paused (FR-027): decline the request here rather than dropping its events later. Refusing
        // at the door means the request is never half-captured — a request claimed and then
        // silently unrecorded would sit in the inspector as "in progress" for a call that finished.
        // The cost of the other order would be paid by the tester reading a list that lies.
        return !TestlabSDKCore.shared.captureGate.isPaused
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        requestId = UUID()
        startedAt = Date()

        // FR-039a: read the current action ONCE, here, at the start of the record. Reading it
        // at completion would misfile every response that outlives the next tap.
        attributedActionId = TestlabSDKCore.shared.currentActionId

        guard let marked = (request as NSURLRequest).mutableCopy() as? NSMutableURLRequest else {
            client?.urlProtocol(self, didFailWithError: URLError(.unknown))
            return
        }
        URLProtocol.setProperty(true, forKey: TrafficInterceptor.handledKey, in: marked)

        // FR-025: emit the in-progress phase before the response exists, so the desktop can show
        // a request while it is still in flight.
        emit(phase: .started)

        let body = requestBodyData()
        if let body = body, !body.isEmpty {
            // Draining the stream consumed it, so the outgoing copy must carry the bytes as a
            // plain body. Skipping this silently strips the payload from every POST the host
            // makes — the capture tool corrupting the app it observes.
            marked.httpBodyStream = nil
            marked.httpBody = body
            if TrafficInterceptor.shouldKeepFullText(of: body) {
                TestlabSDKCore.shared.deviceStore?.binaryBodies.keep(
                    body.prefix(TrafficInterceptor.fullBodyLimitBytes), forRequestId: requestId, part: .request
                )
            }
            emit(phase: .bodyCaptured, requestBody: preview(of: body))
        }

        // A private session with its own delegate queue keeps every capture callback off the
        // host's main thread (FR-029).
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .utility
        let session = URLSession(
            configuration: .ephemeral, delegate: self, delegateQueue: queue
        )
        self.session = session

        let task = session.dataTask(with: marked as URLRequest)
        self.dataTask = task
        task.resume()
    }

    override func stopLoading() {
        dataTask?.cancel()
        session?.invalidateAndCancel()
        session = nil
        dataTask = nil
    }

    // MARK: - Body handling

    /// Recovers the request body.
    ///
    /// **`request.httpBody` is almost always nil here.** Foundation converts a body set with
    /// `httpBody` into an `httpBodyStream` before a `URLProtocol` ever sees the request, so
    /// reading `httpBody` alone captures nothing — FR-023's "request body preview" would be
    /// permanently empty and the gap would look like an absent body rather than a bug.
    ///
    /// So the stream is drained. The cost is that the body is held in memory: unavoidable,
    /// because draining is one-way and the copy passed downstream has to carry the same bytes.
    /// Large uploads are already outside the capture boundary (R5: background `URLSession`s are
    /// not captured), which is what keeps this bounded in practice.
    private func requestBodyData() -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }

        stream.open()
        defer { stream.close() }

        var data = Data()
        let bufferSize = 4 * 1024
        var buffer = [UInt8](repeating: 0, count: bufferSize)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: bufferSize)
            guard read > 0 else { break }
            data.append(buffer, count: read)
        }
        return data.isEmpty ? nil : data
    }

    /// Keeps the captured prefix on disk when it has no text preview and says it is an image
    /// (ios-045), so the detail view can draw the picture instead of showing `<n bytes, not
    /// UTF-8>`. The record itself is untouched — that is what keeps this iOS-local.
    ///
    /// **Gated on `Content-Type`, not on sniffing the bytes.** iOS already captures the header
    /// (FR-023), so there is nothing to guess, and a body that merely fails UTF-8 — a protobuf, a
    /// zip — is not something this screen could draw anyway.
    private func keepBodyBytesIfUnreadable() {
        guard TrafficInterceptor.shouldKeepBytes(
            of: responseBody,
            contentType: capturedResponse?.value(forHTTPHeaderField: "Content-Type")
        ) else { return }
        TestlabSDKCore.shared.deviceStore?.binaryBodies.keep(responseBody, forRequestId: requestId)
    }

    /// A text response longer than its preview, kept whole for the detail (ios-147).
    private func keepFullTextIfLong() {
        guard TrafficInterceptor.shouldKeepFullText(of: responseBody) else { return }
        TestlabSDKCore.shared.deviceStore?.binaryBodies.keep(
            responseBody.prefix(TrafficInterceptor.fullBodyLimitBytes), forRequestId: requestId
        )
    }

    /// **The deciding half, extracted so it is a tested value** rather than a branch reachable
    /// only through a live `URLProtocol` (ios-061's split, one layer over — and found because the
    /// break that widened this gate passed).
    ///
    /// Keeps a body only when it is **both** undecodable as text and declared an image. The
    /// `Content-Type` is captured already (FR-023), so there is nothing to sniff; and a body that
    /// merely fails UTF-8 — a protobuf, a zip, a font — is not something the detail view could
    /// draw, so keeping it would be disk spent on a card that still says `not UTF-8`.
    static func shouldKeepBytes(of body: Data, contentType: String?) -> Bool {
        guard !body.isEmpty,
              utf8Text(body, limit: bodyPreviewLimitBytes) == nil,
              let contentType = contentType?.lowercased()
        else { return false }
        return contentType.hasPrefix("image/")
    }

    private func preview(of data: Data) -> String {
        guard let text = TrafficInterceptor.utf8Text(data, limit: TrafficInterceptor.bodyPreviewLimitBytes) else {
            // Binary payloads have no useful text preview; say so rather than emitting mojibake.
            return "<\(data.count) bytes, not UTF-8>"
        }
        return data.count > TrafficInterceptor.bodyPreviewLimitBytes ? text + "…" : text
    }

    // MARK: - Emitting

    private func emit(
        phase: APILogEvent.Phase,
        requestBody: String? = nil,
        response: HTTPURLResponse? = nil,
        responseBody: String? = nil,
        error: Error? = nil
    ) {
        // CaptureIngress preserves the same full-fidelity value in the buffer and stream
        // (TC-003). Nothing here may write to DeviceStore.live directly.
        guard let ingress = TestlabSDKCore.shared.captureIngress else { return }

        let headers: [String: String] = request.allHTTPHeaderFields ?? [:]

        var responseHeaders: [String: String]?
        if let fields = response?.allHeaderFields {
            var mapped: [String: String] = [:]
            for (key, value) in fields { mapped["\(key)"] = "\(value)" }
            responseHeaders = mapped
        }

        // Duration and size describe a finished request, so they belong only to terminal
        // phases. Emitting them on `started` would report a 0 ms request that never ran.
        let isTerminal = phase.isTerminal
        let durationMs: Int? = isTerminal
            ? Int(Date().timeIntervalSince(startedAt) * 1000)
            : nil
        let sizeBytes: Int? = isTerminal ? bytesReceived : nil

        let event = APILogEvent(
            requestId: requestId,
            actionId: attributedActionId,
            sessionId: nil,
            deviceId: TestlabSDKCore.shared.deviceId,
            phase: phase,
            method: request.httpMethod ?? "GET",
            url: request.url?.absoluteString ?? "",
            requestHeaders: headers,
            requestBodyPreview: requestBody,
            statusCode: response?.statusCode,
            responseHeaders: responseHeaders,
            responseBodyPreview: responseBody,
            error: error.map { String(describing: $0) },
            startedAt: startedAt,
            durationMs: durationMs,
            responseSizeBytes: sizeBytes
        )

        ingress.record(event)
    }
}

// MARK: - URLSessionDataDelegate

extension TrafficInterceptor: URLSessionDataDelegate, URLSessionTaskDelegate {

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        capturedResponse = response as? HTTPURLResponse
        emit(phase: .responseReceived, response: capturedResponse)

        // Forward to the host unchanged.
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        bytesReceived += data.count
        // Keep up to the full-body limit (ios-147), but forward every byte — truncating what the
        // host receives would corrupt its response.
        if responseBody.count < TrafficInterceptor.fullBodyLimitBytes {
            responseBody.append(data)
        }
        client?.urlProtocol(self, didLoad: data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error = error {
            emit(phase: .failed, response: capturedResponse, error: error)
            client?.urlProtocol(self, didFailWithError: error)
        } else {
            keepBodyBytesIfUnreadable()
            keepFullTextIfLong()
            emit(
                phase: .completed,
                response: capturedResponse,
                responseBody: responseBody.isEmpty ? nil : preview(of: responseBody)
            )
            client?.urlProtocolDidFinishLoading(self)
        }
        session.finishTasksAndInvalidate()
    }
}

private extension APILogEvent.Phase {
    /// Phases that end a request's lifecycle, and so carry duration and size.
    var isTerminal: Bool { self == .completed || self == .failed }
}
