import AVFoundation
import Foundation

/// Thin Sendable wrapper so the audio thread can push mic chunks straight to the socket.
final class RealtimeSocket: @unchecked Sendable {
    let task: URLSessionWebSocketTask

    init(task: URLSessionWebSocketTask) {
        self.task = task
    }

    func send(json object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8)
        else { return }
        task.send(.string(text)) { _ in }
    }

    func sendAudio(_ pcm16: Data) {
        send(json: ["type": "input_audio_buffer.append", "audio": pcm16.base64EncodedString()])
    }

    func close() {
        task.cancel(with: .normalClosure, reason: nil)
    }
}

/// xAI Grok Voice (speech-to-speech realtime) over WebSocket, with glasses-camera and backend-agent tools.
@MainActor
final class GrokRealtimeClient: ObservableObject {
    @Published private(set) var isRunning = false
    @Published private(set) var isConnecting = false
    @Published private(set) var status = "parado"

    var voice = "eve"

    private let glasses: GlassesManager
    private let log = AppLog.shared
    private var bridge: BridgeClient?
    private var socket: RealtimeSocket?
    private var audio: RealtimeAudioIO?
    private var receiveTask: Task<Void, Never>?
    private var lastVisionSummary = ""

    /// True from the user's start until an explicit stop (or a fatal error). While true, an
    /// unexpected WebSocket drop (e.g. Wi-Fi -> 5G when the glasses camera starts) triggers reconnect.
    private var shouldStayRunning = false
    private var reconnectTask: Task<Void, Never>?
    private var bridgeURLString: String?
    private var bridgeToken = ""
    /// Bumped whenever the socket is torn down, so tool calls from an old session are discarded.
    private var connectionGeneration = 0

    /// WebSocket session that tolerates brief interface transitions.
    private static let webSocketSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = true
        config.timeoutIntervalForRequest = 30
        return URLSession(configuration: config)
    }()

    /// Backoff between reconnect attempts (seconds).
    private static let reconnectDelays: [Double] = [1.5, 2.5, 4, 4, 4]

    // Tool-call bookkeeping: all outputs of one response are sent together, followed by one response.create.
    private var responseInFlight = false
    private var pendingTools = 0
    private var toolOutputs: [(callID: String, output: String)] = []

    init(glasses: GlassesManager) {
        self.glasses = glasses
    }

    /// System prompt for Grok Voice. Edit it to change language or persona.
    static let instructions = """
    You are a voice assistant running on the user's smart glasses. \
    Answer in the language the user speaks, naturally, briefly and directly (1 to 3 sentences), \
    because the reply is heard through the glasses speakers. \
    When the user asks about something they are looking at (e.g. "what is this?", "read this to me", \
    "how much does it cost?", "what place is this?"), call the inspect_view tool with a focused question; \
    never make up what is in the image. \
    When the user asks to perform an action, routine, automation, message, reminder or task \
    handled by the backend agent, call grokbot_action with a clear command and the relevant context \
    (include what was seen, if helpful). If the tool result has a reply (e.g. from Home Assistant), \
    the action already ran: tell the user that reply briefly and do not say it is in progress. \
    Otherwise briefly confirm it was received and is in progress. \
    If a tool fails, explain the problem in one sentence.
    """

    /// Base prompt plus the brains discovered from the bridge (empty on older bridges).
    static func instructionsWithBrains() -> String {
        let brains = BrainStore.shared.promptContext()
        guard !brains.isEmpty else { return instructions }
        return instructions + "\n\n" + brains + "\n"
            + "When calling grokbot_action and the user named a brain, pass its id in the brain argument."
    }

    // MARK: Lifecycle

    func toggle(bridge: BridgeClient?) async {
        if isRunning || isConnecting || shouldStayRunning {
            stop(reason: "parado pelo usuário")
        } else {
            await start(bridge: bridge)
        }
    }

    func start(bridge: BridgeClient?) async {
        guard !isRunning, !isConnecting, !shouldStayRunning else { return }
        guard let bridge else {
            log.add("⚠️ URL da bridge inválida")
            return
        }
        isConnecting = true
        status = "conectando…"
        defer { isConnecting = false }

        guard await AudioSessionHelper.requestMicrophonePermission() else {
            log.add("⚠️ Permissão de microfone negada")
            status = "sem microfone"
            return
        }

        bridgeURLString = bridge.baseURL.absoluteString
        bridgeToken = bridge.token
        shouldStayRunning = true

        do {
            try await openConnection(bridge: bridge)
        } catch let failure as ConnectFailure {
            switch failure {
            case let .session(message):
                log.add("⚠️ /session: \(message)")
                shouldStayRunning = false
                status = "erro na sessão"
            case let .audio(message):
                log.add("⚠️ Áudio: \(message)")
                shouldStayRunning = false
                stop(reason: "erro de áudio")
            case .cancelled:
                shouldStayRunning = false
            }
        } catch {
            log.add("⚠️ Conexão: \(error.localizedDescription)")
            shouldStayRunning = false
            status = "erro na sessão"
        }
    }

    private enum ConnectFailure: Error {
        case session(String)
        case audio(String)
        case cancelled
    }

    /// POST /session (with bridge fallback) + new WebSocket + session.update + (re)start audio.
    private func openConnection(bridge: BridgeClient) async throws {
        let secret: String
        let wsURL: URL
        do {
            (secret, wsURL) = try await bridge.createSession()
        } catch {
            throw ConnectFailure.session(error.localizedDescription)
        }
        guard shouldStayRunning else { throw ConnectFailure.cancelled }
        self.bridge = bridge

        do {
            log.add("🎧 " + (try AudioSessionHelper.configureForGlassesHFP()))
            log.add(AudioSessionHelper.routeDescription())
        } catch {
            log.add("⚠️ AVAudioSession: \(error.localizedDescription)")
        }

        var request = URLRequest(url: wsURL)
        request.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
        let task = Self.webSocketSession.webSocketTask(with: request)
        task.maximumMessageSize = 16 * 1024 * 1024
        let socket = RealtimeSocket(task: task)
        self.socket = socket
        task.resume()
        receiveTask = Task { [weak self] in await self?.receiveLoop(task) }

        await BrainStore.shared.refresh(bridge: bridge)
        guard shouldStayRunning else { throw ConnectFailure.cancelled }
        socket.send(json: sessionUpdate())

        let audio = RealtimeAudioIO()
        do {
            try audio.start { chunk in socket.sendAudio(chunk) }
        } catch {
            socket.close()
            self.socket = nil
            receiveTask?.cancel()
            receiveTask = nil
            throw ConnectFailure.audio(error.localizedDescription)
        }
        self.audio = audio
        responseInFlight = false
        pendingTools = 0
        toolOutputs = []
        backendRelayNeedsResponse = false
        isRunning = true
        status = "ouvindo"
        log.add("🟢 Grok Voice conectado (\(wsURL.host() ?? "xAI"))")
    }

    func stop(reason: String) {
        // Any stop ends the "stay running" intent; only an unexpected drop reconnects,
        // and that path never calls stop().
        shouldStayRunning = false
        reconnectTask?.cancel()
        reconnectTask = nil
        isConnecting = false
        tearDownConnection()
        if isRunning || isConnecting {
            log.add("🔴 Grok Voice: \(reason)")
        }
        finalizeAssistantTranscript()
        isRunning = false
        status = "parado"
        AudioSessionHelper.deactivate()
    }

    /// Closes the socket and audio engine without changing the running intent or the audio session.
    private func tearDownConnection() {
        connectionGeneration += 1
        receiveTask?.cancel()
        receiveTask = nil
        audio?.stop()
        audio = nil
        socket?.close()
        socket = nil
        responseInFlight = false
        pendingTools = 0
        toolOutputs.removeAll()
        backendRelayNeedsResponse = false
    }

    // MARK: Reconnect

    /// The socket dropped unexpectedly. If the user still wants voice, reconnect with backoff.
    private func handleSocketDrop(_ error: Error, task: URLSessionWebSocketTask) {
        guard socket?.task === task else { return }  // stale loop from an older socket
        guard shouldStayRunning else {
            if isRunning { stop(reason: "conexão encerrada") }
            return
        }
        guard reconnectTask == nil else { return }
        log.add("⚠️ WebSocket: \(error.localizedDescription)")
        tearDownConnection()
        finalizeAssistantTranscript()
        isRunning = true
        isConnecting = true
        status = "reconectando…"
        reconnectTask = Task { [weak self] in await self?.reconnectLoop() }
    }

    private func reconnectLoop() async {
        let delays = Self.reconnectDelays
        for (index, delay) in delays.enumerated() {
            log.add("🔄 Reconectando Grok Voice após troca de rede… (tentativa \(index + 1)/\(delays.count))")
            try? await Task.sleep(for: .seconds(delay))
            if Task.isCancelled || !shouldStayRunning { return }

            // Rebuild the client from the saved URL so the Tailscale/LAN fallback is re-evaluated.
            let bridge = bridgeURLString.flatMap { BridgeClient(urlString: $0, token: bridgeToken) }
                ?? BridgeDefaults.savedClient()
            guard let bridge else {
                log.add("⚠️ URL da bridge inválida")
                break
            }
            do {
                try await openConnection(bridge: bridge)
            } catch let failure as ConnectFailure {
                if case .cancelled = failure { return }
                tearDownConnection()
                continue
            } catch {
                tearDownConnection()
                continue
            }
            if Task.isCancelled || !shouldStayRunning {
                tearDownConnection()
                return
            }
            reconnectTask = nil
            isConnecting = false
            log.add("🔁 Grok Voice reconectado")
            return
        }
        guard shouldStayRunning, !Task.isCancelled else { return }
        reconnectTask = nil
        log.add("⚠️ Não foi possível reconectar o Grok Voice após \(delays.count) tentativas")
        stop(reason: "falha ao reconectar")
    }

    private func sessionUpdate() -> [String: Any] {
        let pcm: [String: Any] = ["type": "audio/pcm", "rate": Int(RealtimeAudioIO.sampleRate)]
        return [
            "type": "session.update",
            "session": [
                "voice": voice,
                "instructions": Self.instructionsWithBrains(),
                "turn_detection": ["type": "server_vad"],
                "audio": [
                    "input": [
                        "format": pcm,
                        "transcription": ["language_hint": "pt-BR"],
                    ],
                    "output": ["format": pcm],
                ],
                "tools": [
                    [
                        "type": "function",
                        "name": "inspect_view",
                        "description": "Olha pela câmera dos óculos (último quadro ou foto) e responde a uma pergunta sobre o que o usuário está vendo agora.",
                        "parameters": [
                            "type": "object",
                            "properties": [
                                "question": [
                                    "type": "string",
                                    "description": "Pergunta objetiva sobre a imagem, em português.",
                                ],
                            ],
                            "required": ["question"],
                        ],
                    ],
                    [
                        "type": "function",
                        "name": "grokbot_action",
                        "description": "Dispara uma rotina/ação no agente de backend (mensagens, tarefas, automações, lembretes, casa inteligente). Agentes comuns retornam só a confirmação de recebimento; o Home Assistant executa na hora e retorna reply com o resultado.",
                        "parameters": [
                            "type": "object",
                            "properties": [
                                "command": [
                                    "type": "string",
                                    "description": "O que o agente de backend deve fazer, em linguagem natural.",
                                ],
                                "context": [
                                    "type": "string",
                                    "description": "Contexto adicional opcional (conversa, o que foi visto, etc.).",
                                ],
                                "brain": [
                                    "type": "string",
                                    "description": "Opcional: id do cérebro/brain de backend citado pelo usuário (veja a lista nas instruções). Omita para usar o cérebro selecionado no app.",
                                ],
                            ],
                            "required": ["command"],
                        ],
                    ],
                ],
            ] as [String: Any],
        ]
    }

    // MARK: Receive

    private func receiveLoop(_ task: URLSessionWebSocketTask) async {
        while !Task.isCancelled {
            let message: URLSessionWebSocketTask.Message
            do {
                message = try await task.receive()
            } catch {
                if !Task.isCancelled {
                    handleSocketDrop(error, task: task)
                }
                return
            }
            let data: Data? = switch message {
            case let .string(text): text.data(using: .utf8)
            case let .data(d): d
            @unknown default: nil
            }
            guard let data,
                  let event = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let type = event["type"] as? String
            else { continue }
            handle(type: type, event: event)
        }
    }

    private func handle(type: String, event: [String: Any]) {
        switch type {
        case "session.created", "session.updated":
            if type == "session.updated" { log.add("⚙️ Sessão configurada (voz \(voice), pt-BR)") }

        case "input_audio_buffer.speech_started":
            // Barge-in: user started talking, drop queued assistant audio.
            audio?.flushPlayback()
            finalizeAssistantTranscript()
            status = "ouvindo você…"

        case "input_audio_buffer.speech_stopped":
            status = "pensando…"

        case "conversation.item.input_audio_transcription.completed":
            if let text = (event["transcript"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !text.isEmpty {
                log.add("🗣️ Você: \(text)")
            }

        case "response.created":
            responseInFlight = true

        case "response.output_audio.delta", "response.audio.delta":
            if let b64 = event["delta"] as? String, let pcm = Data(base64Encoded: b64) {
                audio?.enqueuePCM16(pcm)
                status = "falando"
            }

        case "response.output_audio_transcript.delta", "response.audio_transcript.delta":
            if let delta = event["delta"] as? String {
                log.liveAssistant += delta
            }

        case "response.output_audio_transcript.done", "response.audio_transcript.done":
            finalizeAssistantTranscript(final: event["transcript"] as? String)

        case "response.function_call_arguments.done":
            guard let name = event["name"] as? String, let callID = event["call_id"] as? String else { return }
            let arguments = event["arguments"] as? String ?? "{}"
            runTool(name: name, callID: callID, arguments: arguments)

        case "response.done":
            responseInFlight = false
            if status == "falando" || status == "pensando…" { status = "ouvindo" }
            if let response = event["response"] as? [String: Any],
               let st = response["status"] as? String, st == "failed" {
                let details = (response["status_details"] as? [String: Any]).map { "\($0)" } ?? ""
                log.add("⚠️ Resposta falhou \(details)")
            }
            let sentToolOutputs = flushToolOutputsIfReady()
            if !sentToolOutputs { flushBackendRelayIfReady() }

        case "error":
            let error = event["error"] as? [String: Any]
            let message = error?["message"] as? String ?? event["message"] as? String ?? "erro desconhecido"
            log.add("⚠️ xAI: \(message)")

        default:
            break
        }
    }

    private func finalizeAssistantTranscript(final: String? = nil) {
        let text = (final ?? log.liveAssistant).trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { log.add("🤖 Grok: \(text)") }
        log.liveAssistant = ""
    }

    // MARK: Tools

    private func runTool(name: String, callID: String, arguments: String) {
        pendingTools += 1
        let generation = connectionGeneration
        let args = (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) as? [String: Any] ?? [:]
        let question = args["question"] as? String
        let command = args["command"] as? String
        let context = args["context"] as? String ?? ""
        let brain = args["brain"] as? String
        Task {
            let output: String
            switch name {
            case "inspect_view":
                output = await inspectView(question: question ?? "O que aparece nesta imagem?")
            case "grokbot_action":
                output = await grokbotAction(command: command ?? "", context: context, brain: brain)
            default:
                output = Self.json(["ok": false, "error": "ferramenta desconhecida: \(name)"])
            }
            // Drop results that belong to a socket that was torn down meanwhile (reconnect).
            guard generation == connectionGeneration else { return }
            toolOutputs.append((callID, output))
            pendingTools -= 1
            flushToolOutputsIfReady()
        }
    }

    private func inspectView(question: String) async -> String {
        log.add("👁️ inspect_view: \(question)")
        var frame = glasses.currentJPEG()
        if frame == nil {
            frame = await glasses.ensureCameraFrame()
        }
        guard let jpeg = frame else {
            return Self.json([
                "ok": false,
                "error": "Nenhuma imagem disponível dos óculos (a câmera não entregou quadro). Verifique se os óculos estão ligados e conectados.",
            ])
        }
        guard let bridge else { return Self.json(["ok": false, "error": "bridge não configurada"]) }
        do {
            let answer = try await bridge.vision(jpeg: jpeg, question: question)
            lastVisionSummary = answer
            log.add("👁️ Visão: \(answer)")
            return Self.json(["ok": true, "answer": answer])
        } catch {
            log.add("⚠️ Visão: \(error.localizedDescription)")
            return Self.json(["ok": false, "error": error.localizedDescription])
        }
    }

    private func grokbotAction(command: String, context: String, brain voiceBrain: String? = nil) async -> String {
        guard !command.isEmpty else { return Self.json(["ok": false, "error": "comando vazio"]) }
        log.add("🤖➡️ Agente: \(command)")
        guard let bridge else { return Self.json(["ok": false, "error": "bridge não configurada"]) }
        do {
            let brain = BrainStore.shared.brainForRequest(voice: voiceBrain)
            if let brain { log.add("🧠 Brain: \(brain)") }
            let result = try await bridge.grokbot(command: command, context: context, visionSummary: lastVisionSummary, brain: brain)
            log.add("🤖➡️ Agente respondeu HTTP \(result.status_code ?? 0)")
            if let reply = result.spokenReply {
                // Synchronous reply (Home Assistant, memory): the action already ran; hand the model the real result.
                let handled = result.handled ?? true
                let source = result.isHomeAssistant ? "Home Assistant" : "The backend"
                log.add("\(result.isHomeAssistant ? "🏠" : "🤖") \(handled ? "" : "(não executou) ")\(reply)")
                var message = handled
                    ? "Done. Tell the user this result briefly, in their language: " + reply
                    : "Not done. Tell the user, in their language, what " + source + " said: " + reply
                if result.continue_conversation == true {
                    message += " " + source + " asked a follow-up: ask the user, then send their answer with grokbot_action to the same brain."
                }
                return Self.json(["ok": result.ok, "handled": handled, "reply": reply, "message": message])
            }
            return Self.json([
                "ok": result.ok,
                "status_code": result.status_code ?? 0,
                "message": result.ok ? "Recebido pelo agente; execução em andamento." : (result.error ?? "falhou"),
            ])
        } catch {
            log.add("⚠️ Agente: \(error.localizedDescription)")
            return Self.json(["ok": false, "error": error.localizedDescription])
        }
    }

    /// True when a backend reply was added to the conversation while a response (or tool) was in
    /// flight; the matching response.create is sent once the current response finishes.
    private var backendRelayNeedsResponse = false

    /// Presents a backend /speak reply in the Grok Voice voice and keeps it in the conversation.
    /// Returns false when no live session can take it (caller then falls back to iOS TTS).
    func relayBackendMessage(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, shouldStayRunning, isRunning, let socket,
              socket.task.state == .running else { return false }
        let content = "[Backend reply — present this naturally and concisely to the user in the same language, "
            + "without reading this bracketed note]: " + trimmed
        socket.send(json: [
            "type": "conversation.item.create",
            "item": [
                "type": "message",
                "role": "user",
                "content": [["type": "input_text", "text": content]],
            ],
        ])
        if responseInFlight || pendingTools > 0 || !toolOutputs.isEmpty {
            // Don't collide with the current response / tool cycle; respond after response.done.
            backendRelayNeedsResponse = true
        } else {
            socket.send(json: ["type": "response.create"])
        }
        return true
    }

    private func flushBackendRelayIfReady() {
        guard backendRelayNeedsResponse, pendingTools == 0, !responseInFlight,
              toolOutputs.isEmpty, let socket else { return }
        backendRelayNeedsResponse = false
        socket.send(json: ["type": "response.create"])
    }

    /// Send every collected tool output, then exactly one response.create — only once the
    /// current response (and its audio) has finished and no tool is still running.
    @discardableResult
    private func flushToolOutputsIfReady() -> Bool {
        guard pendingTools == 0, !responseInFlight, !toolOutputs.isEmpty, let socket else { return false }
        for item in toolOutputs {
            socket.send(json: [
                "type": "conversation.item.create",
                "item": ["type": "function_call_output", "call_id": item.callID, "output": item.output],
            ])
        }
        toolOutputs.removeAll()
        socket.send(json: ["type": "response.create"])
        return true
    }

    private static func json(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8)
        else { return "{\"ok\":false}" }
        return text
    }
}
