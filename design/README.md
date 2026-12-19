# GlassHook Design System

`tokens.json` is the single source of truth for the visual language of GlassHook
(approved "SV-3" direction: white canvas, hairline `#E4E4E7` borders, ink `#09090B`,
indigo accent `#3D30FA` light / `#6366F1` dark, Geist + Geist Mono).

| File | Consumer |
|---|---|
| `tokens.json` | Source of truth (colors, 4 pt spacing, radii 8/12/999, type, springs) |
| `../web/src/app/globals.css` | Web tokens as CSS variables / Tailwind v4 `@theme` (kept in sync by hand) |
| `GlassHookTheme.swift` | SwiftUI mirror for `ios/GlassHook` (not wired into the Xcode project yet) |

Shared component names across web and iOS: `ProviderSwitch`, `LiveStatusPill`, `HairlineCard`, `ViewfinderFrame`.
