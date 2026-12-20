// GlassHookTheme.swift
// Mirrors design/tokens.json (GlassHook Design System, SV-3 "light + indigo").
// The iOS app is LIGHT-FIRST (Concept A · SV-3 Studio Light): the root forces
// .preferredColorScheme(.light) and every component reads the light palette,
// so the app renders the same when the system is in dark mode.
// Keep in sync with design/tokens.json: it is the single source of truth.

import SwiftUI
import UIKit

enum GlassHookTheme {

    // MARK: - Colors

    struct Palette {
        let bg: Color
        let surface: Color
        let border: Color
        let ink: Color
        let muted: Color
        let accent: Color
        let accentSecondary: Color
        let success: Color
        /// Neutral fill for user chat bubbles and the provider switch track.
        let fill: Color
    }

    static let light = Palette(
        bg: Color(hex: 0xFFFFFF),
        surface: Color(hex: 0xF8FAFC),
        border: Color(hex: 0xE4E4E7),
        ink: Color(hex: 0x09090B),
        muted: Color(hex: 0x71717A),
        accent: Color(hex: 0x3D30FA),
        accentSecondary: Color(hex: 0x6366F1),
        success: Color(hex: 0x10B981),
        fill: Color(hex: 0xF1F1F4)
    )

    /// Kept for parity with tokens.json; the app does not use it (light-first).
    static let dark = Palette(
        bg: Color(hex: 0x09090B),
        surface: Color(hex: 0x111113),
        border: Color(hex: 0x27272A),
        ink: Color(hex: 0xFFFFFF),
        muted: Color(hex: 0xA1A1AA),
        accent: Color(hex: 0x6366F1),
        accentSecondary: Color(hex: 0x6366F1),
        success: Color(hex: 0x10B981),
        fill: Color(hex: 0x1C1C1F)
    )

    /// The app palette. Light-first: always the light palette, whatever the system scheme.
    static let p = light

    /// Light-first: ignores the scheme and returns the light palette.
    static func palette(for _: ColorScheme) -> Palette { light }

    // MARK: - Spacing (4 pt scale)

    enum Spacing {
        static let unit: CGFloat = 4
        static let s1: CGFloat = 4
        static let s2: CGFloat = 8
        static let s3: CGFloat = 12
        static let s4: CGFloat = 16
        static let s5: CGFloat = 20
        static let s6: CGFloat = 24
        static let s8: CGFloat = 32
        static let s10: CGFloat = 40
        static let s12: CGFloat = 48
        static let s16: CGFloat = 64
    }

    // MARK: - Radii

    enum Radius {
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
        static let lg: CGFloat = 16
        static let pill: CGFloat = 999
    }

    static let hairline: CGFloat = 1

    // MARK: - Typography

    enum Typography {
        /// Geist if bundled in the app; falls back to the system font otherwise.
        static func sans(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
            hasGeist ? .custom("Geist", size: size).weight(weight) : .system(size: size, weight: weight)
        }

        /// Geist Mono if bundled in the app; falls back to the system monospaced font otherwise.
        static func mono(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
            hasGeistMono
                ? .custom("Geist Mono", size: size).weight(weight)
                : .system(size: size, weight: weight, design: .monospaced)
        }

        // A missing custom font silently falls back to a regular-weight system font, so check first.
        private static let hasGeist = UIFont(name: "Geist", size: 12) != nil
            || !UIFont.fontNames(forFamilyName: "Geist").isEmpty
        private static let hasGeistMono = UIFont(name: "Geist Mono", size: 12) != nil
            || !UIFont.fontNames(forFamilyName: "Geist Mono").isEmpty

        static let trackingTight: CGFloat = -0.04
    }

    // MARK: - Motion

    enum Motion {
        static let snappy = Animation.spring(response: 0.30, dampingFraction: 0.80)
        static let smooth = Animation.spring(response: 0.42, dampingFraction: 0.86)
        static let gentle = Animation.spring(response: 0.57, dampingFraction: 0.90)

        static let fast: Double = 0.16
        static let base: Double = 0.28
        static let slow: Double = 0.60
        /// One hop of the hero signal dot.
        static let hop: Double = 1.20
    }

    // MARK: - App info

    static var shortVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
    }

    static var buildVersion: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
    }
}

// MARK: - Hex helper

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        let r = Double((hex >> 16) & 0xFF) / 255
        let g = Double((hex >> 8) & 0xFF) / 255
        let b = Double(hex & 0xFF) / 255
        self.init(.sRGB, red: r, green: g, blue: b, opacity: opacity)
    }
}

// MARK: - Shared component shells (same names as web: HairlineCard, LiveStatusPill)

/// Rounded card with a 1 px hairline border (SV-3).
struct HairlineCard<Content: View>: View {
    private let padding: CGFloat
    private let fill: Color
    private let content: Content

    init(padding: CGFloat = GlassHookTheme.Spacing.s4,
         fill: Color = GlassHookTheme.p.surface,
         @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.fill = fill
        self.content = content()
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: GlassHookTheme.Radius.md, style: .continuous)
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(fill, in: shape)
            .overlay(shape.strokeBorder(GlassHookTheme.p.border, lineWidth: GlassHookTheme.hairline))
    }
}

/// Status pill: colored dot + label. `fullWidth` stretches it like the Live Session pill.
struct LiveStatusPill<Trailing: View>: View {
    let label: String
    let live: Bool
    let fullWidth: Bool
    private let trailing: Trailing

    init(_ label: String, live: Bool = true, fullWidth: Bool = false,
         @ViewBuilder trailing: () -> Trailing = { EmptyView() }) {
        self.label = label
        self.live = live
        self.fullWidth = fullWidth
        self.trailing = trailing()
    }

    var body: some View {
        let p = GlassHookTheme.p
        HStack(spacing: GlassHookTheme.Spacing.s2) {
            Circle()
                .fill(live ? p.success : p.muted.opacity(0.6))
                .frame(width: 8, height: 8)
            Text(label)
                .font(GlassHookTheme.Typography.sans(12, weight: .medium))
                .foregroundStyle(p.ink)
                .lineLimit(1)
            if fullWidth { Spacer(minLength: 0) }
            trailing
        }
        .padding(.horizontal, GlassHookTheme.Spacing.s3)
        .padding(.vertical, GlassHookTheme.Spacing.s2)
        .frame(maxWidth: fullWidth ? .infinity : nil, alignment: .leading)
        .background(p.bg, in: Capsule())
        .overlay(Capsule().strokeBorder(p.border, lineWidth: GlassHookTheme.hairline))
        .accessibilityElement(children: .combine)
    }
}

/// Section title used on Brain & Memory and Settings ("Brain", "Memory · 4 facts", "Bridge"…).
struct SectionTitle<Accessory: View>: View {
    let title: String
    private let accessory: Accessory

    init(_ title: String, @ViewBuilder accessory: () -> Accessory = { EmptyView() }) {
        self.title = title
        self.accessory = accessory()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(GlassHookTheme.Typography.sans(15, weight: .semibold))
                .foregroundStyle(GlassHookTheme.p.ink)
            Spacer()
            accessory
        }
    }
}

/// "Label ........ value" row (Bridge / Meta Glasses cards).
struct KeyValueRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
                .foregroundStyle(GlassHookTheme.p.ink)
            Spacer(minLength: 12)
            Text(value)
                .foregroundStyle(GlassHookTheme.p.ink)
                .multilineTextAlignment(.trailing)
        }
        .font(GlassHookTheme.Typography.sans(13))
    }
}

/// 1 px hairline divider.
struct Hairline: View {
    var body: some View {
        Rectangle()
            .fill(GlassHookTheme.p.border)
            .frame(height: GlassHookTheme.hairline)
    }
}

/// Full-width outlined capsule button ("Stop Session", "Test Bridge"…).
struct HairlineButtonStyle: ButtonStyle {
    var prominent = false
    var height: CGFloat = 48
    var fontSize: CGFloat = 16

    func makeBody(configuration: Configuration) -> some View {
        let p = GlassHookTheme.p
        configuration.label
            .font(GlassHookTheme.Typography.sans(fontSize, weight: .semibold))
            .foregroundStyle(prominent ? Color.white : p.ink)
            .frame(maxWidth: .infinity, minHeight: height)
            .background(prominent ? p.accent : p.bg, in: Capsule())
            .overlay(Capsule().strokeBorder(prominent ? .clear : p.border, lineWidth: GlassHookTheme.hairline))
            .shadow(color: .black.opacity(prominent ? 0 : 0.03), radius: 2, y: 1)
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// Small outlined capsule chip button (camera controls, Copy / Clear).
struct ChipButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let p = GlassHookTheme.p
        configuration.label
            .font(GlassHookTheme.Typography.sans(12, weight: .medium))
            .foregroundStyle(p.ink)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(p.bg, in: Capsule())
            .overlay(Capsule().strokeBorder(p.border, lineWidth: GlassHookTheme.hairline))
            .opacity(isEnabled ? (configuration.isPressed ? 0.6 : 1) : 0.4)
    }
}

// MARK: - Navigation bar (back arrow + centered title, like the mockup)

private struct StudioNavigationBar: ViewModifier {
    let title: String
    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        content
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden(true)
            .toolbarBackground(GlassHookTheme.p.bg, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: {
                        Image(systemName: "arrow.left")
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(GlassHookTheme.p.ink)
                    }
                    .accessibilityLabel("Back")
                }
                ToolbarItem(placement: .principal) {
                    Text(title)
                        .font(GlassHookTheme.Typography.sans(17, weight: .semibold))
                        .foregroundStyle(GlassHookTheme.p.ink)
                }
            }
    }
}

extension View {
    /// Back arrow + centered title (Brain & Memory, Transcript & Settings).
    func studioNavigationBar(_ title: String) -> some View {
        modifier(StudioNavigationBar(title: title))
    }
}

/// Keeps the interactive swipe-back gesture working when the system back button is replaced
/// by the custom arrow (navigationBarBackButtonHidden disables it otherwise).
extension UINavigationController: @retroactive UIGestureRecognizerDelegate {
    override open func viewDidLoad() {
        super.viewDidLoad()
        interactivePopGestureRecognizer?.delegate = self
    }

    public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        viewControllers.count > 1
    }
}
