import Foundation

/// What a desktop's QR code encodes (R4): where to connect, the single-use token to present, and
/// the contract version it speaks.
///
/// ```json
/// { "ws_url": "ws://192.168.1.42:9871/qa-tools", "token": "…", "contract_version": "2.0.0" }
/// ```
///
/// The token is single-use with a 5-minute TTL, **minted by the desktop** — the SDK presents it
/// and never creates one (FR-020, FR-020a). It is also the only secret the SDK holds besides the
/// reconnect credential: no user identity, ever (FR-055).
public struct PairingPayload: Equatable {

    public let endpoint: URL
    /// Every route to that same desktop, in the order to try them: the LAN `endpoint` first, then
    /// whatever else the desktop advertised — today, its remote tunnel (`device-desktop-ws`
    /// 2.1.0). A 2.0 payload has no `endpoints`, so this is just `[endpoint]`.
    public let endpoints: [URL]
    public let token: String
    /// What the desktop claims to speak. Checked before connecting so a hopeless pairing fails at
    /// the scanner, where the tester is looking, rather than after a socket opens.
    public let contractVersion: String?

    public init(
        endpoint: URL, token: String, contractVersion: String? = nil, endpoints: [URL]? = nil
    ) {
        self.endpoint = endpoint
        self.endpoints = endpoints ?? [endpoint]
        self.token = token
        self.contractVersion = contractVersion
    }
}

/// Why a scanned or typed pairing input was rejected.
///
/// Every case carries a message for the scanner to show. A pairing screen that just says
/// "invalid" leaves the tester with nothing to try — and the usual cause is scanning the wrong
/// QR code entirely, which is worth saying out loud.
public enum PairingError: Error, Equatable {

    case notTestlabSDKPayload
    case missingEndpoint
    case malformedEndpoint(String)
    case insecureScheme(String)
    case missingToken
    case versionRefused(String)

    public var message: String {
        switch self {
        case .notTestlabSDKPayload:
            return "That QR code is not a QA Tools pairing code. Scan the one shown on the desktop."
        case .missingEndpoint:
            return "The pairing code has no desktop address in it."
        case .malformedEndpoint(let raw):
            return "\"\(raw)\" is not a usable WebSocket address."
        case .insecureScheme(let scheme):
            return "Pairing needs a ws:// or wss:// address, not \"\(scheme)://\"."
        case .missingToken:
            return "The pairing code has no token in it. Refresh the code on the desktop."
        case .versionRefused(let reason):
            return reason
        }
    }
}

extension PairingPayload {

    /// Parses the text inside a scanned QR code.
    ///
    /// Validation happens **here**, before a socket is opened, so an unusable code fails while
    /// the tester is still holding the phone at the screen. Rejecting after connecting would
    /// show them a network error for what is really a wrong-QR-code problem.
    public static func parse(_ text: String) -> Result<PairingPayload, PairingError> {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return .failure(.notTestlabSDKPayload)
        }

        guard let rawURL = object["ws_url"] as? String, !rawURL.isEmpty else {
            // A JSON QR code that is not ours at all, versus ours-but-incomplete. Distinguished
            // because they need different things from the tester.
            return .failure(object["token"] == nil ? .notTestlabSDKPayload : .missingEndpoint)
        }
        guard let token = object["token"] as? String, !token.isEmpty else {
            return .failure(.missingToken)
        }

        switch endpoint(from: rawURL) {
        case .failure(let error):
            return .failure(error)
        case .success(let url):
            let version = object["contract_version"] as? String
            // Refuse a hopeless pairing at the scanner rather than after the socket opens
            // (FR-000c). The same negotiation the handshake would apply.
            if let version = version,
               case .refuse(let reason) = ContractVersion.negotiate(peer: version) {
                return .failure(.versionRefused(reason))
            }
            return .success(
                PairingPayload(
                    endpoint: url, token: token, contractVersion: version,
                    endpoints: routes(from: object["endpoints"], lan: url)
                )
            )
        }
    }

    /// The ordered routes to dial, from the 2.1.0 `endpoints` list.
    ///
    /// `ws_url` is the LAN entry by contract, so it leads regardless of what the list says — an
    /// SDK that let the payload reorder this could be pointed at a third party first. Unknown
    /// `kind`s are ignored (FR-000d), duplicates dropped, and a `remote` route that is not `wss`
    /// is discarded rather than dialed: the pairing token never goes over cleartext.
    static func routes(from raw: Any?, lan: URL) -> [URL] {
        guard let entries = raw as? [[String: Any]] else { return [lan] }
        var routes = [lan]
        for entry in entries {
            guard let kind = entry["kind"] as? String,
                  let text = entry["url"] as? String,
                  case .success(let url) = endpoint(from: text),
                  !routes.contains(url)
            else { continue }
            switch kind {
            case "lan":
                routes.append(url)
            case "remote" where url.scheme?.lowercased() == "wss":
                routes.append(url)
            default:
                continue
            }
        }
        return routes
    }

    /// Validates a manually typed endpoint (FR-016a's secondary option).
    public static func endpoint(from raw: String) -> Result<URL, PairingError> {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .failure(.missingEndpoint) }
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased() else {
            return .failure(.malformedEndpoint(trimmed))
        }
        guard url.host != nil else { return .failure(.malformedEndpoint(trimmed)) }
        // `http`/`https` are the mistake a tester actually makes, and `URLSessionWebSocketTask`
        // would fail obscurely rather than say so.
        guard scheme == "ws" || scheme == "wss" else {
            return .failure(.insecureScheme(scheme))
        }
        return .success(url)
    }

    /// The short numeric code R4 offers as the manual fallback.
    ///
    /// **A code alone cannot locate the desktop.** R4 has the desktop mint a token and render a
    /// QR carrying `ws_url` with it; the short code carries only the token, so pairing by code
    /// also needs an endpoint — from the field beside it, or from the last desktop this device
    /// paired with. That is a real gap in the shared spec, not an iOS shortcut: see the
    /// 2026-08-10 Decision.
    public static func normalisedShortCode(_ raw: String) -> String? {
        let digits = raw.filter(\.isNumber)
        // 6–10 digits: long enough that the desktop's TTL is what closes the window rather than
        // guessability, short enough to read off a screen and type.
        guard (6...10).contains(digits.count) else { return nil }
        return digits
    }
}
