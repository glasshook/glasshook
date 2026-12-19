# Changelog

All notable changes to GlassHook are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project follows [Semantic Versioning](VERSIONING.md).

## [Unreleased]

## [1.2.0] - 2026-12-19

### Added

- iOS app: `speak` events from the bridge (`/speak` -> `GET /events`) are now presented by the active voice session instead of the iOS system voice. With GPT-Live active, the reply is injected with `session.commentary.append` (the GPT-Live event for content the model should tell the user); with Grok Voice active, it is added as a user text item (`conversation.item.create`) followed by `response.create` (deferred until the current response and tool calls finish). The reply is spoken in the session's own natural voice and stays in the conversation context. If no voice session is active, the app falls back to `AVSpeechSynthesizer` as before.
- iOS app version `1.2.0` (build 5).

- Local CLI brains: a brain in `brains.json` can set `"type": "claude_code"` or `"type": "codex"` to run Claude Code (`claude -p --output-format json`) or Codex (`codex exec`) directly in a project folder (`cwd`) on the bridge machine, instead of forwarding to a webhook. Optional fields: `cli_path`, `permission_mode`, `max_turns`, `allowed_tools`, `speak_reply`, `timeout_sec`.
- `POST /grokbot` for a CLI brain runs asynchronously and returns immediately with `{ok, queued, brain, brain_name, type, run_id}`.
- Per-brain session continuity: the CLI `session_id` is stored in `bridge/.brain_sessions.json` and resumed on the next command; "nova sessão" / "new session" / "reset session" starts fresh, and a stale session falls back once to a new one.
- `GET /runs` and `GET /runs/<run_id>` expose the last 30 CLI runs (protected by `BRIDGE_TOKEN` when set).
- When a CLI run finishes and `speak_reply` is true, a short plain-text summary (markdown and code blocks removed, about 320 characters max) is broadcast as a `speak` event so the glasses read it aloud.
- `GET /brains` now includes `type` for each brain (`webhook` by default).
- `bridge/brains.example.json` includes a `claude_code` example.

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

[Unreleased]: https://github.com/glasshook/glasshook/compare/v1.2.0...HEAD
[1.1.0]: https://github.com/glasshook/glasshook/compare/v1.0.0...v1.1.0
[1.0.0]: https://github.com/glasshook/glasshook/releases/tag/v1.0.0
[1.2.0]: https://github.com/glasshook/glasshook/compare/v1.1.0...HEAD
