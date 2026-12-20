import MWDATCore
import SwiftUI

@main
struct GlassHookApp: App {
    @StateObject private var glasses: GlassesManager
    @StateObject private var grok: GrokRealtimeClient
    @StateObject private var openAI: OpenAILiveClient
    @StateObject private var proactive: ProactiveAudioManager

    init() {
        let info = Bundle.main.infoDictionary
        let shortVersion = info?["CFBundleShortVersionString"] as? String ?? "?"
        let buildVersion = info?["CFBundleVersion"] as? String ?? "?"
        AppLog.shared.add("GlassHook \(shortVersion) (\(buildVersion))")
        let savedBridgeURL = UserDefaults.standard.string(forKey: BridgeDefaults.urlKey) ?? ""
        AppLog.shared.add(savedBridgeURL.isEmpty
            ? "🌐 Bridge URL: (não configurada — informe em Bridge)"
            : "🌐 Bridge URL: \(savedBridgeURL)")
        var configured = true
        do {
            try Wearables.configure()
        } catch {
            configured = false
            AppLog.shared.add("⚠️ Wearables.configure() falhou: \(error.localizedDescription)")
        }
        let glassesManager = GlassesManager(sdkConfigured: configured)
        _glasses = StateObject(wrappedValue: glassesManager)
        let grokClient = GrokRealtimeClient(glasses: glassesManager)
        _grok = StateObject(wrappedValue: grokClient)
        let openAIClient = OpenAILiveClient(glasses: glassesManager)
        _openAI = StateObject(wrappedValue: openAIClient)
        _proactive = StateObject(wrappedValue: ProactiveAudioManager(
            glasses: glassesManager, grok: grokClient, openAI: openAIClient
        ))
    }

    var body: some Scene {
        WindowGroup {
            ContentView(glasses: glasses, grok: grok, openAI: openAI, proactive: proactive)
                // Concept A · SV-3 Studio Light is light-first: same look in system dark mode.
                .preferredColorScheme(.light)
                .onOpenURL { url in
                    glasses.handleOpenURL(url)
                }
        }
    }
}

/// Shared, UI-visible log / transcript.
@MainActor
final class AppLog: ObservableObject {
    static let shared = AppLog()

    struct Entry: Identifiable, Equatable {
        let id = UUID()
        let time: Date
        let text: String
    }

    @Published private(set) var entries: [Entry] = []
    /// Assistant transcript being streamed right now (finalised into `entries` on done).
    @Published var liveAssistant: String = ""

    private let maxEntries = 500
    private static let iso = ISO8601DateFormatter()

    func add(_ text: String) {
        let now = Date()
        entries.append(Entry(time: now, text: text))
        if entries.count > maxEntries {
            entries.removeFirst(entries.count - maxEntries)
        }
        Self.mirrorToBridge(text, at: now)
    }

    /// Mirrors each log line to the bridge POST /log so it shows up in bridge.log on the bridge host.
    /// Reads the bridge URL/token saved by ContentView (@AppStorage "bridgeURL"/"bridgeToken").
    private static func mirrorToBridge(_ text: String, at date: Date) {
        guard let client = BridgeDefaults.savedClient() else { return }
        let ts = iso.string(from: date)
        Task.detached(priority: .utility) {
            await client.postLog(text, ts: ts)
        }
    }

    func clear() {
        entries.removeAll()
        liveAssistant = ""
    }
}
