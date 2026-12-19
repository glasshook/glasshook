import AVFoundation

/// AVAudioSession setup for full-duplex voice through the glasses (Bluetooth HFP).
///
/// Mirrors the DAT sample (CameraAccess/AudioInputHandler): `.playAndRecord` with
/// `.allowBluetoothHFP` and the HFP port as preferred input. `.voiceChat` mode is used
/// (instead of the sample's `.videoRecording`) to get the system echo canceller, which
/// keeps Grok's own voice out of the server-side VAD.
enum AudioSessionHelper {
    static func requestMicrophonePermission() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    /// Configures and activates the session. Returns a human-readable description of the input route.
    @discardableResult
    static func configureForGlassesHFP(mode: AVAudioSession.Mode = .voiceChat) throws -> String {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: mode, options: [.allowBluetoothHFP, .mixWithOthers])
        try session.setActive(true, options: [])
        if let hfp = preferredHFPInput(in: session) {
            try session.setPreferredInput(hfp)
            return "Microfone: \(hfp.portName) (Bluetooth HFP\(isGlassesPort(hfp) ? ", óculos" : ""))"
        }
        let current = session.currentRoute.inputs.first?.portName ?? "microfone do iPhone"
        return "Microfone: \(current) — óculos (HFP) não encontrados como entrada"
    }

    static func deactivate() {
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }

    // MARK: Glasses HFP selection

    /// Port-name markers of the Meta glasses (case-insensitive).
    private static let glassesNameMarkers = ["oakley", "meta", "ray-ban", "rayban"]

    /// True when a Bluetooth HFP port looks like the Meta glasses (Oakley / Meta / Ray-Ban in its name).
    static func isGlassesPort(_ port: AVAudioSessionPortDescription) -> Bool {
        guard port.portType == .bluetoothHFP else { return false }
        let name = port.portName.lowercased()
        return glassesNameMarkers.contains { name.contains($0) }
    }

    /// Preferred HFP input: the glasses when present, else another HFP headset (non-AirPods first),
    /// else nil. Shared by Grok Voice and GPT-Live so both pick the same microphone.
    static func preferredHFPInput(in session: AVAudioSession = .sharedInstance()) -> AVAudioSessionPortDescription? {
        let hfp = session.availableInputs?.filter { $0.portType == .bluetoothHFP } ?? []
        if let glasses = hfp.first(where: isGlassesPort) { return glasses }
        return hfp.first(where: { !$0.portName.lowercased().contains("airpods") }) ?? hfp.first
    }

    /// True when the current route's input is the glasses' HFP microphone.
    static func isGlassesInputActive(in session: AVAudioSession = .sharedInstance()) -> Bool {
        session.currentRoute.inputs.contains(where: isGlassesPort)
    }

    /// "🎧 Rota áudio — entrada: <name (type)> · saída: <name (type)>" for the current route.
    static func routeDescription(in session: AVAudioSession = .sharedInstance()) -> String {
        func list(_ ports: [AVAudioSessionPortDescription]) -> String {
            ports.isEmpty ? "—" : ports.map { "\($0.portName) (\($0.portType.rawValue))" }.joined(separator: ", ")
        }
        let route = session.currentRoute
        return "🎧 Rota áudio — entrada: \(list(route.inputs)) · saída: \(list(route.outputs))"
    }

    /// Lists the available HFP inputs (helps diagnose which headset the system offers).
    static func availableHFPDescription(in session: AVAudioSession = .sharedInstance()) -> String {
        let hfp = session.availableInputs?.filter { $0.portType == .bluetoothHFP } ?? []
        return hfp.isEmpty ? "nenhuma" : hfp.map(\.portName).joined(separator: ", ")
    }
}

/// Mic capture (-> PCM16 24 kHz mono chunks) and playback (PCM16 24 kHz mono) on one AVAudioEngine.
/// Lives outside the main actor: the tap runs on the audio render thread.
final class RealtimeAudioIO: @unchecked Sendable {
    static let sampleRate: Double = 24_000

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let playbackFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: RealtimeAudioIO.sampleRate, channels: 1, interleaved: false
    )!
    private let wireFormat = AVAudioFormat(
        commonFormat: .pcmFormatInt16, sampleRate: RealtimeAudioIO.sampleRate, channels: 1, interleaved: true
    )!
    private var converter: AVAudioConverter?
    private var onChunk: (@Sendable (Data) -> Void)?

    enum AudioIOError: LocalizedError {
        case noInput
        case converterUnavailable
        var errorDescription: String? {
            switch self {
            case .noInput: "Nenhuma entrada de áudio disponível"
            case .converterUnavailable: "Não foi possível criar o conversor de áudio"
            }
        }
    }

    func start(onChunk: @escaping @Sendable (Data) -> Void) throws {
        self.onChunk = onChunk
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: playbackFormat)

        let input = engine.inputNode
        let inFormat = input.outputFormat(forBus: 0)
        guard inFormat.sampleRate > 0, inFormat.channelCount > 0 else { throw AudioIOError.noInput }
        guard let converter = AVAudioConverter(from: inFormat, to: wireFormat) else {
            throw AudioIOError.converterUnavailable
        }
        self.converter = converter

        // ~100 ms per chunk.
        let bufferSize = AVAudioFrameCount(inFormat.sampleRate / 10)
        input.installTap(onBus: 0, bufferSize: bufferSize, format: inFormat) { [self] buffer, _ in
            self.handleInput(buffer)
        }
        engine.prepare()
        try engine.start()
        player.play()
    }

    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        player.stop()
        engine.stop()
        onChunk = nil
        converter = nil
    }

    /// Queue PCM16 LE mono 24 kHz audio for playback.
    func enqueuePCM16(_ data: Data) {
        let frames = data.count / 2
        guard frames > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: playbackFormat, frameCapacity: AVAudioFrameCount(frames)),
              let dst = buffer.floatChannelData?[0]
        else { return }
        buffer.frameLength = AVAudioFrameCount(frames)
        data.withUnsafeBytes { raw in
            for i in 0..<frames {
                let sample = Int16(littleEndian: raw.loadUnaligned(fromByteOffset: i * 2, as: Int16.self))
                dst[i] = Float(sample) / 32768.0
            }
        }
        player.scheduleBuffer(buffer, completionHandler: nil)
        if engine.isRunning, !player.isPlaying { player.play() }
    }

    /// Barge-in: drop everything still queued for playback.
    func flushPlayback() {
        player.stop()
        if engine.isRunning { player.play() }
    }

    private func handleInput(_ buffer: AVAudioPCMBuffer) {
        guard let converter, let onChunk else { return }
        let ratio = wireFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio + 64)
        guard let out = AVAudioPCMBuffer(pcmFormat: wireFormat, frameCapacity: capacity) else { return }

        var consumed = false
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, inputStatus in
            if consumed {
                inputStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, error == nil, out.frameLength > 0, let channel = out.int16ChannelData?[0] else {
            return
        }
        onChunk(Data(bytes: channel, count: Int(out.frameLength) * MemoryLayout<Int16>.size))
    }
}
