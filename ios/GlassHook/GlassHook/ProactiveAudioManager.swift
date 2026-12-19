import AVFoundation
import Foundation
import UIKit

/// Proactive audio: keeps an SSE connection to the bridge (`GET /events`), reports the current
/// audio route (`POST /client-status`) and speaks queued `speak` events with AVSpeechSynthesizer.
///
/// Uses the bridge URL configured in the app.
@MainActor
final class ProactiveAudioManager: NSObject, ObservableObject {
    static let onlyBluetoothKey = "onlySpeakOnBluetooth"

    @Published private(set) var isConnected = false
    @Published private(set) var routeName = "—"
    @Published private(set) var isBluetoothAudio = false

    private weak var glasses: GlassesManager?
    private weak var grok: GrokRealtimeClient?
    private weak var openAI: OpenAILiveClient?
    private let log = AppLog.shared
    private let synthesizer = AVSpeechSynthesizer()

    private var streamTask: Task<Void, Never>?
    /// Bumped on every (re)start so a cancelled loop never touches the new loop's state.
    private var generation = 0
    private var clientID: String?
    private var connectedBase: URL?
    private var observers: [NSObjectProtocol] = []
    private var lastLoggedOnline: Bool?
    /// True while we own the audio session (we switched it to .playback for speech).
    private var didConfigureSession = false
    private var pendingUtterances = 0

    /// Long-lived stream session: per-request idle timeout comes from the URLRequest (pings every 15 s).
    private static let streamSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 45
        config.timeoutIntervalForResource = 60 * 60 * 24 * 7
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    init(glasses: GlassesManager?, grok: GrokRealtimeClient?, openAI: OpenAILiveClient? = nil) {
        self.glasses = glasses
        self.grok = grok
        self.openAI = openAI
        UserDefaults.standard.register(defaults: [Self.onlyBluetoothKey: true])
        super.init()
        synthesizer.delegate = self
        refreshRoute()
    }

    // MARK: Lifecycle

    /// Starts the SSE loop and the route / foreground observers. Safe to call repeatedly.
    func start() {
        if observers.isEmpty {
            let center = NotificationCenter.default
            observers.append(center.addObserver(
                forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.routeDidChange() }
            })
            observers.append(center.addObserver(
                forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.appDidBecomeActive() }
            })
        }
        guard streamTask == nil else { return }
        generation += 1
        let gen = generation
        streamTask = Task { [weak self] in
            await self?.runLoop(generation: gen)
        }
    }

    /// Foreground: reconnect right away if offline (skips the backoff), else re-post the route.
    private func appDidBecomeActive() {
        if isConnected {
            postStatus()
        } else {
            streamTask?.cancel()
            streamTask = nil
            start()
        }
    }

    private func routeDidChange() {
        refreshRoute()
        postStatus()
    }

    /// Re-post the audio route / toggle state to the bridge (e.g. when the toggle changes).
    func postStatus() {
        refreshRoute()
        guard let clientID, let base = connectedBase else { return }
        let route = Self.currentRoute(glassesActive: glasses?.hasActiveDevice ?? false)
        let body = ClientStatus(
            client_id: clientID,
            bluetooth_connected: route.bluetooth,
            glasses_connected: route.glasses,
            route_name: String(route.name.prefix(120)),
            only_if_bluetooth: UserDefaults.standard.bool(forKey: Self.onlyBluetoothKey)
        )
        guard let data = try? JSONEncoder().encode(body) else { return }
        var req = URLRequest(url: base.appendingPathComponent("client-status"))
        req.httpMethod = "POST"
        req.timeoutInterval = 6
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let token = Self.savedToken()
        if !token.isEmpty { req.setValue(token, forHTTPHeaderField: "X-Bridge-Token") }
        req.httpBody = data
        let request = req
        Task.detached(priority: .utility) {
            _ = try? await URLSession.shared.data(for: request)
        }
    }

    // MARK: SSE loop

    private func runLoop(generation gen: Int) async {
        var backoff: Double = 1
        var index = 0
        while !Task.isCancelled, gen == generation {
            let bases = Self.candidateBases()
            if bases.isEmpty {
                // No bridge URL configured yet (fresh install): wait instead of indexing an empty list.
                markDisconnected()
                try? await Task.sleep(for: .seconds(2))
                continue
            }
            if index >= bases.count { index = 0 }
            let base = bases[index]
            clientID = nil

            var req = URLRequest(url: base.appendingPathComponent("events"))
            req.httpMethod = "GET"
            req.timeoutInterval = 45 // idle timeout; the bridge pings every 15 s
            req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
            req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
            let token = Self.savedToken()
            if !token.isEmpty { req.setValue(token, forHTTPHeaderField: "X-Bridge-Token") }

            do {
                let (bytes, response) = try await Self.streamSession.bytes(for: req)
                guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                    throw URLError(.badServerResponse)
                }
                guard gen == generation else { break }
                connectedBase = base
                try await consume(bytes, generation: gen)
            } catch {
                // Falls through to reconnect.
            }

            if Task.isCancelled || gen != generation { break }
            let wasEstablished = clientID != nil
            markDisconnected()
            if wasEstablished {
                backoff = 1 // dropped after a good session: retry the same base quickly
            } else {
                index += 1 // this base failed: try the next one
            }
            try? await Task.sleep(for: .seconds(backoff))
            if !wasEstablished { backoff = min(backoff * 2, 30) }
        }
    }

    /// Minimal SSE parser (byte level, so blank-line event boundaries are kept).
    private func consume(_ bytes: URLSession.AsyncBytes, generation gen: Int) async throws {
        var line: [UInt8] = []
        var eventName = ""
        var dataLines: [String] = []
        for try await byte in bytes {
            guard gen == generation else { return }
            if byte != UInt8(ascii: "\n") {
                line.append(byte)
                continue
            }
            if line.last == UInt8(ascii: "\r") { line.removeLast() }
            let text = String(decoding: line, as: UTF8.self)
            line.removeAll(keepingCapacity: true)

            if text.isEmpty {
                if !dataLines.isEmpty || !eventName.isEmpty {
                    handleEvent(name: eventName.isEmpty ? "message" : eventName, data: dataLines.joined(separator: "\n"))
                }
                eventName = ""
                dataLines.removeAll()
            } else if text.hasPrefix(":") {
                continue // comment / ping
            } else if text.hasPrefix("event:") {
                eventName = String(text.dropFirst(6)).trimmingCharacters(in: .whitespaces)
            } else if text.hasPrefix("data:") {
                var value = String(text.dropFirst(5))
                if value.hasPrefix(" ") { value.removeFirst() }
                dataLines.append(value)
            }
        }
    }

    private func handleEvent(name: String, data: String) {
        switch name {
        case "connected":
            let obj = (try? JSONSerialization.jsonObject(with: Data(data.utf8))) as? [String: Any]
            guard let id = obj?["client_id"] as? String, !id.isEmpty else { return }
            clientID = id
            isConnected = true
            if let base = connectedBase { BridgeRouteCache.shared.value = base }
            logState(online: true)
            postStatus()
        case "speak":
            handleSpeak(data)
        default:
            break
        }
    }

    private func markDisconnected() {
        let wasConnected = isConnected
        isConnected = false
        clientID = nil
        if wasConnected || lastLoggedOnline == nil {
            logState(online: false)
        }
    }

    private func logState(online: Bool) {
        guard lastLoggedOnline != online else { return }
        lastLoggedOnline = online
        if online {
            log.add("📡 Áudio proativo: conectado ao bridge (\(connectedBase?.host ?? "?"))")
        } else {
            log.add("📡 Áudio proativo: bridge offline, tentando de novo")
        }
    }

    // MARK: Speech

    private func handleSpeak(_ data: String) {
        guard let obj = (try? JSONSerialization.jsonObject(with: Data(data.utf8))) as? [String: Any],
              let rawText = obj["text"] as? String
        else { return }
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let voice = (obj["voice"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "pt-BR"
        let payloadOnlyBT = obj["only_if_bluetooth"] as? Bool ?? true
        let toggleOnlyBT = UserDefaults.standard.bool(forKey: Self.onlyBluetoothKey)

        // Live route check right before speaking.
        refreshRoute()
        let route = Self.currentRoute(glassesActive: glasses?.hasActiveDevice ?? false)
        if (toggleOnlyBT || payloadOnlyBT) && !route.bluetooth {
            log.add("🔇 Áudio proativo ignorado (sem fone/óculos Bluetooth)")
            return
        }
        // Prefer the active realtime voice session so the reply is spoken in GPT-Live's / Grok Voice's
        // own voice and stays in the conversation context. iOS TTS is only the fallback.
        let preview = text.count > 60 ? String(text.prefix(59)) + "…" : text
        if openAI?.relayBackendMessage(text) == true {
            log.add("🗣️ [GPT-Live] Resposta do backend apresentada na voz da sessão: \(preview)")
            return
        }
        if grok?.relayBackendMessage(text) == true {
            log.add("🗣️ [Grok Voice] Resposta do backend apresentada na voz da sessão: \(preview)")
            return
        }
        speak(text, language: voice)
    }

    private func speak(_ text: String, language: String) {
        let session = AVAudioSession.sharedInstance()
        let voiceRunning = isVoiceRunning
        if !voiceRunning, !didConfigureSession {
            // Grok Voice is not running: plain playback (A2DP is routed automatically), ducking others.
            // No Bluetooth HFP option here so we don't pull the glasses into a call-quality route.
            do {
                try session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
                try session.setActive(true, options: [])
                didConfigureSession = true
            } catch {
                log.add("⚠️ Áudio proativo: AVAudioSession \(error.localizedDescription)")
            }
        }
        // If Grok Voice is running, its .playAndRecord (HFP) session is left untouched.

        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = Self.bestVoice(for: language)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        pendingUtterances += 1
        let preview = text.count > 60 ? String(text.prefix(59)) + "…" : text
        log.add("🔊 Falando: \(preview)")
        synthesizer.speak(utterance)
    }

    fileprivate func utteranceEnded() {
        pendingUtterances = max(0, pendingUtterances - 1)
        guard pendingUtterances == 0, !synthesizer.isSpeaking, didConfigureSession else { return }
        didConfigureSession = false
        let voiceRunning = isVoiceRunning
        // Grok Voice may have taken the session over meanwhile; then leave it alone.
        guard !voiceRunning, AVAudioSession.sharedInstance().category == .playback else { return }
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }

    /// True while any realtime voice provider (Grok Voice or GPT-Live) owns the .playAndRecord session.
    private var isVoiceRunning: Bool {
        (grok?.isRunning ?? false) || (grok?.isConnecting ?? false)
            || (openAI?.isRunning ?? false) || (openAI?.isConnecting ?? false)
    }

    /// Prefers a premium/enhanced voice for the language when installed.
    private static func bestVoice(for language: String) -> AVSpeechSynthesisVoice? {
        let voices = AVSpeechSynthesisVoice.speechVoices().filter {
            $0.language.caseInsensitiveCompare(language) == .orderedSame
        }
        if let v = voices.first(where: { $0.quality == .premium }) ?? voices.first(where: { $0.quality == .enhanced }) {
            return v
        }
        return AVSpeechSynthesisVoice(language: language) ?? AVSpeechSynthesisVoice(language: "pt-BR")
    }

    // MARK: Route

    private struct RouteInfo {
        let bluetooth: Bool
        let glasses: Bool
        let name: String
    }

    private func refreshRoute() {
        let route = Self.currentRoute(glassesActive: glasses?.hasActiveDevice ?? false)
        if routeName != route.name { routeName = route.name }
        if isBluetoothAudio != route.bluetooth { isBluetoothAudio = route.bluetooth }
    }

    private static func currentRoute(glassesActive: Bool) -> RouteInfo {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        let btTypes: [AVAudioSession.Port] = [.bluetoothHFP, .bluetoothA2DP, .bluetoothLE]
        let bluetooth = outputs.contains { btTypes.contains($0.portType) }
        let markers = ["oakley", "meta", "ray-ban"]
        let namedGlasses = outputs.contains { port in
            let n = port.portName.lowercased()
            return markers.contains { n.contains($0) }
        }
        let name = outputs.map(\.portName).joined(separator: ", ")
        return RouteInfo(bluetooth: bluetooth, glasses: namedGlasses || glassesActive, name: name.isEmpty ? "—" : name)
    }

    // MARK: Bridge settings

    private struct ClientStatus: Encodable, Sendable {
        let client_id: String
        let bluetooth_connected: Bool
        let glasses_connected: Bool
        let route_name: String
        let only_if_bluetooth: Bool
    }

    private static func savedToken() -> String {
        (UserDefaults.standard.string(forKey: BridgeDefaults.tokenKey) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Saved bridge URL (normalized). Empty if the user has not configured a bridge yet.
    private static func candidateBases() -> [URL] {
        let saved = UserDefaults.standard.string(forKey: BridgeDefaults.urlKey) ?? ""
        var list: [URL] = []
        for s in [saved] {
            let normalized = BridgeDefaults.normalize(s)
            guard let url = URL(string: normalized), let scheme = url.scheme,
                  ["http", "https"].contains(scheme), url.host != nil, !list.contains(url)
            else { continue }
            list.append(url)
        }
        return list
    }
}

extension ProactiveAudioManager: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in self?.utteranceEnded() }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in self?.utteranceEnded() }
    }
}
