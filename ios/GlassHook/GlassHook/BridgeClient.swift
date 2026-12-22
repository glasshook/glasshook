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
        /// Extra instructions appended by the bridge to the GPT-Live system prompt (max 2000 chars).
        let instructions: String?
    }

    struct Vision: Decodable, Sendable {
        let answer: String?
        let error: String?
    }

    struct GrokBot: Decodable, Sendable {
        let ok: Bool
        let status_code: Int?
        let error: String?
        /// Brain type that handled the request (`webhook`, `claude_code`, `codex`, `home_assistant`).
        let type: String?
        /// Synchronous answer (Home Assistant brains): what Home Assistant said, ready to be spoken.
        let reply: String?
        /// False when the brain answered but could not do it (e.g. Home Assistant did not understand).
        let handled: Bool?
        /// True when the brain asked a follow-up question and expects the user's answer.
        let continue_conversation: Bool?

        var isHomeAssistant: Bool { type == Brain.homeAssistantType }

        private enum CodingKeys: String, CodingKey {
            case ok, status_code, error, type, reply, handled, continue_conversation
        }

        // Lenient: fields that a bridge version sends with another JSON type (e.g. the memory fast
        // path sends "handled": "memory") must not make the whole reply undecodable.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            ok = (try? c.decode(Bool.self, forKey: .ok)) ?? false
            status_code = try? c.decodeIfPresent(Int.self, forKey: .status_code)
            error = try? c.decodeIfPresent(String.self, forKey: .error)
            type = try? c.decodeIfPresent(String.self, forKey: .type)
            reply = try? c.decodeIfPresent(String.self, forKey: .reply)
            handled = try? c.decodeIfPresent(Bool.self, forKey: .handled)
            continue_conversation = try? c.decodeIfPresent(Bool.self, forKey: .continue_conversation)
        }

        var spokenReply: String? {
            let r = (reply ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return r.isEmpty ? nil : r
        }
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
    func createOpenAISession(sdp: String, voice: String?, withVideo: Bool, instructions: String? = nil) async throws -> (sdp: String, sessionId: String) {
        let body = OpenAISessionRequest(sdp: sdp, voice: voice, with_video: withVideo,
                                        instructions: (instructions?.isEmpty ?? true) ? nil : instructions)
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

    func grokbot(command: String, context: String, visionSummary: String, brain: String? = nil) async throws -> GrokBot {
        // reply_inline: this app presents a synchronous brain reply itself, so the bridge should not
        // also speak it through /events (older apps don't read the reply and rely on that).
        var body = ["command": command, "context": context, "vision_summary": visionSummary, "reply_inline": "true"]
        if let brain, !brain.isEmpty { body["brain"] = brain }
        return try await request("POST", "/grokbot", body: body, timeout: 25)
    }

    /// GET /brains (Bridge Discovery). Older bridges answer 404, which surfaces as BridgeError.http(404, …).
    func brains() async throws -> BrainsResponse {
        try await request("GET", "/brains", body: Optional<[String: String]>.none, timeout: 8)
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

    // MARK: Memory (bridge v1.3.0)

    /// GET /memory: saved facts + recent-turn count.
    func memory() async throws -> MemoryListResponse {
        try await request("GET", "/memory", body: Optional<[String: String]>.none, timeout: 8)
    }

    /// POST /memory {"fact", "category"}: 201 when created, 200 when a near-duplicate already existed.
    func addMemory(fact: String, category: String = "general") async throws -> MemoryAddResponse {
        try await request("POST", "/memory", body: ["fact": fact, "category": category], timeout: 10)
    }

    /// DELETE /memory/<id> (id percent-encoded as a single path segment).
    func deleteMemory(id: String) async throws {
        let _: MemoryActionResponse = try await request(
            "DELETE", "/memory/" + Self.encodePathSegment(id), body: Optional<[String: String]>.none, timeout: 8)
    }

    /// DELETE /memory/recent -> number of recent turns cleared.
    func clearRecentTurns() async throws -> Int {
        let r: MemoryActionResponse = try await request(
            "DELETE", "/memory/recent", body: Optional<[String: String]>.none, timeout: 8)
        return r.cleared ?? 0
    }

    /// Percent-encodes a value as one path segment ("/", "?", "#", "%" and ";" included).
    static func encodePathSegment(_ value: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#%;")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    // MARK: Plumbing

    /// Appends an already percent-encoded path ("/x/y") to the base URL without re-encoding it.
    private static func url(_ base: URL, _ path: String) -> URL {
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            return base.appendingPathComponent(String(path.dropFirst()))
        }
        var basePath = components.percentEncodedPath
        while basePath.hasSuffix("/") { basePath.removeLast() }
        components.percentEncodedPath = basePath + (path.hasPrefix("/") ? path : "/" + path)
        return components.url ?? base.appendingPathComponent(String(path.dropFirst()))
    }

    private func request<Body: Encodable & Sendable, Response: Decodable & Sendable>(
        _ method: String, _ path: String, body: Body?, timeout: TimeInterval
    ) async throws -> Response {
        let encoded: Data? = try body.map { try JSONEncoder().encode($0) }
        let bases = candidates
        var lastError: Error = BridgeError.invalidResponse

        for (index, base) in bases.enumerated() {
            let isLast = index == bases.count - 1
            var req = URLRequest(url: Self.url(base, path))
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

// MARK: - Persistent memory (bridge v1.3.0)

/// One durable fact stored by the bridge (GET /memory).
struct MemoryFact: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let fact: String
    let category: String?
    let created_at: String?

    enum CodingKeys: String, CodingKey {
        case id, fact, category, created_at
    }

    init(id: String, fact: String, category: String? = nil, created_at: String? = nil) {
        self.id = id
        self.fact = fact
        self.category = category
        self.created_at = created_at
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let s = try? c.decode(String.self, forKey: .id) {
            id = s
        } else {
            id = String(try c.decode(Int.self, forKey: .id))
        }
        fact = (try? c.decodeIfPresent(String.self, forKey: .fact)) ?? ""
        category = (try? c.decodeIfPresent(String.self, forKey: .category)) ?? nil
        created_at = (try? c.decodeIfPresent(String.self, forKey: .created_at)) ?? nil
    }
}

struct MemoryListResponse: Decodable, Sendable {
    let ok: Bool?
    let facts: [MemoryFact]?
    let recent_turns_count: Int?
}

struct MemoryAddResponse: Decodable, Sendable {
    let ok: Bool?
    let created: Bool?
    let fact: MemoryFact?
}

struct MemoryActionResponse: Decodable, Sendable {
    let ok: Bool?
    let cleared: Int?
}

// MARK: - Bridge Discovery (brains)

/// One backend "brain" advertised by the bridge (GET /brains). Never carries webhook URLs or secrets.
struct Brain: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let description: String
    let isDefault: Bool
    /// `webhook` (default), `claude_code`, `codex` or `home_assistant`.
    let type: String

    static let homeAssistantType = "home_assistant"

    var isHomeAssistant: Bool { type == Self.homeAssistantType }

    enum CodingKeys: String, CodingKey {
        case id, name, description, type
        case isDefault = "default"
    }

    init(id: String, name: String, description: String = "", isDefault: Bool = false, type: String = "webhook") {
        self.id = id
        self.name = name
        self.description = description
        self.isDefault = isDefault
        self.type = type
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? id
        description = (try? c.decodeIfPresent(String.self, forKey: .description)) ?? ""
        isDefault = (try? c.decodeIfPresent(Bool.self, forKey: .isDefault)) ?? false
        type = (try? c.decodeIfPresent(String.self, forKey: .type)) ?? "webhook"
    }
}

struct BrainsResponse: Decodable, Sendable {
    let brains: [Brain]
    let default_brain: String?
}

/// Brains discovered from the bridge + the brain selected in the UI (persisted in UserDefaults).
/// Thread-safe: read by the voice clients when a session starts or a delegated action is sent.
final class BrainStore: ObservableObject, @unchecked Sendable {
    static let shared = BrainStore()
    static let selectedKey = "selectedBrainID"

    @Published private(set) var brains: [Brain] = []
    /// False when the bridge has no GET /brains (older 1.0.0 bridge) or could not be reached.
    @Published private(set) var discoveryAvailable = false
    @Published private(set) var selectedID: String = UserDefaults.standard.string(forKey: BrainStore.selectedKey) ?? ""

    private let lock = NSLock()
    private var cachedBrains: [Brain] = []
    private var cachedAvailable = false

    private init() {}

    /// GET /brains on the configured bridge. 404 / errors from older bridges degrade gracefully
    /// (no selector, no "brain" sent).
    func refresh(bridge: BridgeClient?) async {
        guard let bridge else { apply([], available: false, defaultID: nil); return }
        do {
            let r = try await bridge.brains()
            apply(r.brains.filter { !$0.id.isEmpty }, available: true, defaultID: r.default_brain)
        } catch {
            apply([], available: false, defaultID: nil)
        }
    }

    private func apply(_ list: [Brain], available: Bool, defaultID: String?) {
        lock.lock()
        cachedBrains = list
        cachedAvailable = available && !list.isEmpty
        lock.unlock()
        let publish = {
            self.brains = list
            self.discoveryAvailable = available && !list.isEmpty
            let saved = UserDefaults.standard.string(forKey: Self.selectedKey) ?? ""
            if !list.isEmpty {
                if list.contains(where: { $0.id == saved }) {
                    self.selectedID = saved
                } else {
                    let fallback = defaultID.flatMap { d in list.contains(where: { $0.id == d }) ? d : nil }
                        ?? list.first(where: { $0.isDefault })?.id ?? list[0].id
                    self.selectedID = fallback
                    UserDefaults.standard.set(fallback, forKey: Self.selectedKey)
                }
            }
        }
        if Thread.isMainThread { publish() } else { DispatchQueue.main.async(execute: publish) }
    }

    func select(_ id: String) {
        selectedID = id
        UserDefaults.standard.set(id, forKey: Self.selectedKey)
    }

    private func snapshot() -> (brains: [Brain], available: Bool) {
        lock.lock(); defer { lock.unlock() }
        return (cachedBrains, cachedAvailable)
    }

    /// Brain id to send with POST /grokbot. A brain named by voice (id or name, case-insensitive)
    /// wins; otherwise the brain selected in the UI. nil when discovery is unavailable.
    func brainForRequest(voice: String?) -> String? {
        let (list, available) = snapshot()
        guard available else { return nil }
        if let v = voice?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty {
            if let m = Self.match(v, in: list, exactOnly: true) { return m.id }
            return String(v.prefix(64))  // let the bridge resolve it (unknown -> default webhook)
        }
        let saved = UserDefaults.standard.string(forKey: Self.selectedKey) ?? ""
        if !saved.isEmpty, list.contains(where: { $0.id == saved }) { return saved }
        return list.first(where: { $0.isDefault })?.id ?? list.first?.id
    }

    /// For providers without tool arguments (GPT-Live delegation): find a brain named in the utterance.
    func brainMentioned(in text: String) -> String? {
        let (list, available) = snapshot()
        guard available, !text.isEmpty else { return nil }
        return Self.match(text, in: list, exactOnly: false)?.id
    }

    private static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US"))
    }

    private static func match(_ text: String, in list: [Brain], exactOnly: Bool) -> Brain? {
        let t = fold(text)
        if let m = list.first(where: { fold($0.id) == t || fold($0.name) == t }) { return m }
        if exactOnly { return nil }
        // Whole-word mention of an id or name; prefer the longest match. Short ids (< 4 chars) are ignored.
        var best: (Brain, Int)?
        for b in list {
            for key in [b.id, b.name] {
                let k = fold(key).trimmingCharacters(in: .whitespaces)
                guard k.count >= 4 else { continue }
                let pattern = "(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: k) + "(?![\\p{L}\\p{N}])"
                if t.range(of: pattern, options: .regularExpression) != nil, k.count > (best?.1 ?? 0) {
                    best = (b, k.count)
                }
            }
        }
        return best?.0
    }

    /// Concise brain summary injected into the realtime session prompts (Grok Voice and GPT-Live).
    func promptContext() -> String {
        let (list, available) = snapshot()
        guard available else { return "" }
        let selected = brainForRequest(voice: nil) ?? ""
        var lines = ["Backend brains available through the bridge (use the id):"]
        for b in list.prefix(20) {
            let desc = b.description.isEmpty ? "" : " — " + String(b.description.prefix(140))
            let kind = b.isHomeAssistant ? " (Home Assistant)" : ""
            lines.append("- " + b.id + ": " + b.name + kind + desc)
        }
        if !selected.isEmpty { lines.append("Currently selected brain: " + selected + ".") }
        if let home = list.first(where: { $0.isHomeAssistant }) {
            lines.append("Smart-home requests (lights, switches, plugs, climate/AC, fans, curtains/blinds, TV/projector/media, "
                + "locks, garage, alarm, vacuum, scenes, or questions about the state of the home) go to the Home Assistant "
                + "brain " + home.id + " unless the user named another brain. Pass the user's request as a short, direct "
                + "sentence in their language. Home Assistant runs it right away and returns what it did.")
        }
        lines.append("When the user names a brain (e.g. \"ask Coding\", \"fala com a Abby\"), send the request to that brain; "
            + "otherwise use the selected brain. Do not mention brain ids unless asked.")
        return lines.joined(separator: "\n")
    }
}
