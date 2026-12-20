import SwiftUI
import UIKit

/// 03 · Transcript & Settings (Concept A · SV-3 Studio Light).
struct TranscriptSettingsView: View {
    @ObservedObject var glasses: GlassesManager
    @ObservedObject var grok: GrokRealtimeClient
    @ObservedObject var openAI: OpenAILiveClient
    @ObservedObject var proactive: ProactiveAudioManager
    @ObservedObject private var log = AppLog.shared
    @ObservedObject private var brainStore = BrainStore.shared

    @AppStorage("bridgeURL") private var bridgeURL = ""
    @AppStorage("bridgeToken") private var bridgeToken = ""
    @AppStorage("autoStartVoice") private var autoStartVoice = true
    @AppStorage(ProactiveAudioManager.onlyBluetoothKey) private var onlySpeakOnBluetooth = true

    @State private var testingBridge = false
    @State private var testingVision = false
    @State private var copied = false

    private let p = GlassHookTheme.p
    private var bridge: BridgeClient? { BridgeClient(urlString: bridgeURL, token: bridgeToken) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                transcriptSection
                bridgeCard
                glassesCard
                preferencesCard
                Text("GlassHook \(GlassHookTheme.shortVersion) (\(GlassHookTheme.buildVersion))")
                    .font(GlassHookTheme.Typography.mono(11))
                    .foregroundStyle(p.muted)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 4)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(p.bg.ignoresSafeArea())
        .studioNavigationBar("Transcript")
    }

    // MARK: Transcript

    private var transcriptSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Spacer()
                Button {
                    UIPasteboard.general.string = log.entries
                        .map { "\($0.time.formatted(date: .omitted, time: .standard))  \($0.text)" }
                        .joined(separator: "\n")
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copied = false
                    }
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .disabled(log.entries.isEmpty)
                Button(role: .destructive) {
                    log.clear()
                } label: {
                    Label("Clear", systemImage: "trash")
                }
                .disabled(log.entries.isEmpty && log.liveAssistant.isEmpty)
            }
            .buttonStyle(ChipButtonStyle())

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        if log.entries.isEmpty, log.liveAssistant.isEmpty {
                            Text("No transcript yet. Start a session and talk.")
                                .font(GlassHookTheme.Typography.sans(13))
                                .foregroundStyle(p.muted)
                                .frame(maxWidth: .infinity, alignment: .center)
                                .padding(.vertical, 40)
                        }
                        ForEach(log.entries) { entry in
                            TranscriptRow(entry: entry)
                                .id(entry.id)
                        }
                        if !log.liveAssistant.isEmpty {
                            ChatBubble(text: log.liveAssistant, isUser: false, streaming: true)
                                .id("live")
                        }
                    }
                    .padding(.vertical, 4)
                }
                .frame(height: 340)
                .onAppear { scrollToBottom(proxy, animated: false) }
                .onChange(of: log.entries.last?.id) { _, _ in scrollToBottom(proxy, animated: true) }
                .onChange(of: log.liveAssistant) { _, _ in scrollToBottom(proxy, animated: false) }
            }
        }
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy, animated: Bool) {
        let target: AnyHashable? = !log.liveAssistant.isEmpty ? AnyHashable("live") : log.entries.last.map { AnyHashable($0.id) }
        guard let target else { return }
        if animated {
            withAnimation { proxy.scrollTo(target, anchor: .bottom) }
        } else {
            proxy.scrollTo(target, anchor: .bottom)
        }
    }

    // MARK: Bridge

    private var bridgeCard: some View {
        HairlineCard {
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle("Bridge")
                KeyValueRow(label: "Status", value: proactive.isConnected ? "Connected" : "Offline")
                VStack(alignment: .leading, spacing: 4) {
                    Text("Bridge URL").font(GlassHookTheme.Typography.sans(12)).foregroundStyle(p.muted)
                    TextField(BridgeDefaults.placeholderURL, text: $bridgeURL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .studioField()
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Bridge token").font(GlassHookTheme.Typography.sans(12)).foregroundStyle(p.muted)
                    SecureField("Optional", text: $bridgeToken)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .studioField()
                }
                KeyValueRow(label: "Proactive audio", value: proactive.isConnected ? "On" : "Off")
                HStack(spacing: 8) {
                    Button {
                        Task { await testBridge() }
                    } label: {
                        Label(testingBridge ? "Testing…" : "Test Bridge", systemImage: "stethoscope")
                    }
                    .disabled(testingBridge)
                    Button {
                        Task { await testVision() }
                    } label: {
                        Label(testingVision ? "Testing…" : "Test Vision", systemImage: "eye")
                    }
                    .disabled(testingVision)
                }
                .buttonStyle(HairlineButtonStyle(height: 36, fontSize: 13))
            }
        }
    }

    // MARK: Meta Glasses

    private var glassesCard: some View {
        HairlineCard {
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle("Meta Glasses")
                KeyValueRow(label: "Registration", value: glasses.registrationText)
                KeyValueRow(label: "Devices", value: "\(glasses.deviceCount)")
                KeyValueRow(label: "Session", value: glasses.sessionText)
                KeyValueRow(label: "Camera", value: glasses.streamText)
                if let at = glasses.lastFrameAt {
                    KeyValueRow(label: "Last frame", value: at.formatted(date: .omitted, time: .standard))
                }
                KeyValueRow(label: "Audio route",
                            value: proactive.routeName + (proactive.isBluetoothAudio ? " (Bluetooth)" : ""))
                HStack(spacing: 8) {
                    Button {
                        Task { await glasses.pairOrConnect() }
                    } label: {
                        Label("Pair / Connect Glasses", systemImage: "link")
                    }
                    .buttonStyle(HairlineButtonStyle(prominent: true, height: 36, fontSize: 13))
                    if glasses.isRegistered {
                        Button(role: .destructive) {
                            Task { await glasses.unregister() }
                        } label: {
                            Label("Unpair", systemImage: "link.badge.minus")
                        }
                        .buttonStyle(HairlineButtonStyle(height: 36, fontSize: 13))
                        .frame(maxWidth: 110)
                    }
                }
            }
        }
    }

    // MARK: Preferences

    private var preferencesCard: some View {
        HairlineCard(padding: 0) {
            VStack(spacing: 0) {
                toggleRow("Auto-start voice", isOn: $autoStartVoice)
                Hairline().padding(.leading, 16)
                toggleRow("Only speak on Bluetooth", isOn: $onlySpeakOnBluetooth)
                Hairline().padding(.leading, 16)
                toggleRow("Share live video", isOn: Binding(
                    get: { openAI.isSharingVideo },
                    set: { openAI.setVideoSharing($0) }
                ))
                .disabled(!openAI.isRunning)
                if openAI.isRunning, openAI.isSharingVideo, !glasses.isCameraActive {
                    Text("Glasses camera stopped — start the camera to send video.")
                        .font(GlassHookTheme.Typography.sans(11))
                        .foregroundStyle(p.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 10)
                } else if !openAI.isRunning {
                    Text("Available while a GPT-Live session is running.")
                        .font(GlassHookTheme.Typography.sans(11))
                        .foregroundStyle(p.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 10)
                }
            }
        }
    }

    private func toggleRow(_ title: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            Text(title)
                .font(GlassHookTheme.Typography.sans(14))
                .foregroundStyle(p.ink)
        }
        .tint(p.accent)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    // MARK: Actions (ported from the previous ContentView)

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

// MARK: - Transcript rows

/// Parses an AppLog line into a user bubble, an assistant bubble, or a muted system event.
private struct TranscriptRow: View {
    let entry: AppLog.Entry

    private enum Kind { case user(String), assistant(String), system }

    private var kind: Kind {
        let t = entry.text
        if let r = t.range(of: "🗣️ Você:") {
            return .user(t[r.upperBound...].trimmingCharacters(in: .whitespaces))
        }
        for marker in ["🤖 GPT-Live:", "🤖 Grok:"] {
            if let r = t.range(of: marker) {
                return .assistant(t[r.upperBound...].trimmingCharacters(in: .whitespaces))
            }
        }
        return .system
    }

    var body: some View {
        switch kind {
        case let .user(text):
            ChatBubble(text: text, isUser: true)
        case let .assistant(text):
            ChatBubble(text: text, isUser: false)
        case .system:
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(entry.time.formatted(date: .omitted, time: .standard))
                    .foregroundStyle(GlassHookTheme.p.muted.opacity(0.8))
                Text(entry.text)
                    .foregroundStyle(GlassHookTheme.p.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.system(size: 10.5, design: .monospaced))
            .textSelection(.enabled)
            .padding(.horizontal, 2)
        }
    }
}

private struct ChatBubble: View {
    let text: String
    let isUser: Bool
    var streaming = false

    var body: some View {
        let p = GlassHookTheme.p
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        HStack {
            if isUser { Spacer(minLength: 56) }
            Text(text)
                .font(GlassHookTheme.Typography.sans(14))
                .foregroundStyle(p.ink)
                .textSelection(.enabled)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(isUser ? p.fill : p.bg, in: shape)
                .overlay(shape.strokeBorder(isUser ? .clear : p.border, lineWidth: GlassHookTheme.hairline))
                .shadow(color: .black.opacity(isUser ? 0 : 0.03), radius: 2, y: 1)
                .opacity(streaming ? 0.75 : 1)
            if !isUser { Spacer(minLength: 56) }
        }
    }
}

// MARK: - Text field styling

private extension View {
    func studioField() -> some View {
        let shape = RoundedRectangle(cornerRadius: GlassHookTheme.Radius.sm, style: .continuous)
        return self
            .font(GlassHookTheme.Typography.sans(13))
            .foregroundStyle(GlassHookTheme.p.ink)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(GlassHookTheme.p.bg, in: shape)
            .overlay(shape.strokeBorder(GlassHookTheme.p.border, lineWidth: GlassHookTheme.hairline))
    }
}
