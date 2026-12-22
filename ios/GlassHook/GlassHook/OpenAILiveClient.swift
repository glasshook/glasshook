import AVFoundation
import CoreMedia
import Foundation
import os
import VideoToolbox
import WebRTC

/// OpenAI Live API (gpt-live-1.2) over WebRTC: full-duplex audio + live video from the glasses camera.
///
/// - The SDP offer is exchanged through the GlassHook bridge (`POST /openai/session`), so the OpenAI key
///   never reaches the phone.
/// - Real-world actions arrive as `session.delegation.created`; the request text is rebuilt from the
///   input transcript, forwarded to the backend agent through the bridge, and the outcome is returned with
///   `session.commentary.append`.
/// - Public surface mirrors `GrokRealtimeClient` (isRunning / isConnecting / status / start / stop / toggle).
@MainActor
final class OpenAILiveClient: ObservableObject {
    @Published private(set) var isRunning = false
    @Published private(set) var isConnecting = false
    @Published private(set) var status = "parado"
    @Published private(set) var isSharingVideo = false

    /// OpenAI voice (bossa = PT-BR feminina, tempo = PT-BR masculina).
    var voice = "bossa"

    private let glasses: GlassesManager
    private let log = AppLog.shared

    // Connection state (one generation per peer connection).
    private var bridge: BridgeClient?
    private var peer: RTCPeerConnection?
    private var observer: LivePeerObserver?
    private var dataChannel: RTCDataChannel?
    private var audioTrack: RTCAudioTrack?
    private var videoTrack: RTCVideoTrack?
    private var videoSender: RTCRtpSender?
    private let feeder = LiveVideoFeeder()
    private var sessionID = ""
    private var connectionGeneration = 0
    private var sessionStarted = false
    private var disconnectCheck: Task<Void, Never>?

    /// True from the user's start until an explicit stop (or a fatal error). While true, an unexpected
    /// drop (ICE failure on Wi-Fi <-> 5G when the glasses camera starts) triggers reconnect.
    private var shouldStayRunning = false
    private var reconnectTask: Task<Void, Never>?
    private var bridgeURLString: String?
    private var bridgeToken = ""
    /// User preference for video sharing; re-applied after reconnects.
    private var wantsVideo = true

    private static let reconnectDelays: [Double] = [1.5, 2.5, 4, 4, 4]

    // Transcript bookkeeping (for logs and for rebuilding delegated requests).
    private var userPartial = ""
    private var lastUserTurn = ""
    private var lastUserTurnAt = Date.distantPast
    private var inputDeltas: [(at: Date, text: String)] = []
    private var history: [String] = []
    private var assistantIdleTask: Task<Void, Never>?
    private var userIdleTask: Task<Void, Never>?

    /// Shared factory; H.264 is preferred so the offer lists it first (OpenAI Live video).
    private static let factory: RTCPeerConnectionFactory = {
        RTCInitializeSSL()
        let encoder = RTCDefaultVideoEncoderFactory()
        if let h264 = RTCDefaultVideoEncoderFactory.supportedCodecs().first(where: { $0.name == "H264" }) {
            encoder.preferredCodec = h264
        }
        return RTCPeerConnectionFactory(encoderFactory: encoder, decoderFactory: RTCDefaultVideoDecoderFactory())
    }()

    /// WebRTC's audio session is touched only once GPT-Live is used, so Grok Voice is unaffected.
    private var didSetUpRTCAudio = false
    /// Our own RTCAudioSession activation (setActive(true) + audioSessionDidActivate) is outstanding.
    private var rtcSessionActive = false
    private var routeObserver: NSObjectProtocol?
    private var lastLoggedRoute = ""
    private var routeReapplyCount = 0
    private var lastRouteReapplyAt = Date.distantPast

    // Diagnostics (per connection).
    private var statsTask: Task<Void, Never>?
    private var didLogFirstInput = false

    // Camera retry when the glasses become active after a failed start (per GPT-Live session).
    private static let maxCameraRetries = 2
    private var cameraRetryCount = 0
    private var cameraRetryTask: Task<Void, Never>?

    init(glasses: GlassesManager) {
        self.glasses = glasses
        glasses.onActiveDeviceChanged = { [weak self] active in
            self?.glassesActiveDeviceChanged(active)
        }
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
        defer { isConnecting = reconnectTask != nil }

        guard await AudioSessionHelper.requestMicrophonePermission() else {
            log.add("⚠️ Permissão de microfone negada")
            status = "sem microfone"
            return
        }

        bridgeURLString = bridge.baseURL.absoluteString
        bridgeToken = bridge.token
        shouldStayRunning = true
        wantsVideo = true
        history.removeAll()
        inputDeltas.removeAll()
        userPartial = ""
        lastUserTurn = ""
        cameraRetryCount = 0
        routeReapplyCount = 0
        lastLoggedRoute = ""

        await startCameraIfPossible()
        guard shouldStayRunning else { return }

        do {
            try await openConnection(bridge: bridge)
        } catch {
            if shouldStayRunning {
                log.add("⚠️ GPT-Live: \(error.localizedDescription)")
                shouldStayRunning = false
                tearDownConnection()
                deactivateAudio()
                status = "erro na sessão"
            }
        }
    }

    /// Starts the glasses camera so live video works (bounded wait so a sleeping device doesn't block voice).
    private func startCameraIfPossible() async {
        guard glasses.isRegistered, glasses.hasActiveDevice || glasses.deviceCount > 0 else { return }
        guard !glasses.isCameraActive, !glasses.isBusy else { return }
        log.add("📷 GPT-Live: iniciando a câmera dos óculos para vídeo ao vivo…")
        let glasses = self.glasses
        Task { await glasses.startCamera() }
        // Give the camera (and the Wi-Fi -> 5G switch it may cause) a head start before ICE.
        let deadline = ContinuousClock.now + .seconds(8)
        try? await Task.sleep(for: .milliseconds(300))
        while ContinuousClock.now < deadline, glasses.isBusy, !glasses.isCameraActive, shouldStayRunning {
            try? await Task.sleep(for: .milliseconds(200))
        }
    }

    /// The glasses often wake up (DAT "Dispositivo ativo: sim") a few seconds after GPT-Live started the
    /// camera and failed ("dispositivos desligados"). Retry once per activation, at most twice per session.
    private func glassesActiveDeviceChanged(_ active: Bool) {
        guard active, shouldStayRunning, wantsVideo, glasses.isRegistered, !glasses.isCameraActive else { return }
        guard cameraRetryTask == nil, cameraRetryCount < Self.maxCameraRetries else { return }
        cameraRetryCount += 1
        let attempt = cameraRetryCount
        log.add("📷 GPT-Live: óculos ativos — tentando iniciar a câmera de novo (\(attempt)/\(Self.maxCameraRetries))")
        cameraRetryTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            guard let self else { return }
            defer { self.cameraRetryTask = nil }
            // A start already in flight (e.g. preview / inspect_view) gets a chance to finish first.
            let deadline = ContinuousClock.now + .seconds(10)
            while self.glasses.isBusy, ContinuousClock.now < deadline, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
            }
            guard !Task.isCancelled, self.shouldStayRunning, self.wantsVideo else { return }
            guard !self.glasses.isCameraActive else { return }
            guard !self.glasses.isBusy else { return }
            await self.glasses.startCamera()
            guard self.shouldStayRunning else { return }
            if self.glasses.isCameraActive {
                self.log.add("📷 GPT-Live: câmera iniciada após os óculos ficarem ativos")
                self.applyVideoSharing(notify: false)
            } else {
                self.log.add("⚠️ GPT-Live: câmera ainda indisponível (tentativa \(attempt)/\(Self.maxCameraRetries))")
            }
        }
    }

    func stop(reason: String) {
        let wasActive = isRunning || isConnecting || shouldStayRunning
        shouldStayRunning = false
        reconnectTask?.cancel()
        reconnectTask = nil
        cameraRetryTask?.cancel()
        cameraRetryTask = nil
        isConnecting = false
        finalizeUserTurn()
        finalizeAssistantTranscript()
        gracefulClose()
        if wasActive { log.add("🔴 GPT-Live: \(reason)") }
        isRunning = false
        isSharingVideo = false
        status = "parado"
        deactivateAudio()
    }

    /// Enables / disables live video from the glasses camera (sender track on/off; earlier frames stay
    /// in the model's history). Starts the camera when needed.
    func setVideoSharing(_ on: Bool) {
        wantsVideo = on
        applyVideoSharing(notify: true)
        if on, !glasses.isCameraActive, !glasses.isBusy, glasses.isRegistered {
            let glasses = self.glasses
            Task { await glasses.startCamera() }
        }
    }

    private func applyVideoSharing(notify: Bool) {
        let on = wantsVideo && peer != nil
        guard on != isSharingVideo || !notify else { return }
        videoSender?.track = on ? videoTrack : nil
        feeder.setEnabled(on)
        isSharingVideo = on
        guard notify, sessionStarted else { return }
        log.add(on ? "📹 Compartilhando vídeo ao vivo com o GPT-Live" : "📹 Vídeo ao vivo pausado")
        sendThinking(on
            ? "O usuário começou a compartilhar o vídeo ao vivo da câmera dos óculos. Você pode ver o que ele vê."
            : "O usuário parou de compartilhar o vídeo da câmera. Imagens anteriores são apenas histórico; não descreva a cena como atual.")
    }

    // MARK: Connection

    private enum LiveError: LocalizedError {
        case peerConnection
        case offer(String)
        case cancelled
        var errorDescription: String? {
            switch self {
            case .peerConnection: "não foi possível criar a conexão WebRTC"
            case let .offer(m): "oferta SDP: \(m)"
            case .cancelled: "cancelado"
            }
        }
    }

    private func openConnection(bridge: BridgeClient) async throws {
        connectionGeneration += 1
        let generation = connectionGeneration
        self.bridge = bridge
        sessionStarted = false

        configureAudio()

        let config = RTCConfiguration()
        config.sdpSemantics = .unifiedPlan
        config.bundlePolicy = .maxBundle
        config.continualGatheringPolicy = .gatherOnce
        config.iceServers = []
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        let observer = LivePeerObserver(generation: generation, owner: self)
        guard let pc = Self.factory.peerConnection(with: config, constraints: constraints, delegate: observer) else {
            throw LiveError.peerConnection
        }
        self.peer = pc
        self.observer = observer

        // Mic audio (sendrecv: the assistant's voice comes back on the same m-line).
        let audioSource = Self.factory.audioSource(with: RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil))
        let audioTrack = Self.factory.audioTrack(with: audioSource, trackId: "mic0")
        audioTrack.isEnabled = true
        pc.add(audioTrack, streamIds: ["glasshook"])
        self.audioTrack = audioTrack

        // Video: sendonly transceiver created BEFORE the offer, fed by our own capturer.
        let videoSource = Self.factory.videoSource()
        let capturer = RTCVideoCapturer(delegate: videoSource)
        let videoTrack = Self.factory.videoTrack(with: videoSource, trackId: "glasses0")
        let initDir = RTCRtpTransceiverInit()
        initDir.direction = .sendOnly
        initDir.streamIds = ["oakley"]
        let transceiver = pc.addTransceiver(with: videoTrack, init: initDir)
        self.videoTrack = videoTrack
        self.videoSender = transceiver?.sender
        feeder.attach(source: videoSource, capturer: capturer)
        let feeder = self.feeder
        glasses.onVideoSampleBuffer = { buffer in feeder.handle(buffer) }

        // Events channel, also created before the offer.
        let dcConfig = RTCDataChannelConfiguration()
        dcConfig.isOrdered = true
        guard let dc = pc.dataChannel(forLabel: "oai-events", configuration: dcConfig) else {
            throw LiveError.peerConnection
        }
        dc.delegate = observer
        self.dataChannel = dc

        // Offer -> local description -> wait for ICE gathering (≤10 s) -> bridge -> answer.
        let offerSDP = try await Self.makeOffer(pc)
        guard generation == connectionGeneration, shouldStayRunning else { throw LiveError.cancelled }
        try await Self.setLocal(pc, sdp: offerSDP)
        let gatherDeadline = ContinuousClock.now + .seconds(10)
        while pc.iceGatheringState != .complete, ContinuousClock.now < gatherDeadline {
            try? await Task.sleep(for: .milliseconds(100))
            guard generation == connectionGeneration, shouldStayRunning else { throw LiveError.cancelled }
        }
        guard let localSDP = pc.localDescription?.sdp else { throw LiveError.offer("sem descrição local") }
        let hasVideo = localSDP.contains("m=video")
        let hasH264 = localSDP.contains("H264")
        if !hasVideo || !hasH264 {
            log.add("⚠️ GPT-Live: oferta sem \(hasVideo ? "" : "m=video ")\(hasH264 ? "" : "H.264")")
        }

        let answer: (sdp: String, sessionId: String)
        do {
            await BrainStore.shared.refresh(bridge: bridge)
            let brainContext = BrainStore.shared.promptContext()
            answer = try await bridge.createOpenAISession(
                sdp: localSDP, voice: voice, withVideo: hasVideo,
                instructions: brainContext.isEmpty ? nil
                    : brainContext + "\nWhen the user names a brain, keep that name in the delegated request."
            )
        } catch {
            throw LiveError.offer("/openai/session: \(error.localizedDescription)")
        }
        guard generation == connectionGeneration, shouldStayRunning else { throw LiveError.cancelled }
        sessionID = answer.sessionId
        try await Self.setRemote(pc, sdp: answer.sdp)
        guard generation == connectionGeneration, shouldStayRunning else { throw LiveError.cancelled }

        isRunning = true
        status = "conectando mídia…"
        applyVideoSharing(notify: false)
        log.add("🟢 GPT-Live conectado (sessão \(sessionID.isEmpty ? "?" : String(sessionID.suffix(8))), voz \(voice), vídeo \(hasVideo ? "sim" : "não"))")
    }

    /// Closes the peer connection without changing the running intent or the audio session.
    private func tearDownConnection() {
        connectionGeneration += 1
        statsTask?.cancel()
        statsTask = nil
        disconnectCheck?.cancel()
        disconnectCheck = nil
        glasses.onVideoSampleBuffer = nil
        feeder.detach()
        dataChannel?.delegate = nil
        dataChannel?.close()
        peer?.close()
        peer = nil
        observer = nil
        dataChannel = nil
        audioTrack = nil
        videoTrack = nil
        videoSender = nil
        sessionStarted = false
        isSharingVideo = false
    }

    /// Stop path: `session.close`, keep the channel open until `session.closed` (≤15 s), then close.
    private func gracefulClose() {
        guard let pc = peer else { tearDownConnection(); return }
        let dc = dataChannel
        let observer = self.observer
        let startedSession = sessionStarted
        // Detach from this client right away (new sessions can start meanwhile).
        observer?.closing = true
        observer?.owner = nil
        glasses.onVideoSampleBuffer = nil
        feeder.detach()
        connectionGeneration += 1
        statsTask?.cancel()
        statsTask = nil
        disconnectCheck?.cancel()
        disconnectCheck = nil
        peer = nil
        self.observer = nil
        dataChannel = nil
        audioTrack = nil
        videoTrack = nil
        videoSender = nil
        sessionStarted = false
        isSharingVideo = false

        guard let dc, dc.readyState == .open, startedSession, let observer else {
            dc?.close()
            pc.close()
            return
        }
        Self.send(["type": "session.close"], on: dc)
        let box = PeerCloseBox(pc: pc, dc: dc, observer: observer)
        Task { @MainActor in
            let deadline = ContinuousClock.now + .seconds(15)
            while !observer.sawClosed, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(150))
            }
            if observer.sawClosed { AppLog.shared.add("⚪ GPT-Live: sessão encerrada (session.closed)") }
            box.close()
        }
    }

    // MARK: Audio session

    /// Manual-audio mode (kept on purpose: `isAudioEnabled = false` stops and uninitializes WebRTC's
    /// VoIP audio unit immediately, so Grok Voice's AVAudioEngine can take over right after a stop, even
    /// while the old peer connection is still closing gracefully).
    ///
    /// Sequence per GPT-Live session: category/mode/options -> activate -> preferred glasses HFP input
    /// -> `audioSessionDidActivate` (marks the session active and clears a stale interruption flag that
    /// would make WebRTC ignore audio-unit start requests) -> `isAudioEnabled = true`.
    private func configureAudio() {
        let rtc = RTCAudioSession.sharedInstance()
        let session = AVAudioSession.sharedInstance()
        if !didSetUpRTCAudio {
            // WebRTC re-applies its own "webRTC configuration" when its audio unit initializes; make it
            // match ours (default would drop .mixWithOthers).
            let webRTCConfig = RTCAudioSessionConfiguration.webRTC()
            webRTCConfig.category = AVAudioSession.Category.playAndRecord.rawValue
            webRTCConfig.mode = AVAudioSession.Mode.voiceChat.rawValue
            webRTCConfig.categoryOptions = [.allowBluetoothHFP, .mixWithOthers]
            RTCAudioSessionConfiguration.setWebRTC(webRTCConfig)
            rtc.useManualAudio = true
            rtc.isAudioEnabled = false
            didSetUpRTCAudio = true
        }
        rtc.lockForConfiguration()
        do {
            try rtc.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetoothHFP, .mixWithOthers])
            if rtcSessionActive {
                // Reconnect: already counted as active by RTCAudioSession; just make sure it's on.
                try session.setActive(true)
            } else {
                try rtc.setActive(true)
            }
        } catch {
            log.add("⚠️ RTCAudioSession: \(error.localizedDescription)")
        }
        let hfp = AudioSessionHelper.preferredHFPInput(in: session)
        if let hfp {
            do { try rtc.setPreferredInput(hfp) } catch {
                log.add("⚠️ setPreferredInput(\(hfp.portName)): \(error.localizedDescription)")
            }
        }
        rtc.unlockForConfiguration()

        if !rtcSessionActive {
            rtc.audioSessionDidActivate(session)
            rtcSessionActive = true
        }
        if let hfp {
            let kind = AudioSessionHelper.isGlassesPort(hfp) ? "óculos" : "outro fone — óculos não encontrados"
            log.add("🎧 Microfone: \(hfp.portName) (Bluetooth HFP, \(kind); HFP disponíveis: \(AudioSessionHelper.availableHFPDescription(in: session)))")
        } else {
            let current = session.currentRoute.inputs.first?.portName ?? "microfone do iPhone"
            log.add("🎧 Microfone: \(current) — óculos (HFP) não encontrados como entrada")
        }
        rtc.isAudioEnabled = true
        let route = AudioSessionHelper.routeDescription(in: session)
        lastLoggedRoute = route
        log.add(route)
        log.add("🎛️ WebRTC áudio: manual=\(rtc.useManualAudio ? "sim" : "não"), habilitado=\(rtc.isAudioEnabled ? "sim" : "não"), sessão ativa=\(rtc.isActive ? "sim" : "não")")
        startRouteObserver()
    }

    private func deactivateAudio() {
        stopRouteObserver()
        guard didSetUpRTCAudio else { return }
        let rtc = RTCAudioSession.sharedInstance()
        guard rtc.isAudioEnabled || rtc.isActive || rtcSessionActive else { return }
        // Stops and uninitializes WebRTC's VoIP audio unit (manual-audio mode).
        rtc.isAudioEnabled = false
        if rtcSessionActive {
            rtc.lockForConfiguration()
            try? rtc.setActive(false)
            rtc.unlockForConfiguration()
            // Balances audioSessionDidActivate and marks RTCAudioSession inactive, so WebRTC's own
            // (asynchronous) unconfigure can't deactivate a session Grok Voice has just taken over.
            rtc.audioSessionDidDeactivate(AVAudioSession.sharedInstance())
            rtcSessionActive = false
        }
        AudioSessionHelper.deactivate()
        log.add("🔇 GPT-Live: áudio WebRTC liberado")
    }

    // MARK: Route changes

    private func startRouteObserver() {
        guard routeObserver == nil else { return }
        routeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
        ) { [weak self] note in
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt) ?? 0
            MainActor.assumeIsolated { self?.audioRouteChanged(reasonRaw: reason) }
        }
    }

    private func stopRouteObserver() {
        if let routeObserver { NotificationCenter.default.removeObserver(routeObserver) }
        routeObserver = nil
    }

    /// Re-applies the glasses HFP microphone if the route moved away from it while they're available
    /// (rate-limited), and logs each new route.
    private func audioRouteChanged(reasonRaw: UInt) {
        guard shouldStayRunning, rtcSessionActive else { return }
        let session = AVAudioSession.sharedInstance()
        let reason = AVAudioSession.RouteChangeReason(rawValue: reasonRaw)
        if !AudioSessionHelper.isGlassesInputActive(in: session),
           let hfp = AudioSessionHelper.preferredHFPInput(in: session), AudioSessionHelper.isGlassesPort(hfp),
           routeReapplyCount < 6, Date().timeIntervalSince(lastRouteReapplyAt) > 2 {
            routeReapplyCount += 1
            lastRouteReapplyAt = Date()
            let rtc = RTCAudioSession.sharedInstance()
            rtc.lockForConfiguration()
            do {
                try rtc.setPreferredInput(hfp)
                log.add("🎧 GPT-Live: rota mudou (\(Self.describe(reason))) — reaplicando microfone dos óculos: \(hfp.portName)")
            } catch {
                log.add("⚠️ GPT-Live: não foi possível reaplicar o microfone dos óculos: \(error.localizedDescription)")
            }
            rtc.unlockForConfiguration()
        }
        let route = AudioSessionHelper.routeDescription(in: session)
        guard route != lastLoggedRoute else { return }
        lastLoggedRoute = route
        log.add("\(route) (mudança: \(Self.describe(reason)))")
    }

    private static func describe(_ reason: AVAudioSession.RouteChangeReason?) -> String {
        switch reason {
        case .newDeviceAvailable: "novo dispositivo"
        case .oldDeviceUnavailable: "dispositivo removido"
        case .categoryChange: "categoria"
        case .override: "override"
        case .wakeFromSleep: "despertar"
        case .noSuitableRouteForCategory: "sem rota adequada"
        case .routeConfigurationChange: "configuração"
        default: "outro"
        }
    }

    // MARK: Diagnostics

    /// Logs WebRTC audio counters right away and then every 5 s (6 snapshots per connection).
    private func startStatsDiagnostics() {
        statsTask?.cancel()
        let generation = connectionGeneration
        statsTask = Task { [weak self] in
            for index in 1...6 {
                if index > 1 { try? await Task.sleep(for: .seconds(5)) }
                guard !Task.isCancelled, let self, generation == self.connectionGeneration, let pc = self.peer else { return }
                Self.logAudioStats(pc, label: "\(index)/6", feederFrames: self.feeder.framesSent)
            }
        }
    }

    nonisolated private static func logAudioStats(_ pc: RTCPeerConnection, label: String, feederFrames: Int) {
        pc.statistics { report in
            let line = summarizeAudioStats(report, feederFrames: feederFrames)
            Task { @MainActor in AppLog.shared.add("📊 GPT-Live áudio [\(label)]: \(line)") }
        }
    }

    /// outbound-rtp / inbound-rtp / media-source (audio) + outbound-rtp (video) -> one compact line.
    nonisolated private static func summarizeAudioStats(_ report: RTCStatisticsReport, feederFrames: Int) -> String {
        func num(_ v: NSObject?) -> Double? { (v as? NSNumber)?.doubleValue }
        func int(_ v: NSObject?) -> String { num(v).map { String(Int($0)) } ?? "?" }
        func level(_ v: NSObject?) -> String { num(v).map { String(format: "%.3f", $0) } ?? "?" }
        var out = "enviado: sem RTP de áudio"
        var inb = "recebido: sem RTP de áudio"
        var mic = "mic nível ?"
        var video = "vídeo: sem RTP"
        for stat in report.statistics.values {
            let values = stat.values
            let kind = (values["kind"] as? String) ?? (values["mediaType"] as? String)
            if kind == "video" {
                if stat.type == "outbound-rtp" {
                    let fps = num(values["framesPerSecond"]).map { String(format: "%.1f", $0) } ?? "?"
                    var v = "vídeo: \(int(values["frameWidth"]))x\(int(values["frameHeight"])) \(fps) fps, enc \(int(values["framesEncoded"])), \(int(values["packetsSent"])) pkts / \(int(values["bytesSent"])) B"
                    if let lim = values["qualityLimitationReason"] as? String, lim != "none" { v += ", lim \(lim)" }
                    video = v
                }
                continue
            }
            guard kind == "audio" else { continue }
            switch stat.type {
            case "outbound-rtp":
                out = "enviado: \(int(values["packetsSent"])) pkts / \(int(values["bytesSent"])) B"
            case "inbound-rtp":
                inb = "recebido: \(int(values["packetsReceived"])) pkts / \(int(values["bytesReceived"])) B, nível \(level(values["audioLevel"]))"
            case "media-source":
                mic = "mic nível \(level(values["audioLevel"])) (energia \(level(values["totalAudioEnergy"])))"
            default:
                break
            }
        }
        return "\(out) · \(mic) · \(inb) · \(video), feeder \(feederFrames)"
    }

    // MARK: Peer / channel events (main actor, filtered by generation)

    fileprivate func peerStateChanged(_ state: RTCPeerConnectionState, generation: Int) {
        guard generation == connectionGeneration, shouldStayRunning else { return }
        switch state {
        case .connected:
            disconnectCheck?.cancel()
            disconnectCheck = nil
            if status == "conectando mídia…" || status == "reconectando…" { status = sessionStarted ? "ouvindo" : "aguardando sessão…" }
        case .disconnected:
            // Often transient; give ICE a few seconds before treating it as a drop.
            disconnectCheck?.cancel()
            disconnectCheck = Task { [weak self] in
                try? await Task.sleep(for: .seconds(6))
                guard !Task.isCancelled, let self, generation == self.connectionGeneration,
                      self.peer?.connectionState == .disconnected else { return }
                self.handleDrop("conexão WebRTC perdida")
            }
        case .failed:
            handleDrop("ICE/WebRTC falhou")
        case .closed:
            handleDrop("conexão WebRTC fechada")
        default:
            break
        }
    }

    fileprivate func channelStateChanged(_ state: RTCDataChannelState, generation: Int) {
        guard generation == connectionGeneration, shouldStayRunning else { return }
        if state == .open {
            log.add("🔌 GPT-Live: canal oai-events aberto")
        } else if state == .closed, isRunning {
            handleDrop("canal de eventos fechado")
        }
    }

    fileprivate func channelMessage(_ text: String, generation: Int) {
        guard generation == connectionGeneration,
              let data = text.data(using: .utf8),
              let event = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let type = event["type"] as? String
        else { return }
        handle(type: type, event: event)
    }

    // MARK: Reconnect

    private func handleDrop(_ why: String) {
        guard shouldStayRunning else { return }
        guard reconnectTask == nil else { return }
        log.add("⚠️ GPT-Live: \(why)")
        finalizeUserTurn()
        finalizeAssistantTranscript()
        tearDownConnection()
        isRunning = true
        isConnecting = true
        status = "reconectando…"
        reconnectTask = Task { [weak self] in await self?.reconnectLoop() }
    }

    private func reconnectLoop() async {
        let delays = Self.reconnectDelays
        for (index, delay) in delays.enumerated() {
            log.add("🔄 Reconectando GPT-Live… (tentativa \(index + 1)/\(delays.count))")
            try? await Task.sleep(for: .seconds(delay))
            if Task.isCancelled || !shouldStayRunning { return }
            let bridge = bridgeURLString.flatMap { BridgeClient(urlString: $0, token: bridgeToken) }
                ?? BridgeDefaults.savedClient()
            guard let bridge else {
                log.add("⚠️ URL da bridge inválida")
                break
            }
            do {
                try await openConnection(bridge: bridge)
            } catch {
                if Task.isCancelled || !shouldStayRunning { return }
                log.add("⚠️ GPT-Live (reconexão): \(error.localizedDescription)")
                tearDownConnection()
                continue
            }
            if Task.isCancelled || !shouldStayRunning {
                tearDownConnection()
                return
            }
            reconnectTask = nil
            isConnecting = false
            log.add("🔁 GPT-Live reconectado")
            return
        }
        guard shouldStayRunning, !Task.isCancelled else { return }
        reconnectTask = nil
        log.add("⚠️ Não foi possível reconectar o GPT-Live após \(delays.count) tentativas")
        stop(reason: "falha ao reconectar")
    }

    // MARK: Server events

    private func handle(type: String, event: [String: Any]) {
        switch type {
        case "session.started":
            sessionStarted = true
            status = "ouvindo"
            log.add("⚙️ GPT-Live: sessão iniciada (gpt-live-1.2, voz \(voice))")
            didLogFirstInput = false
            startStatsDiagnostics()
            if isSharingVideo {
                sendThinking("O vídeo ao vivo da câmera dos óculos está sendo compartilhado.")
            }

        case "session.input_transcript.delta":
            guard let delta = event["delta"] as? String, !delta.isEmpty else { return }
            if !didLogFirstInput {
                didLogFirstInput = true
                log.add("🎙️ GPT-Live: primeiro áudio do usuário transcrito")
                if let pc = peer { Self.logAudioStats(pc, label: "1ª fala", feederFrames: feeder.framesSent) }
            }
            if !log.liveAssistant.isEmpty { finalizeAssistantTranscript() }
            userPartial += delta
            inputDeltas.append((Date(), delta))
            pruneInputDeltas()
            status = "ouvindo você…"
            scheduleUserIdleFinalize()

        case "session.output_transcript.delta":
            guard let delta = event["delta"] as? String, !delta.isEmpty else { return }
            finalizeUserTurn()
            log.liveAssistant += delta
            status = "falando"
            scheduleAssistantIdleFinalize()

        case "session.delegation.created":
            let delegation = event["delegation"] as? [String: Any]
            guard let id = delegation?["id"] as? String, !id.isEmpty else { return }
            runDelegation(id: id)

        case "session.closed":
            finalizeAssistantTranscript()
            log.add("⚪ GPT-Live: sessão encerrada pelo servidor")
            if shouldStayRunning { handleDrop("sessão encerrada pelo servidor") }

        case "session.commentary.appended":
            log.add("🗣️ [GPT-Live] session.commentary.appended")

        case "error":
            let error = event["error"] as? [String: Any]
            let message = error?["message"] as? String ?? event["message"] as? String ?? "erro desconhecido"
            log.add("⚠️ OpenAI Live: \(message)")

        default:
            break
        }
    }

    private func pruneInputDeltas() {
        let cutoff = Date().addingTimeInterval(-60)
        inputDeltas.removeAll { $0.at < cutoff }
    }

    private func scheduleUserIdleFinalize() {
        userIdleTask?.cancel()
        userIdleTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled else { return }
            self?.finalizeUserTurn()
        }
    }

    private func scheduleAssistantIdleFinalize() {
        assistantIdleTask?.cancel()
        assistantIdleTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1800))
            guard !Task.isCancelled, let self else { return }
            self.finalizeAssistantTranscript()
            if self.status == "falando" { self.status = "ouvindo" }
        }
    }

    private func finalizeUserTurn() {
        userIdleTask?.cancel()
        userIdleTask = nil
        let text = userPartial.trimmingCharacters(in: .whitespacesAndNewlines)
        userPartial = ""
        guard !text.isEmpty else { return }
        lastUserTurn = text
        lastUserTurnAt = Date()
        appendHistory("User: \(text)")
        log.add("🗣️ Você: \(text)")
    }

    private func finalizeAssistantTranscript() {
        assistantIdleTask?.cancel()
        assistantIdleTask = nil
        let text = log.liveAssistant.trimmingCharacters(in: .whitespacesAndNewlines)
        log.liveAssistant = ""
        guard !text.isEmpty else { return }
        appendHistory("GPT-Live: \(text)")
        log.add("🤖 GPT-Live: \(text)")
    }

    private func appendHistory(_ line: String) {
        history.append(line)
        if history.count > 12 { history.removeFirst(history.count - 12) }
    }

    // MARK: Delegation -> backend agent

    /// The delegation event carries no utterance, so rebuild the request from the input transcript:
    /// what the user said since the last assistant turn, else their last turn, else the last ~30 s.
    private func delegatedRequestText() -> String {
        let pending = userPartial.trimmingCharacters(in: .whitespacesAndNewlines)
        if !pending.isEmpty { return pending }
        if !lastUserTurn.isEmpty, Date().timeIntervalSince(lastUserTurnAt) < 60 { return lastUserTurn }
        let cutoff = Date().addingTimeInterval(-30)
        return inputDeltas.filter { $0.at >= cutoff }.map(\.text).joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func runDelegation(id: String) {
        finalizeUserTurn()
        let command = delegatedRequestText()
        let context = history.suffix(8).joined(separator: "\n")
        let generation = connectionGeneration
        let visionSummary = isSharingVideo ? "Vídeo ao vivo da câmera dos óculos compartilhado com o GPT-Live." : ""
        log.add("🤖➡️ Delegação GPT-Live → agente: \(command.isEmpty ? "(sem transcrição)" : command)")
        guard !command.isEmpty else {
            sendCommentary(delegationID: id, content: "Não consegui entender o pedido para o backend. Peça para o usuário repetir o que deseja.")
            return
        }
        guard let bridge else {
            sendCommentary(delegationID: id, content: "A bridge não está configurada; a ação não foi executada.")
            return
        }
        Task {
            let content: String
            do {
                // GPT-Live delegation has no tool arguments: detect a brain named in the user's request.
                let brain = BrainStore.shared.brainForRequest(voice: BrainStore.shared.brainMentioned(in: command))
                if let brain { log.add("🧠 Brain: \(brain)") }
                let result = try await bridge.grokbot(command: command, context: context, visionSummary: visionSummary, brain: brain)
                log.add("🤖➡️ Agente respondeu HTTP \(result.status_code ?? 0)")
                if let reply = result.spokenReply {
                    // Synchronous reply (Home Assistant, memory): the action already ran, so say what it answered.
                    let handled = result.handled ?? true
                    let source = result.isHomeAssistant ? "O Home Assistant" : "O backend"
                    log.add("\(result.isHomeAssistant ? "🏠" : "🤖") \(handled ? "" : "(não executou) ")\(reply)")
                    var text = handled
                        ? "\(source) já executou o pedido e respondeu: \"\(Self.clip(reply, 400))\". Diga isso ao usuário, de forma breve e no idioma dele. Não diga que está em andamento."
                        : "\(source) não conseguiu fazer o pedido e respondeu: \"\(Self.clip(reply, 400))\". Explique isso ao usuário, de forma breve e no idioma dele."
                    if result.continue_conversation == true {
                        text += " \(source) fez uma pergunta de volta: faça essa pergunta ao usuário."
                    }
                    content = text
                } else {
                    content = result.ok
                        ? "O agente recebeu o pedido \"\(Self.clip(command, 200))\" e está executando agora. Ainda não há confirmação de conclusão; diga que está em andamento."
                        : "O agente não aceitou o pedido (\(result.error ?? "falhou")). A ação não foi executada."
                }
            } catch {
                log.add("⚠️ Agente: \(error.localizedDescription)")
                content = "Não consegui falar com o agente (\(Self.clip(error.localizedDescription, 120))). A ação não foi executada."
            }
            guard generation == connectionGeneration else { return }  // session was replaced
            sendCommentary(delegationID: id, content: content)
        }
    }

    /// Presents a backend `/speak` reply in the GPT-Live voice and keeps it in the session context.
    /// Returns false when no live session can take it (caller then falls back to iOS TTS).
    ///
    /// GPT-Live (gpt-live-1.2) has no `conversation.item.create` / `response.create`; the documented
    /// client event for "content the model should communicate to the user" is
    /// `session.commentary.append` (delegation_id null = general session context), the same event
    /// already used to return delegation results.
    func relayBackendMessage(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, shouldStayRunning, isRunning, sessionStarted,
              let dc = dataChannel, dc.readyState == .open else { return false }
        let content = "[Backend reply — present this naturally and concisely to the user in the same language, "
            + "without reading this bracketed note]: " + trimmed
        Self.send([
            "type": "session.commentary.append",
            "event_id": UUID().uuidString,
            "delegation_id": NSNull(),
            "content": Self.clip(content, 1500),
        ], on: dc)
        return true
    }

    private func sendCommentary(delegationID: String, content: String) {
        sendEvent([
            "type": "session.commentary.append",
            "event_id": UUID().uuidString,
            "delegation_id": delegationID,
            "content": Self.clip(content, 1500),
        ])
    }

    private func sendThinking(_ content: String) {
        sendEvent([
            "type": "session.thinking.append",
            "event_id": UUID().uuidString,
            "delegation_id": NSNull(),
            "content": Self.clip(content, 1500),
        ])
    }

    private func sendEvent(_ object: [String: Any]) {
        guard let dc = dataChannel, dc.readyState == .open else { return }
        Self.send(object, on: dc)
    }

    private static func send(_ object: [String: Any], on dc: RTCDataChannel) {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
        dc.sendData(RTCDataBuffer(data: data, isBinary: false))
    }

    private static func clip(_ s: String, _ n: Int) -> String {
        s.count <= n ? s : String(s.prefix(n - 1)) + "…"
    }

    // MARK: SDP helpers (continuations keep non-Sendable WebRTC objects off the actor boundary)

    private static func makeOffer(_ pc: RTCPeerConnection) async throws -> String {
        let constraints = RTCMediaConstraints(
            mandatoryConstraints: ["OfferToReceiveAudio": "true", "OfferToReceiveVideo": "false"],
            optionalConstraints: nil
        )
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<String, Error>) in
            pc.offer(for: constraints) { sdp, error in
                if let sdp { cont.resume(returning: sdp.sdp) } else {
                    cont.resume(throwing: LiveError.offer(error?.localizedDescription ?? "falhou"))
                }
            }
        }
    }

    private static func setLocal(_ pc: RTCPeerConnection, sdp: String) async throws {
        let desc = RTCSessionDescription(type: .offer, sdp: sdp)
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            pc.setLocalDescription(desc) { error in
                if let error { cont.resume(throwing: LiveError.offer(error.localizedDescription)) } else { cont.resume() }
            }
        }
    }

    private static func setRemote(_ pc: RTCPeerConnection, sdp: String) async throws {
        let desc = RTCSessionDescription(type: .answer, sdp: sdp)
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            pc.setRemoteDescription(desc) { error in
                if let error { cont.resume(throwing: LiveError.offer("resposta: \(error.localizedDescription)")) } else { cont.resume() }
            }
        }
    }
}

// MARK: - WebRTC delegate proxy

/// Receives WebRTC callbacks on WebRTC's threads and forwards plain values to the main actor.
private final class LivePeerObserver: NSObject, RTCPeerConnectionDelegate, RTCDataChannelDelegate, @unchecked Sendable {
    let generation: Int
    weak var owner: OpenAILiveClient?
    /// Set when the client stops: then only `session.closed` is watched for the graceful shutdown.
    var closing = false
    private let closedFlag = OSAllocatedUnfairLock(initialState: false)
    var sawClosed: Bool { closedFlag.withLock { $0 } }

    init(generation: Int, owner: OpenAILiveClient) {
        self.generation = generation
        self.owner = owner
    }

    private func onMain(_ body: @escaping @MainActor @Sendable (OpenAILiveClient) -> Void) {
        Task { @MainActor [weak self] in
            guard let self, let owner = self.owner else { return }
            body(owner)
        }
    }

    // RTCPeerConnectionDelegate
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {}

    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCPeerConnectionState) {
        let gen = generation
        onMain { $0.peerStateChanged(newState, generation: gen) }
    }

    // RTCDataChannelDelegate
    func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {
        let state = dataChannel.readyState
        let gen = generation
        onMain { $0.channelStateChanged(state, generation: gen) }
    }

    func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        guard let text = String(data: buffer.data, encoding: .utf8) else { return }
        if text.contains("\"session.closed\"") { closedFlag.withLock { $0 = true } }
        let gen = generation
        onMain { $0.channelMessage(text, generation: gen) }
    }
}

/// Keeps a closing peer connection alive until the graceful shutdown finishes.
private final class PeerCloseBox: @unchecked Sendable {
    private let pc: RTCPeerConnection
    private let dc: RTCDataChannel
    private let observer: LivePeerObserver

    init(pc: RTCPeerConnection, dc: RTCDataChannel, observer: LivePeerObserver) {
        self.pc = pc
        self.dc = dc
        self.observer = observer
    }

    func close() {
        dc.delegate = nil
        dc.close()
        pc.close()
        _ = observer
    }
}

// MARK: - Video feeder

/// Turns DAT camera sample buffers into WebRTC frames (≤ ~16 fps). Called on the DAT callback thread.
final class LiveVideoFeeder: @unchecked Sendable {
    private struct State {
        var source: RTCVideoSource?
        var capturer: RTCVideoCapturer?
        var enabled = false
        var lastSent: UInt64 = 0
        var transfer: VTPixelTransferSession?
        var pool: CVPixelBufferPool?
        var poolSize: (Int, Int) = (0, 0)
        var framesSent = 0
    }

    private let lock = OSAllocatedUnfairLock(uncheckedState: State())
    // ~16 fps cap: lets the glasses' 15 fps through despite timing jitter.
    private let minIntervalNs: UInt64 = 60_000_000
    private static let supportedFormats: Set<OSType> = Set(RTCCVPixelBuffer.supportedPixelFormats().map { $0.uint32Value })

    /// Total frames handed to WebRTC since launch (thread-safe).
    var framesSent: Int { lock.withLockUnchecked { $0.framesSent } }

    func attach(source: RTCVideoSource, capturer: RTCVideoCapturer) {
        lock.withLockUnchecked { s in
            s.source = source
            s.capturer = capturer
            s.lastSent = 0
        }
    }

    func detach() {
        lock.withLockUnchecked { s in
            s.source = nil
            s.capturer = nil
            s.enabled = false
        }
    }

    func setEnabled(_ on: Bool) {
        lock.withLockUnchecked { s in s.enabled = on }
    }

    func handle(_ sampleBuffer: CMSampleBuffer) {
        let now = DispatchTime.now().uptimeNanoseconds
        lock.withLockUnchecked { s in
            guard s.enabled, let source = s.source, let capturer = s.capturer else { return }
            guard now &- s.lastSent >= minIntervalNs else { return }
            guard let image = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
            let pixelBuffer: CVPixelBuffer
            if Self.supportedFormats.contains(CVPixelBufferGetPixelFormatType(image)) {
                pixelBuffer = image
            } else {
                guard let converted = Self.convertToBGRA(image, state: &s) else { return }
                pixelBuffer = converted
            }
            s.lastSent = now
            s.framesSent += 1
            let frame = RTCVideoFrame(
                buffer: RTCCVPixelBuffer(pixelBuffer: pixelBuffer),
                rotation: ._0,
                timeStampNs: Int64(now)
            )
            source.capturer(capturer, didCapture: frame)
        }
    }

    private static func convertToBGRA(_ src: CVPixelBuffer, state s: inout State) -> CVPixelBuffer? {
        let w = CVPixelBufferGetWidth(src)
        let h = CVPixelBufferGetHeight(src)
        if s.transfer == nil {
            var session: VTPixelTransferSession?
            guard VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &session) == noErr else { return nil }
            s.transfer = session
        }
        if s.pool == nil || s.poolSize != (w, h) {
            let attrs: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: w,
                kCVPixelBufferHeightKey as String: h,
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            ]
            var pool: CVPixelBufferPool?
            CVPixelBufferPoolCreate(nil, nil, attrs as CFDictionary, &pool)
            s.pool = pool
            s.poolSize = (w, h)
        }
        guard let pool = s.pool, let transfer = s.transfer else { return nil }
        var out: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out) == kCVReturnSuccess, let out else { return nil }
        guard VTPixelTransferSessionTransferImage(transfer, from: src, to: out) == noErr else { return nil }
        return out
    }
}
