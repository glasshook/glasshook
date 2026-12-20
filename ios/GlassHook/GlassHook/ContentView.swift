import SwiftUI
import UIKit

/// Screens pushed from Live Session (no tab bar, like Concept A).
enum AppRoute: Hashable {
    case brainMemory
    case settings
}

/// Root: NavigationStack rooted at Live Session. Owns the app-lifetime behaviors
/// (startup, auto-start voice, provider switching, proactive status, brain refresh).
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
    @State private var didAutoStartVoice = false
    @State private var path: [AppRoute] = []

    private var bridge: BridgeClient? { BridgeClient(urlString: bridgeURL, token: bridgeToken) }

    var body: some View {
        NavigationStack(path: $path) {
            LiveSessionView(glasses: glasses, grok: grok, openAI: openAI, proactive: proactive)
                .navigationDestination(for: AppRoute.self) { route in
                    switch route {
                    case .brainMemory:
                        BrainMemoryView()
                    case .settings:
                        TranscriptSettingsView(glasses: glasses, grok: grok, openAI: openAI, proactive: proactive)
                    }
                }
        }
        .tint(GlassHookTheme.p.accent)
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

    private var provider: VoiceProvider { VoiceProvider(rawValue: voiceProvider) ?? .grok }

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

    /// Short label used by the Studio Light UI (provider switch, status line).
    var shortTitle: String {
        switch self {
        case .grok: "Grok Voice"
        case .openai: "GPT-Live"
        }
    }
}
