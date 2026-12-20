import SwiftUI

/// 01 · Live Session (Concept A · SV-3 Studio Light).
struct LiveSessionView: View {
    @ObservedObject var glasses: GlassesManager
    @ObservedObject var grok: GrokRealtimeClient
    @ObservedObject var openAI: OpenAILiveClient
    @ObservedObject var proactive: ProactiveAudioManager
    @ObservedObject private var brainStore = BrainStore.shared

    @AppStorage("bridgeURL") private var bridgeURL = ""
    @AppStorage("bridgeToken") private var bridgeToken = ""
    @AppStorage("voiceProvider") private var voiceProvider = VoiceProvider.grok.rawValue

    private let p = GlassHookTheme.p
    private var bridge: BridgeClient? { BridgeClient(urlString: bridgeURL, token: bridgeToken) }
    private var provider: VoiceProvider { VoiceProvider(rawValue: voiceProvider) ?? .grok }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                topBar
                    .padding(.top, 6)
                glassesPill
                    .padding(.top, 14)
                hero
                    .padding(.top, 18)
                titleBlock
                    .padding(.top, 14)
                ProviderSwitch(selection: $voiceProvider)
                    .padding(.top, 18)
                brainChip
                    .padding(.top, 10)
                cameraCard
                    .padding(.top, 10)
                cameraControls
                    .padding(.top, 8)
                sessionButton
                    .padding(.top, 14)
                NavigationLink(value: AppRoute.settings) {
                    Text("Transcript")
                        .font(GlassHookTheme.Typography.sans(13, weight: .medium))
                        .foregroundStyle(p.accent)
                        .padding(.vertical, 8)
                }
                .padding(.top, 6)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
        }
        .background(p.bg.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
    }

    // MARK: Voice state

    private var isRunning: Bool { provider == .grok ? grok.isRunning : openAI.isRunning }
    private var isConnecting: Bool { provider == .grok ? grok.isConnecting : openAI.isConnecting }
    private var rawStatus: String { provider == .grok ? grok.status : openAI.status }

    /// "Listening" / "Speaking" / "Thinking…" / "Connecting…" / "Ready", or the client's error text.
    private var stateText: String {
        let s = rawStatus.lowercased()
        if s.contains("erro") || s.contains("sem microfone") || s.contains("falha") { return rawStatus }
        if isConnecting { return s.contains("reconect") ? "Reconnecting…" : "Connecting…" }
        if isRunning {
            if s.contains("falando") { return "Speaking" }
            if s.contains("pensando") { return "Thinking…" }
            return "Listening"
        }
        return "Ready"
    }

    private var isSpeaking: Bool { isRunning && rawStatus.lowercased().contains("falando") }

    private func toggleVoice() async {
        switch provider {
        case .grok: await grok.toggle(bridge: bridge)
        case .openai: await openAI.toggle(bridge: bridge)
        }
    }

    // MARK: Top bar

    private var topBar: some View {
        HStack(spacing: 10) {
            Image("LaunchMark")
                .resizable()
                .scaledToFit()
                .frame(width: 28, height: 28)
                .accessibilityHidden(true)
            Text("GlassHook")
                .font(GlassHookTheme.Typography.sans(22, weight: .semibold))
                .tracking(-0.3)
                .foregroundStyle(p.ink)
            Spacer()
            NavigationLink(value: AppRoute.settings) {
                Image(systemName: "gearshape")
                    .font(.system(size: 20, weight: .regular))
                    .foregroundStyle(p.ink)
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Settings")
        }
    }

    // MARK: Glasses status pill

    private var glassesConnected: Bool { glasses.isRegistered && glasses.deviceCount > 0 }

    private var glassesPill: some View {
        NavigationLink(value: AppRoute.settings) {
            LiveStatusPill("Oakley Meta · \(glassesConnected ? "Connected" : "Disconnected")",
                           live: glassesConnected, fullWidth: true)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens Meta Glasses settings")
    }

    // MARK: Hero (waveform + orb)

    private var hero: some View {
        let active = isRunning && !isConnecting
        return HStack(spacing: 10) {
            Waveform(active: active, speaking: isSpeaking, mirrored: true)
            Button {
                Task { await toggleVoice() }
            } label: {
                VoiceOrb(active: active, connecting: isConnecting)
            }
            .buttonStyle(.plain)
            .disabled(isConnecting && !isRunning)  // allow stopping while reconnecting
            .accessibilityLabel(isRunning || isConnecting ? "Stop session" : "Start session")
            Waveform(active: active, speaking: isSpeaking, mirrored: false)
        }
        .frame(height: 104)
    }

    private var titleBlock: some View {
        VStack(spacing: 4) {
            Text("Live Session")
                .font(GlassHookTheme.Typography.sans(20, weight: .semibold))
                .foregroundStyle(p.ink)
            Text("\(provider.shortTitle) · \(stateText)")
                .font(GlassHookTheme.Typography.sans(13))
                .foregroundStyle(p.muted)
                .lineLimit(2)
                .multilineTextAlignment(.center)
        }
    }

    // MARK: Brain chip

    private var brainName: String {
        guard brainStore.discoveryAvailable, !brainStore.selectedID.isEmpty,
              let b = brainStore.brains.first(where: { $0.id == brainStore.selectedID })
        else { return "Auto" }
        return b.name
    }

    private var brainChip: some View {
        HStack {
            NavigationLink(value: AppRoute.brainMemory) {
                HStack(spacing: 6) {
                    Image(systemName: "brain")
                        .font(.system(size: 12, weight: .regular))
                    Text("Brain: \(brainName)")
                        .font(GlassHookTheme.Typography.sans(12, weight: .medium))
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(p.muted)
                }
                .foregroundStyle(p.ink)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(p.bg, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(p.border, lineWidth: GlassHookTheme.hairline))
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens Brain & Memory")
            Spacer()
        }
    }

    // MARK: Camera

    private var cameraCard: some View {
        let shape = RoundedRectangle(cornerRadius: GlassHookTheme.Radius.md, style: .continuous)
        return ZStack(alignment: .bottom) {
            if let image = glasses.previewImage {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                LinearGradient(colors: [.clear, .black.opacity(0.35)], startPoint: .center, endPoint: .bottom)
            } else {
                p.surface
                VStack(spacing: 6) {
                    Image(systemName: "camera")
                        .font(.system(size: 22, weight: .light))
                    Text(glasses.isCameraActive ? "Waiting for frames…" : "Camera off")
                        .font(GlassHookTheme.Typography.sans(12))
                }
                .foregroundStyle(p.muted)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack {
                Text("Glasses POV")
                    .font(GlassHookTheme.Typography.sans(13, weight: .medium))
                    .foregroundStyle(glasses.previewImage == nil ? p.ink : .white)
                Spacer()
                Circle()
                    .fill(glasses.isCameraActive ? p.success : p.muted.opacity(0.5))
                    .frame(width: 9, height: 9)
                    .overlay(Circle().strokeBorder(.white, lineWidth: 1.5))
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 10)
        }
        .frame(height: 150)
        .frame(maxWidth: .infinity)
        .clipShape(shape)
        .overlay(shape.strokeBorder(p.border, lineWidth: GlassHookTheme.hairline))
        .accessibilityElement(children: .combine)
    }

    private var cameraControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button {
                    Task {
                        if glasses.isCameraActive { await glasses.stopCamera() } else { await glasses.startCamera() }
                    }
                } label: {
                    Label(glasses.isCameraActive ? "Stop Camera" : "Start Camera",
                          systemImage: glasses.isCameraActive ? "video.slash" : "video")
                }
                .disabled(glasses.isBusy)
                Button {
                    glasses.capturePhoto()
                } label: {
                    Label("Take Photo", systemImage: "camera")
                }
                .disabled(!glasses.isCameraActive)
                Spacer(minLength: 0)
                if provider == .openai, openAI.isRunning {
                    Toggle(isOn: Binding(
                        get: { openAI.isSharingVideo },
                        set: { openAI.setVideoSharing($0) }
                    )) {
                        Text("Share video")
                            .font(GlassHookTheme.Typography.sans(12, weight: .medium))
                            .foregroundStyle(p.ink)
                    }
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .tint(p.accent)
                    .fixedSize()
                }
            }
            .buttonStyle(ChipButtonStyle())
            if provider == .openai, openAI.isRunning, openAI.isSharingVideo, !glasses.isCameraActive {
                Text("Glasses camera stopped — start the camera to send video.")
                    .font(GlassHookTheme.Typography.sans(11))
                    .foregroundStyle(p.muted)
            }
        }
    }

    // MARK: Session button

    private var sessionButton: some View {
        Button {
            Task { await toggleVoice() }
        } label: {
            Text(isRunning || isConnecting ? "Stop Session" : "Start Session")
        }
        .buttonStyle(HairlineButtonStyle())
        .disabled(isConnecting && !isRunning)  // allow "Stop" while reconnecting
    }
}

// MARK: - Provider switch

/// Segmented capsule "Grok Voice | GPT-Live" (selected segment white with hairline + soft shadow).
struct ProviderSwitch: View {
    @Binding var selection: String
    @Namespace private var ns
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let p = GlassHookTheme.p
        HStack(spacing: 0) {
            ForEach(VoiceProvider.allCases) { provider in
                let selected = selection == provider.rawValue
                Button {
                    if reduceMotion {
                        selection = provider.rawValue
                    } else {
                        withAnimation(GlassHookTheme.Motion.snappy) { selection = provider.rawValue }
                    }
                } label: {
                    Text(provider.shortTitle)
                        .font(GlassHookTheme.Typography.sans(13, weight: .medium))
                        .foregroundStyle(selected ? p.ink : p.ink.opacity(0.75))
                        .frame(maxWidth: .infinity, minHeight: 32)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(p.bg)
                                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(p.border, lineWidth: GlassHookTheme.hairline))
                                    .shadow(color: .black.opacity(0.06), radius: 2, y: 1)
                                    .matchedGeometryEffect(id: "providerThumb", in: ns)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(p.fill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(p.border, lineWidth: GlassHookTheme.hairline))
    }
}

// MARK: - Orb

/// Electric-indigo orb with a soft halo; pulses gently while the session is live.
struct VoiceOrb: View {
    let active: Bool
    let connecting: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let p = GlassHookTheme.p
        let animate = (active || connecting) && !reduceMotion
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !animate)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let pulse = animate ? (sin(t * 2 * .pi / (connecting ? 1.0 : 1.8)) + 1) / 2 : 0.5
            ZStack {
                // Halo ring
                Circle()
                    .fill(p.accentSecondary.opacity(0.16 + 0.06 * pulse))
                    .frame(width: 100, height: 100)
                    .scaleEffect(animate ? 1 + 0.04 * pulse : 1)
                // Orb
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [p.accentSecondary, p.accent],
                            center: UnitPoint(x: 0.35, y: 0.3),
                            startRadius: 4,
                            endRadius: 52
                        )
                    )
                    .frame(width: 76, height: 76)
                    .shadow(color: p.accent.opacity(0.35 + 0.15 * pulse), radius: 14 + 6 * pulse)
                    .scaleEffect(animate ? 1 + 0.025 * pulse : 1)
                    .opacity(active || connecting ? 1 : 0.92)
            }
            .frame(width: 104, height: 104)
        }
    }
}

// MARK: - Waveform

/// Thin indigo bars beside the orb. Static when idle or with Reduce Motion; subtly animated while live.
struct Waveform: View {
    let active: Bool
    let speaking: Bool
    let mirrored: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let base: [CGFloat] = [0.18, 0.3, 0.22, 0.45, 0.32, 0.62, 0.4, 0.78, 0.5, 0.95, 0.6, 0.82, 0.38]

    var body: some View {
        let p = GlassHookTheme.p
        let animate = active && !reduceMotion
        let bars = mirrored ? Self.base : Self.base.reversed()
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !animate)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(alignment: .center, spacing: 3) {
                ForEach(bars.indices, id: \.self) { i in
                    let wobble = animate
                        ? CGFloat(0.55 + 0.45 * sin(t * (speaking ? 7.0 : 4.0) + Double(i) * 0.9))
                        : 1
                    let h = max(4, 48 * bars[i] * (active ? wobble : 0.75))
                    // Fade toward the outer edge, like the mockup.
                    let edge = Double(mirrored ? i : bars.count - 1 - i) / Double(bars.count - 1)
                    Capsule()
                        .fill(p.accent.opacity(active ? 0.35 + 0.65 * edge : 0.25 + 0.45 * edge))
                        .frame(width: 2, height: h)
                }
            }
            .frame(height: 52)
        }
        .accessibilityHidden(true)
    }
}
