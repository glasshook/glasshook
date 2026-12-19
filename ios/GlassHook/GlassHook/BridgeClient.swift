import Foundation

/// Bridge address configuration.
/// Set your own bridge URL in the app (Bridge card), e.g. `http://YOUR-BRIDGE-HOST:8799`
/// (a LAN IP, a hostname, or a Tailscale IP/MagicDNS name; Tailscale works over cellular too).
enum BridgeDefaults {
    /// Placeholder shown in the UI until the user enters a bridge URL. Not a reachable host.
    static let placeholderURL = "http://YOUR-BRIDGE-HOST:8799"
    static let urlKey = "bridgeURL"
    static let tokenKey = "bridgeToken"

    static func normalize(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        while t.hasSuffix("/") { t.removeLast() }
        return t
    }

    /// Current bridge URL/token as saved by ContentView (bridgeURL).
    static func savedClient() -> BridgeClient? {
        let defaults = UserDefaults.standard
        guard let url = defaults.string(forKey: urlKey), !normalize(url).isEmpty else { return nil }
        let token = defaults.string(forKey: tokenKey) ?? ""
        return BridgeClient(urlString: url, token: token)
    }
}

/// Remembers which bridge base URL worked last, so later requests try it first.
final class BridgeRouteCache: @unchecked Sendable {
    static let shared = BridgeRouteCache()
    private let lock = NSLock()
    private var lastGood: URL?

    var value: URL? {
        get { lock.lock(); defer { lock.unlock() }; return lastGood }
        set { lock.lock(); lastGood = newValue; lock.unlock() }
    }
}

/// HTTP client for the \`glasses-bridge\`.
/// Uses the bridge URL configured in the app.
struct BridgeClient: Sendable {
    let baseURL: URL
    let token: String

    /// Shared session that waits for connectivity across brief interface transitions (Wi-Fi <-> 5G).
    static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = true
        config.timeoutIntervalForResource = 120
        return URLSession(configuration: config)
    }()

    init?(urlString: String, token: String = "") {
        let trimmed = BridgeDefaults.normalize(urlString)
        guard let url = URL(string: trimmed), let scheme = url.scheme, ["http", "https"].contains(scheme),
              url.host != nil
        else { return nil }
        baseURL = url
        self.token = token.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Candidate base URLs: the configured bridge URL (the last working URL first, if cached).
    var candidates: [URL] {
        if let good = BridgeRouteCache.shared.value, good == baseURL { return [good] }
        return [baseURL]
    }

    /// True for transport-level failures (unreachable host, timeout, connection lost, ATS block…).
    static func isNetworkError(_ error: Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .timedOut, .cannotFindHost, .cannotConnectToHost, .networkConnectionLost,
             .dnsLookupFailed, .notConnectedToInternet, .resourceUnavailable,
             .internationalRoamingOff, .dataNotAllowed, .cannotLoadFromNetwork,
             .secureConnectionFailed, .appTransportSecurityRequiresSecureConnection:
            return true
        default:
            return false
        }
    }

    // MARK: Responses

    struct Health: Decodable, Sendable {
        let ok: Bool
        let has_xai_key: Bool?
        let has_webhook_secret: Bool?
        let has_openai_key: Bool?
        let port: Int?
    }

    struct Session: Decodable, Sendable {
        let client_secret: String?
        let ws_url: String?
        let error: String?
    }

    struct OpenAISession: Decodable, Sendable {
        let ok: Bool?
        let sdp: String?
        let session_id: String?
        let error: String?
    }

    private struct OpenAISessionRequest: Encodable, Sendable {
        let sdp: String
        let voice: String?
        let with_video: Bool
    }

    struct Vision: Decodable, Sendable {
        let answer: String?
        let error: String?
    }

    struct GrokBot: Decodable, Sendable {
        let ok: Bool
        let status_code: Int?
        let error: String?
    }

    private struct ErrorBody: Decodable {
        let error: String?
    }

    enum BridgeError: LocalizedError {
        case http(Int, String)
        case invalidResponse
        case missingField(String)

        var errorDescription: String? {
            switch self {
            case let .http(code, message): "Bridge HTTP \(code): \(message)"
            case .invalidResponse: "Resposta inválida da bridge"
            case let .missingField(name): "Bridge não retornou \(name)"
            }
        }
    }

    // MARK: Endpoints

    func health() async throws -> Health {
        try await request("GET", "/health", body: Optional<[String: String]>.none, timeout: 5)
    }

    /// Returns (client_secret, ws_url).
    func createSession() async throws -> (secret: String, wsURL: URL) {
        let s: Session = try await request("POST", "/session", body: [String: String](), timeout: 20)
        guard let secret = s.client_secret, !secret.isEmpty else { throw BridgeError.missingField("client_secret") }
        guard let ws = s.ws_url, let url = URL(string: ws) else { throw BridgeError.missingField("ws_url") }
        return (secret, url)
    }

    /// POST /openai/session: exchanges a WebRTC SDP offer for OpenAI Live's answer (gpt-live-1.2).
    /// The OpenAI key stays on the bridge host; only the SDP answer and session id come back.
    func createOpenAISession(sdp: String, voice: String?, withVideo: Bool) async throws -> (sdp: String, sessionId: String) {
        let body = OpenAISessionRequest(sdp: sdp, voice: voice, with_video: withVideo)
        let s: OpenAISession = try await request("POST", "/openai/session", body: body, timeout: 30)
        guard let answer = s.sdp, !answer.isEmpty else { throw BridgeError.missingField("sdp") }
        return (answer, s.session_id ?? "")
    }

    func vision(jpeg: Data, question: String) async throws -> String {
        let body = ["image_base64": jpeg.base64EncodedString(), "question": question]
        let v: Vision = try await request("POST", "/vision", body: body, timeout: 75)
        guard let answer = v.answer else { throw BridgeError.missingField("answer") }
        return answer
    }

    func grokbot(command: String, context: String, visionSummary: String) async throws -> GrokBot {
        let body = ["command": command, "context": context, "vision_summary": visionSummary]
        return try await request("POST", "/grokbot", body: body, timeout: 25)
    }

    /// Fire-and-forget remote log line; short timeout, same primary + fallback routing, errors ignored.
    func postLog(_ text: String, ts: String) async {
        let body = ["text": text, "ts": ts, "source": "glasshook-ios"]
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return }
        let bases = candidates
        for (index, base) in bases.enumerated() {
            var req = URLRequest(url: base.appendingPathComponent("log"))
            req.httpMethod = "POST"
            // Non-final candidates get a short leash so a dead route doesn't hold the log back.
            req.timeoutInterval = index == bases.count - 1 ? 3 : 2
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if !token.isEmpty {
                req.setValue(token, forHTTPHeaderField: "X-Bridge-Token")
            }
            req.httpBody = data
            do {
                let (_, response) = try await Self.session.data(for: req)
                if let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
                    BridgeRouteCache.shared.value = base
                }
                return
            } catch {
                if !Self.isNetworkError(error) { return }
            }
        }
    }

    // MARK: Plumbing

    private func request<Body: Encodable & Sendable, Response: Decodable & Sendable>(
        _ method: String, _ path: String, body: Body?, timeout: TimeInterval
    ) async throws -> Response {
        let encoded: Data? = try body.map { try JSONEncoder().encode($0) }
        let bases = candidates
        var lastError: Error = BridgeError.invalidResponse

        for (index, base) in bases.enumerated() {
            let isLast = index == bases.count - 1
            var req = URLRequest(url: base.appendingPathComponent(String(path.dropFirst())))
            req.httpMethod = method
            // Give earlier candidates a bounded wait; the last one gets the full timeout.
            req.timeoutInterval = isLast ? timeout : min(timeout, 8)
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            if !token.isEmpty {
                req.setValue(token, forHTTPHeaderField: "X-Bridge-Token")
            }
            if let encoded {
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.httpBody = encoded
            }

            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await Self.session.data(for: req)
            } catch {
                lastError = error
                if Self.isNetworkError(error), !isLast { continue }
                throw error
            }
            guard let http = response as? HTTPURLResponse else { throw BridgeError.invalidResponse }
            BridgeRouteCache.shared.value = base
            guard (200..<300).contains(http.statusCode) else {
                let message = (try? JSONDecoder().decode(ErrorBody.self, from: data))?.error
                    ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
                throw BridgeError.http(http.statusCode, message)
            }
            return try JSONDecoder().decode(Response.self, from: data)
        }
        throw lastError
    }
}
