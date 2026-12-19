# Changelog

All notable changes to GlassHook are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project follows [Semantic Versioning](VERSIONING.md).

## [Unreleased]

## [1.1.0] - 2026-12-19

### Added

- Bridge Discovery: `GET /brains` returns the configured backend "brains" (`id`, `name`, `description`, `default`) and `default_brain`, loaded from `bridge/brains.json` (path configurable with `BRAINS_CONFIG`; falls back to a single `default` brain). Webhook URLs and secret names are never exposed.
- `bridge/brains.example.json` with an `auto` default plus `home-assistant`, `coding` and `custom` example brains.
- `POST /grokbot` accepts an optional `"brain"` id: brains that define their own `webhook_url` (and optional `webhook_secret_env`) are routed there; other brains go to the default webhook with `"brain"` and `"brain_name"` added to the forwarded payload.
- iOS app: discovers brains from the bridge (older 1.0.0 bridges without `/brains` keep working), shows a compact Brain selector, remembers the selected brain, sends `"brain"` with `POST /grokbot`, lets the Grok Voice `grokbot_action` tool pick a brain by voice, and adds the available brains and the selected brain to the Grok Voice and GPT-Live session prompts.
- iOS app version `1.1.0` (build 4).
- `VERSION` file at the repository root.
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

[Unreleased]: https://github.com/glasshook/glasshook/compare/v1.1.0...HEAD
[1.1.0]: https://github.com/glasshook/glasshook/compare/v1.0.0...v1.1.0
[1.0.0]: https://github.com/glasshook/glasshook/releases/tag/v1.0.0
