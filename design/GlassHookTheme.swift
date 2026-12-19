// GlassHookTheme.swift
// Mirrors design/tokens.json (GlassHook Design System v0.1.0).
// Drop into ios/GlassHook/GlassHook/ when the iOS app adopts the shared DS.
// Keep in sync with tokens.json: it is the single source of truth.

import SwiftUI

public enum GlassHookTheme {

    // MARK: - Colors

    public struct Palette {
        public let bg: Color
        public let surface: Color
        public let border: Color
        public let ink: Color
        public let muted: Color
        public let accent: Color
        public let success: Color
    }

    public static let light = Palette(
        bg: Color(hex: 0xFFFFFF),
        surface: Color(hex: 0xF8FAFC),
        border: Color(hex: 0xE4E4E7),
        ink: Color(hex: 0x09090B),
        muted: Color(hex: 0x71717A),
        accent: Color(hex: 0x3D30FA),
        success: Color(hex: 0x10B981)
    )

    public static let dark = Palette(
        bg: Color(hex: 0x09090B),
        surface: Color(hex: 0x111113),
        border: Color(hex: 0x27272A),
        ink: Color(hex: 0xFFFFFF),
        muted: Color(hex: 0xA1A1AA),
        accent: Color(hex: 0x6366F1),
        success: Color(hex: 0x10B981)
    )

    /// Resolves the palette for the current color scheme.
    public static func palette(for scheme: ColorScheme) -> Palette {
        scheme == .dark ? dark : light
    }

    // MARK: - Spacing (4 pt scale)

    public enum Spacing {
        public static let unit: CGFloat = 4
        public static let s1: CGFloat = 4
        public static let s2: CGFloat = 8
        public static let s3: CGFloat = 12
        public static let s4: CGFloat = 16
        public static let s5: CGFloat = 20
        public static let s6: CGFloat = 24
        public static let s8: CGFloat = 32
        public static let s10: CGFloat = 40
        public static let s12: CGFloat = 48
        public static let s16: CGFloat = 64
    }

    // MARK: - Radii

    public enum Radius {
        public static let sm: CGFloat = 8
        public static let md: CGFloat = 12
        public static let pill: CGFloat = 999
    }

    public static let hairline: CGFloat = 1

    // MARK: - Typography

    public enum Typography {
        /// Geist if bundled in the app; falls back to the system font otherwise.
        public static func sans(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
            .custom("Geist", size: size).weight(weight)
        }

        /// Geist Mono if bundled in the app.
        public static func mono(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
            .custom("Geist Mono", size: size).weight(weight)
        }

        public static let trackingTight: CGFloat = -0.04
    }

    // MARK: - Motion

    public enum Motion {
        public static let snappy = Animation.spring(response: 0.30, dampingFraction: 0.80)
        public static let smooth = Animation.spring(response: 0.42, dampingFraction: 0.86)
        public static let gentle = Animation.spring(response: 0.57, dampingFraction: 0.90)

        public static let fast: Double = 0.16
        public static let base: Double = 0.28
        public static let slow: Double = 0.60
        /// One hop of the hero signal dot.
        public static let hop: Double = 1.20
    }
}

// MARK: - Hex helper

public extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        let r = Double((hex >> 16) & 0xFF) / 255
        let g = Double((hex >> 8) & 0xFF) / 255
        let b = Double(hex & 0xFF) / 255
        self.init(.sRGB, red: r, green: g, blue: b, opacity: opacity)
    }
}

// MARK: - Shared component shells (same names as web: HairlineCard, LiveStatusPill)

public struct HairlineCard<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    private let content: Content

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        let p = GlassHookTheme.palette(for: scheme)
        content
            .padding(GlassHookTheme.Spacing.s4)
            .background(p.bg)
            .clipShape(RoundedRectangle(cornerRadius: GlassHookTheme.Radius.md, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: GlassHookTheme.Radius.md, style: .continuous)
                    .stroke(p.border, lineWidth: GlassHookTheme.hairline)
            )
    }
}

public struct LiveStatusPill: View {
    @Environment(\.colorScheme) private var scheme
    public let label: String
    public let live: Bool

    public init(_ label: String, live: Bool = true) {
        self.label = label
        self.live = live
    }

    public var body: some View {
        let p = GlassHookTheme.palette(for: scheme)
        HStack(spacing: GlassHookTheme.Spacing.s2) {
            Circle()
                .fill(live ? p.success : p.muted)
                .frame(width: 6, height: 6)
            Text(label)
                .font(GlassHookTheme.Typography.mono(12, weight: .medium))
                .foregroundStyle(p.ink)
        }
        .padding(.horizontal, GlassHookTheme.Spacing.s3)
        .padding(.vertical, GlassHookTheme.Spacing.s1 + 2)
        .background(p.surface)
        .clipShape(Capsule())
        .overlay(Capsule().stroke(p.border, lineWidth: GlassHookTheme.hairline))
    }
}
