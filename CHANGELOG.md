# Changelog

All notable changes to GlassHook are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project follows [Semantic Versioning](VERSIONING.md).

## [Unreleased]

### Added

- `VERSION` file at the repository root (`1.0.0`).
- `VERSIONING.md` describing the unified versioning policy for the iOS app, bridge, and website.
- `CHANGELOG.md`.
- Bridge `GET /health` now includes a `"version"` field read from `VERSION`.

## [1.0.0] - 2026-12-19

### Added

- Initial open-source release of the GlassHook bridge, iOS app, and brand assets.
- glasshook.dev website and shared design tokens.
- SV-3 app icon (light and dark) and branded launch screen for the iOS app.
- iOS app version set to `1.0.0`; export compliance declared.
- English (EN) and Portuguese (PT-BR) permission strings, including the camera usage description required by App Store validation (build 2).
- `NSBonjourServices` (`_bonjour._tcp`) for the Meta Wearables camera stream over Wi-Fi, enabling pairing in Developer Mode (build 3).

### Fixed

- iOS app launch crash when no bridge URL is configured (empty candidate list).

[Unreleased]: https://github.com/glasshook/glasshook/compare/v1.0.0...HEAD
[1.0.0]: https://github.com/glasshook/glasshook/releases/tag/v1.0.0
