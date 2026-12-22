import SwiftUI

/// 02 · Brain & Memory (Concept A · SV-3 Studio Light).
/// Brain list from GET /brains (BrainStore) + persistent memory from the bridge (MemoryStore).
struct BrainMemoryView: View {
    @ObservedObject private var brainStore = BrainStore.shared
    @ObservedObject private var memory = MemoryStore.shared

    @AppStorage("bridgeURL") private var bridgeURL = ""
    @AppStorage("bridgeToken") private var bridgeToken = ""

    @State private var newFact = ""
    @State private var isSaving = false
    @State private var refreshingBrains = false
    @FocusState private var addFieldFocused: Bool

    private let p = GlassHookTheme.p
    private var bridge: BridgeClient? { BridgeClient(urlString: bridgeURL, token: bridgeToken) }

    var body: some View {
        List {
            // MARK: Brain
            SectionTitle("Brain") {
                Button {
                    Task {
                        refreshingBrains = true
                        await brainStore.refresh(bridge: bridge)
                        refreshingBrains = false
                    }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(p.muted)
                        .rotationEffect(.degrees(refreshingBrains ? 180 : 0))
                }
                .buttonStyle(.borderless)
                .disabled(refreshingBrains)
                .accessibilityLabel("Refresh brains")
            }
            .studioRow(top: 8, bottom: 6)

            if brainStore.discoveryAvailable, !brainStore.brains.isEmpty {
                ForEach(brainStore.brains) { brain in
                    BrainRow(brain: brain, selected: isSelected(brain)) {
                        brainStore.select(brain.id)
                    }
                    .studioRow(top: 3, bottom: 3)
                }
            } else {
                BrainRow(brain: Brain(id: "", name: "Auto", description: "Routes automatically"),
                         selected: true) {}
                    .studioRow(top: 3, bottom: 3)
                Text("Brains unavailable — check the Bridge")
                    .font(GlassHookTheme.Typography.sans(12))
                    .foregroundStyle(p.muted)
                    .studioRow(top: 2, bottom: 2)
            }

            // MARK: Memory
            SectionTitle("Memory · \(memory.facts.count) \(memory.facts.count == 1 ? "fact" : "facts")") {
                if memory.isLoading {
                    ProgressView().controlSize(.mini)
                }
                Button {
                    addFieldFocused = true
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "plus").font(.system(size: 12, weight: .semibold))
                        Text("Add").font(GlassHookTheme.Typography.sans(13, weight: .medium))
                    }
                    .foregroundStyle(p.accent)
                }
                .buttonStyle(.borderless)
            }
            .studioRow(top: 22, bottom: 6)

            ForEach(memory.facts) { fact in
                FactRow(fact: fact) {
                    Task { await memory.delete(fact) }
                }
                .studioRow(top: 3, bottom: 3)
                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                    Button(role: .destructive) {
                        Task { await memory.delete(fact) }
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                }
            }

            if memory.facts.isEmpty, !memory.isLoading, memory.lastError == nil {
                Text("No memories yet.")
                    .font(GlassHookTheme.Typography.sans(13))
                    .foregroundStyle(p.muted)
                    .studioRow(top: 2, bottom: 2)
            }

            addField
                .studioRow(top: 10, bottom: 4)

            Text("Say \u{201C}Remember that\u{2026}\u{201D}")
                .font(GlassHookTheme.Typography.sans(12))
                .foregroundStyle(p.ink.opacity(0.8))
                .padding(.leading, 12)
                .studioRow(top: 2, bottom: 8)

            if let error = memory.lastError {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle")
                    Text(error)
                }
                .font(GlassHookTheme.Typography.sans(12))
                    .foregroundStyle(Color(hex: 0xB45309))
                    .studioRow(top: 4, bottom: 4)
            }

            recentTurnsRow
                .studioRow(top: 10, bottom: 24)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(p.bg.ignoresSafeArea())
        .environment(\.defaultMinListRowHeight, 1)
        .studioNavigationBar("Brain & Memory")
        .refreshable {
            await brainStore.refresh(bridge: bridge)
            await memory.refresh()
        }
        .task { await memory.refresh() }
    }

    /// Empty saved selection = Auto (first default brain).
    private func isSelected(_ brain: Brain) -> Bool {
        if brainStore.selectedID.isEmpty {
            return brain.isDefault || brain.id == brainStore.brains.first?.id
        }
        return brain.id == brainStore.selectedID
    }

    // MARK: Add a memory

    private var addField: some View {
        let shape = RoundedRectangle(cornerRadius: GlassHookTheme.Radius.md, style: .continuous)
        return HStack(spacing: 8) {
            TextField("Add a memory", text: $newFact, axis: .vertical)
                .font(GlassHookTheme.Typography.sans(14))
                .foregroundStyle(p.ink)
                .lineLimit(1...4)
                .focused($addFieldFocused)
                .submitLabel(.done)
                .onSubmit { save() }
            if !newFact.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button {
                    save()
                } label: {
                    if isSaving {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("Save")
                            .font(GlassHookTheme.Typography.sans(13, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(p.accent, in: Capsule())
                    }
                }
                .buttonStyle(.borderless)
                .disabled(isSaving)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .background(p.bg, in: shape)
        .overlay(shape.strokeBorder(addFieldFocused ? p.accentSecondary : p.border,
                                    lineWidth: GlassHookTheme.hairline))
    }

    private func save() {
        let text = newFact.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isSaving else { return }
        isSaving = true
        Task {
            if await memory.add(text, category: "general") {
                newFact = ""
                addFieldFocused = false
            }
            isSaving = false
        }
    }

    // MARK: Recent turns

    private var recentTurnsRow: some View {
        HStack(spacing: 6) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 12))
            Text("Recent turns (\(memory.recentTurnsCount))")
            Text("·")
            Button("Clear") {
                Task { await memory.clearRecentTurns() }
            }
            .buttonStyle(.borderless)
            .foregroundStyle(memory.recentTurnsCount == 0 ? p.muted : p.accent)
            .disabled(memory.recentTurnsCount == 0)
            Spacer()
        }
        .font(GlassHookTheme.Typography.sans(12))
        .foregroundStyle(p.muted)
    }
}

// MARK: - Rows

private struct BrainRow: View {
    let brain: Brain
    let selected: Bool
    let action: () -> Void

    var body: some View {
        let p = GlassHookTheme.p
        let shape = RoundedRectangle(cornerRadius: GlassHookTheme.Radius.md, style: .continuous)
        Button(action: action) {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .strokeBorder(selected ? p.accent : p.ink.opacity(0.85), lineWidth: 1.5)
                        .frame(width: 18, height: 18)
                    if selected {
                        Circle().fill(p.accent).frame(width: 8, height: 8)
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(brain.name)
                            .font(GlassHookTheme.Typography.sans(14, weight: .medium))
                            .foregroundStyle(p.ink)
                        if brain.isHomeAssistant {
                            Image(systemName: "house.fill")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(p.muted)
                                .accessibilityLabel("Home Assistant")
                        }
                    }
                    if !brain.description.isEmpty {
                        Text(brain.description)
                            .font(GlassHookTheme.Typography.sans(11))
                            .foregroundStyle(p.muted)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 8)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(p.accent)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, brain.description.isEmpty ? 11 : 8)
            .frame(minHeight: 42)
            .background(p.bg, in: shape)
            .overlay(shape.strokeBorder(p.border, lineWidth: GlassHookTheme.hairline))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct FactRow: View {
    let fact: MemoryFact
    let onDelete: () -> Void

    private var icon: String {
        switch (fact.category ?? "general").lowercased() {
        case "preference": "bookmark"
        case "project": "folder"
        case "person": "person"
        default: "lightbulb"
        }
    }

    var body: some View {
        let p = GlassHookTheme.p
        let shape = RoundedRectangle(cornerRadius: GlassHookTheme.Radius.md, style: .continuous)
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(p.ink)
                .frame(width: 18)
            Text(fact.fact)
                .font(GlassHookTheme.Typography.sans(13))
                .foregroundStyle(p.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: onDelete) {
                Image(systemName: "trash")
                    .font(.system(size: 13))
                    .foregroundStyle(p.muted)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Delete memory")
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .frame(minHeight: 40)
        .background(p.bg, in: shape)
        .overlay(shape.strokeBorder(p.border, lineWidth: GlassHookTheme.hairline))
    }
}

// MARK: - List row styling

private extension View {
    /// Card-style list row: no separators, clear background, 16 pt side insets.
    func studioRow(top: CGFloat, bottom: CGFloat) -> some View {
        listRowInsets(EdgeInsets(top: top, leading: 16, bottom: bottom, trailing: 16))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }
}
