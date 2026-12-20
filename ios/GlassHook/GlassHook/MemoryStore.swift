import Foundation

/// Bridge persistent memory (bridge v1.3.0): GET/POST /memory, DELETE /memory/<id>, DELETE /memory/recent.
/// Uses the same bridge URL / token as BrainStore (BridgeDefaults.savedClient(), header X-Bridge-Token).
@MainActor
final class MemoryStore: ObservableObject {
    static let shared = MemoryStore()

    @Published private(set) var facts: [MemoryFact] = []
    @Published private(set) var recentTurnsCount = 0
    @Published private(set) var isLoading = false
    @Published private(set) var lastError: String?

    private init() {}

    private var client: BridgeClient? { BridgeDefaults.savedClient() }

    func refresh() async {
        guard let client else {
            lastError = "Bridge not configured — set the Bridge URL in Settings."
            return
        }
        isLoading = true
        defer { isLoading = false }
        do {
            let r = try await client.memory()
            facts = r.facts ?? []
            recentTurnsCount = r.recent_turns_count ?? 0
            lastError = nil
        } catch {
            lastError = Self.describe(error)
        }
    }

    /// Saves a fact; returns true on success.
    @discardableResult
    func add(_ fact: String, category: String = "general") async -> Bool {
        let text = fact.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        guard let client else { lastError = "Bridge not configured"; return false }
        do {
            _ = try await client.addMemory(fact: text, category: category)
            AppLog.shared.add("🧠 Memory saved: \(text)")
            await refresh()
            return true
        } catch {
            lastError = Self.describe(error)
            return false
        }
    }

    func delete(_ fact: MemoryFact) async {
        guard let client else { lastError = "Bridge not configured"; return }
        facts.removeAll { $0.id == fact.id }  // optimistic
        do {
            try await client.deleteMemory(id: fact.id)
            AppLog.shared.add("🧠 Memory removed: \(fact.fact)")
        } catch {
            lastError = Self.describe(error)
        }
        await refresh()
    }

    func clearRecentTurns() async {
        guard let client else { lastError = "Bridge not configured"; return }
        do {
            let n = try await client.clearRecentTurns()
            AppLog.shared.add("🧠 Recent turns cleared (\(n))")
        } catch {
            lastError = Self.describe(error)
        }
        await refresh()
    }

    private static func describe(_ error: Error) -> String {
        if case let BridgeClient.BridgeError.http(code, _) = error, code == 404 {
            return "This bridge has no memory API (needs bridge 1.3.0)."
        }
        if BridgeClient.isNetworkError(error) {
            return "Bridge unreachable — check the Bridge in Settings."
        }
        return error.localizedDescription
    }
}
