import SwiftUI
import UIKit

struct ContentView: View {
    @ObservedObject var glasses: GlassesManager
    @ObservedObject var grok: GrokRealtimeClient
    @ObservedObject var openAI: OpenAILiveClient
    @ObservedObject var proactive: ProactiveAudioManager
    @ObservedObject private var log = AppLog.shared

    @AppStorage("bridgeURL") private var bridgeURL = ""
    @AppStorage("bridgeToken") private var bridgeToken = ""
    @AppStorage("autoStartVoice") private var autoStartVoice = true
    /// Voice provider: "grok" (Grok Voice, xAI WebSocket) or "openai" (GPT-Live-1.2, WebRTC + live video).
    @AppStorage("voiceProvider") private var voiceProvider = VoiceProvider.grok.rawValue
    @AppStorage(ProactiveAudioManager.onlyBluetoothKey) private var onlySpeakOnBluetooth = true
    @ObservedObject private var brainStore = BrainStore.shared
    @State private var testingBridge = false
    @State private var testingVision = false
    @State private var didAutoStartVoice = false

    private var bridge: BridgeClient? { BridgeClient(urlString: bridgeURL, token: bridgeToken) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    bridgeCard
                    glassesCard
                    grokCard
                    proactiveCard
                    logCard
                }
                .padding()
            }
            .navigationTitle("GlassHook")
            .navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
            .task {
                // Proactive audio runs regardless of Grok Voice.
                proactive.start()
                await brainStore.refresh(bridge: bridge)
                await autoStartVoiceIfNeeded()
            }
            .onChange(of: bridgeURL) { _, _ in
                Task { await brainStore.refresh(bridge: bridge) }
            }
            .onChange(of: onlySpeakOnBluetooth) { _, _ in proactive.postStatus() }
            .onChange(of: voiceProvider) { old, new in
                Task { await switchProvider(from: old, to: new) }
            }
        }
    }

    private var provider: VoiceProvider { VoiceProvider(rawValue: voiceProvider) ?? .grok }

    private var voiceIsRunning: Bool {
        switch provider {
        case .grok: grok.isRunning
        case .openai: openAI.isRunning
        }
    }

    private var voiceIsConnecting: Bool {
        switch provider {
        case .grok: grok.isConnecting
        case .openai: openAI.isConnecting
        }
    }

    private var voiceStatus: String {
        switch provider {
        case .grok: grok.status
        case .openai: openAI.status
        }
    }

    /// Starts the selected voice provider once per app launch when enabled and the bridge URL is configured.
    private func autoStartVoiceIfNeeded() async {
        guard autoStartVoice, !didAutoStartVoice else { return }
        didAutoStartVoice = true
        guard let bridge else { return }
        guard !grok.isRunning, !grok.isConnecting, !openAI.isRunning, !openAI.isConnecting else { return }
        log.add("🎙️ Auto-início do \(provider.title)…")
        switch provider {
        case .grok: await grok.start(bridge: bridge)
        case .openai: await openAI.start(bridge: bridge)
        }
    }

    private func toggleVoice() async {
        switch provider {
        case .grok: await grok.toggle(bridge: bridge)
        case .openai: await openAI.toggle(bridge: bridge)
        }
    }

    /// Switching providers stops whichever client is running cleanly; the new one is started only if
    /// the previous one was active (so the user keeps talking with the new provider).
    private func switchProvider(from old: String, to new: String) async {
        guard old != new else { return }
        let wasActive = grok.isRunning || grok.isConnecting || openAI.isRunning || openAI.isConnecting
        if grok.isRunning || grok.isConnecting { grok.stop(reason: "troca para GPT-Live-1.2") }
        if openAI.isRunning || openAI.isConnecting { openAI.stop(reason: "troca para Grok Voice") }
        log.add("🔀 Provedor de voz: \(provider.title)")
        guard wasActive, let bridge else { return }
        try? await Task.sleep(for: .milliseconds(400))  // let the audio session settle
        switch provider {
        case .grok: await grok.start(bridge: bridge)
        case .openai: await openAI.start(bridge: bridge)
        }
    }

    // MARK: Bridge

    private var bridgeCard: some View {
        Card(title: "Bridge", systemImage: "network") {
            TextField(BridgeDefaults.placeholderURL, text: $bridgeURL)
                .textFieldStyle(.roundedBorder)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField("Bridge token (opcional)", text: $bridgeToken)
                .textFieldStyle(.roundedBorder)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            HStack {
                Button {
                    Task { await testBridge() }
                } label: {
                    Label("Testar Bridge", systemImage: "stethoscope")
                }
                .disabled(testingBridge)
                Button {
                    Task { await testVision() }
                } label: {
                    Label("Testar Visão", systemImage: "eye")
                }
                .disabled(testingVision)
            }
            .buttonStyle(.bordered)
            if brainStore.discoveryAvailable, !brainStore.brains.isEmpty {
                Picker(selection: Binding(
                    get: { brainStore.selectedID },
                    set: { brainStore.select($0) }
                )) {
                    ForEach(brainStore.brains) { brain in
                        Text(brain.name).tag(brain.id)
                    }
                } label: {
                    Label("Cérebro", systemImage: "brain")
                }
                .pickerStyle(.menu)
                .font(.subheadline)
                if let selected = brainStore.brains.first(where: { $0.id == brainStore.selectedID }),
                   !selected.description.isEmpty {
                    Text(selected.description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: Glasses

    private var glassesCard: some View {
        Card(title: "Óculos Meta", systemImage: "eyeglasses") {
            StatusRow(label: "Registro", value: glasses.registrationText)
            StatusRow(label: "Dispositivos", value: "\(glasses.deviceCount)")
            StatusRow(label: "Sessão", value: glasses.sessionText)
            StatusRow(label: "Câmera", value: glasses.streamText)
            if let at = glasses.lastFrameAt {
                StatusRow(label: "Último quadro", value: at.formatted(date: .omitted, time: .standard))
            }

            HStack {
                Button {
                    Task { await glasses.pairOrConnect() }
                } label: {
                    Label("Parear / Conectar Óculos", systemImage: "link")
                }
                .buttonStyle(.borderedProminent)
                if glasses.isRegistered {
                    Button(role: .destructive) {
                        Task { await glasses.unregister() }
                    } label: {
                        Image(systemName: "link.badge.minus")
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Desparear")
                }
            }

            HStack {
                Button {
                    Task {
                        if glasses.isCameraActive { await glasses.stopCamera() } else { await glasses.startCamera() }
                    }
                } label: {
                    Label(glasses.isCameraActive ? "Parar câmera" : "Iniciar câmera",
                          systemImage: glasses.isCameraActive ? "video.slash" : "video")
                }
                .disabled(glasses.isBusy)
                Button {
                    glasses.capturePhoto()
                } label: {
                    Label("Tirar foto", systemImage: "camera")
                }
                .disabled(!glasses.isCameraActive)
            }
            .buttonStyle(.bordered)

            if let image = glasses.previewImage {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxHeight: 220)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            }
        }
    }

    // MARK: Voice (Grok Voice | GPT-Live-1.2)

    private var grokCard: some View {
        Card(title: provider == .grok ? "Grok Voice" : "GPT-Live-1.2 (vídeo ao vivo)",
             systemImage: provider == .grok ? "waveform" : "video.badge.waveform") {
            Picker("Provedor de voz", selection: $voiceProvider) {
                ForEach(VoiceProvider.allCases) { p in
                    Text(p.title).tag(p.rawValue)
                }
            }
            .pickerStyle(.segmented)
            StatusRow(label: "Status", value: voiceStatus)
            Toggle("Auto-iniciar ao abrir o app", isOn: $autoStartVoice)
                .font(.subheadline)
            Button {
                Task { await toggleVoice() }
            } label: {
                Label(voiceIsRunning || voiceIsConnecting ? "Parar \(provider.title)" : "Iniciar \(provider.title)",
                      systemImage: voiceIsRunning ? "stop.circle.fill" : "mic.circle.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(voiceIsRunning ? .red : .accentColor)
            .disabled(voiceIsConnecting && !voiceIsRunning)  // allow "Parar" while reconnecting
            if provider == .openai, openAI.isRunning {
                Toggle(isOn: Binding(
                    get: { openAI.isSharingVideo },
                    set: { openAI.setVideoSharing($0) }
                )) {
                    Label("Compartilhar vídeo ao vivo", systemImage: "video.fill")
                }
                .font(.subheadline)
                if openAI.isSharingVideo, !glasses.isCameraActive {
                    Text("Câmera dos óculos parada — inicie a câmera para enviar vídeo.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if !log.liveAssistant.isEmpty {
                Text("🤖 \(log.liveAssistant)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Proactive audio

    private var proactiveCard: some View {
        Card(title: "Áudio proativo (bridge)", systemImage: "speaker.wave.2") {
            StatusRow(label: "Bridge", value: proactive.isConnected ? "🟢 conectado" : "🔴 offline")
            StatusRow(label: "Rota de áudio",
                      value: proactive.routeName + (proactive.isBluetoothAudio ? " (Bluetooth)" : ""))
            Toggle("Só falar com fone/óculos Bluetooth", isOn: $onlySpeakOnBluetooth)
                .font(.subheadline)
        }
    }

    // MARK: Log

    private var logCard: some View {
        Card(title: "Log / Transcrição", systemImage: "text.bubble") {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(log.entries) { entry in
                            Text("\(entry.time.formatted(date: .omitted, time: .standard))  \(entry.text)")
                                .font(.system(.footnote, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id(entry.id)
                        }
                    }
                }
                .frame(height: 320)
                .onChange(of: log.entries.last?.id) { _, last in
                    guard let last else { return }
                    withAnimation { proxy.scrollTo(last, anchor: .bottom) }
                }
            }
            Button("Limpar log", role: .destructive) { log.clear() }
                .font(.footnote)
        }
    }

    // MARK: Actions

    private func testBridge() async {
        guard let bridge else { log.add("⚠️ URL da bridge inválida"); return }
        testingBridge = true
        defer { testingBridge = false }
        do {
            let h = try await bridge.health()
            await brainStore.refresh(bridge: bridge)
            log.add("✅ Bridge OK — xAI key: \(h.has_xai_key == true ? "sim" : "NÃO"), "
                + "webhook secret: \(h.has_webhook_secret == true ? "sim" : "NÃO"), "
                + "OpenAI key: \(h.has_openai_key == true ? "sim" : "NÃO"), porta \(h.port ?? 0)"
                + (brainStore.discoveryAvailable ? ", cérebros: \(brainStore.brains.count)" : ""))
        } catch {
            log.add("⚠️ Bridge: \(error.localizedDescription)")
        }
    }

    private func testVision() async {
        guard let bridge else { log.add("⚠️ URL da bridge inválida"); return }
        testingVision = true
        defer { testingVision = false }
        let frame = glasses.currentJPEG()
        guard let jpeg = frame ?? Self.sampleJPEG() else { return }
        log.add("👁️ Testando visão com \(frame == nil ? "imagem de teste gerada" : "último quadro dos óculos")…")
        do {
            let answer = try await bridge.vision(jpeg: jpeg, question: "O que você vê nesta imagem? Responda em uma frase.")
            log.add("👁️ \(answer)")
        } catch {
            log.add("⚠️ Visão: \(error.localizedDescription)")
        }
    }

    /// Tiny generated JPEG used when no glasses frame is available.
    private static func sampleJPEG() -> Data? {
        let size = CGSize(width: 160, height: 120)
        let image = UIGraphicsImageRenderer(size: size).image { ctx in
            UIColor.systemOrange.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            UIColor.systemBlue.setFill()
            ctx.cgContext.fillEllipse(in: CGRect(x: 50, y: 30, width: 60, height: 60))
            let text = "TESTE" as NSString
            text.draw(at: CGPoint(x: 52, y: 95), withAttributes: [
                .font: UIFont.boldSystemFont(ofSize: 16),
                .foregroundColor: UIColor.white,
            ])
        }
        return image.jpegData(compressionQuality: 0.8)
    }
}

// MARK: - Voice provider

enum VoiceProvider: String, CaseIterable, Identifiable {
    case grok
    case openai

    var id: String { rawValue }

    var title: String {
        switch self {
        case .grok: "Grok Voice"
        case .openai: "GPT-Live-1.2"
        }
    }
}

// MARK: - Small views

private struct Card<Content: View>: View {
    let title: String
    let systemImage: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: systemImage)
                .font(.headline)
            content
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14))
    }
}

private struct StatusRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(value).multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
    }
}
