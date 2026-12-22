# Changelog

All notable changes to GlassHook are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project follows [Semantic Versioning](VERSIONING.md).

## [Unreleased]

### Added

- Home Assistant tool fallback: when Assist answers `no_intent_match` or `no_valid_targets`, a small LLM (OpenAI or xAI chat completions with tools) answers using Home Assistant's Model Context Protocol Server, Device control set (`/api/mcp/assist`), which only reaches exposed entities. Questions read state; changes happen only when asked. On by default per brain (`tools_fallback`), skipped without an LLM key or the MCP Server integration, and not used by `auto_route`. Settings: `HA_TOOLS_LLM`, `HA_TOOLS_MODEL`, `HA_MCP_PATH`.

## [1.4.0] - 2026-12-22

### Added

- Home Assistant brains: a brain with `"type": "home_assistant"` sends the spoken command to Home Assistant's Assist conversation API (`POST /api/conversation/process`) using `HA_URL` and `HA_TOKEN` from `bridge/.env`. No Home Assistant add-on is needed, only entities exposed to Assist can be controlled, and any Assist conversation agent can be chosen with `agent_id` (built-in or LLM). Optional fields: `agent_id`, `language`, `auto_route`, `speak_reply`, `url_env`, `token_env`, `timeout_sec`.
- `POST /grokbot` for a Home Assistant brain answers synchronously with `{reply, handled, response_type, continue_conversation, success, failed, error_code?}`. Follow-ups reuse Home Assistant's `conversation_id` for 5 minutes; "nova sessão" / "new session" starts over.
- `auto_route`: requests to the default brain that sound like home control try Home Assistant first and fall back to the default webhook when Assist does not recognise them (`no_intent_match`, `no_valid_targets`).
- `reply_inline` request flag: apps that present the reply themselves send it; for older apps the bridge speaks Home Assistant's answer through `GET /events` (`speak_reply`, default true).
- The memory fast path ("lembra que ...") also honours `reply_inline`, so 1.4.0 apps hear the confirmation once, from the reply.
- `GET /home-assistant/check` (protected by `BRIDGE_TOKEN` when set) tests `HA_URL` / `HA_TOKEN` without running a command. `GET /health` includes `has_home_assistant`. The Home Assistant token is scrubbed from logs.
- README: Home Assistant setup, and a `rest_command` example so Home Assistant automations can speak in the glasses through `/speak`.
- iOS app: reads the `/grokbot` reply. Grok Voice and GPT-Live now say what Home Assistant answered ("Luz da sala ligada") instead of "in progress", ask the follow-up when Home Assistant expects one, and tell the user when Home Assistant could not do it. The voice prompts send smart-home requests to the Home Assistant brain, and the brain list shows a house icon for it.
- iOS app version `1.4.0` (build 7).

## [1.3.0] - 2026-12-19

### Added

- Bridge persistent memory: durable facts stored in bridge/memory.json (path configurable with MEMORY_FILE), thread-safe with atomic writes, near-duplicate facts are not stored twice. Each fact is {"id", "fact", "category", "created_at"} with category general, preference, project or person.
- GET /memory lists the saved facts and the recent-turn count; POST /memory adds a fact ({"fact", "category"}) or runs {"action": "remember"|"forget"|"clear_recent"}; POST /memory/forget deletes by id or by query; DELETE /memory/<id> and DELETE /memory/recent delete a fact or clear recent turns. These endpoints respect BRIDGE_TOKEN like /brains.
- Conversation continuity: POST /log lines from the iOS app (user and assistant transcript lines) are stored as a rolling window of the last 16 turns from the last 24 hours in bridge/recent_turns.json (path configurable with RECENT_TURNS_FILE).
- POST /openai/session appends a "## Persistent Memory" section (saved facts plus recent turns) to the GPT-Live instructions, so a new session knows what was discussed before. Set MEMORY_ENABLED=0 to disable.
- Voice remember/forget: POST /grokbot handles memory requests locally ("lembra que ...", "anota que ...", "remember that ...", "esquece que ...", "apaga da memória ...", "forget that ...", or "brain": "memory") in milliseconds without calling a webhook. Because the current iOS app does not read the /grokbot response body, the confirmation is delivered through the existing speak channel and presented in the active voice session. If the voice model does not delegate, the same request is picked up from the /log transcript a few seconds later. Casual phrases such as "esquece isso" are not treated as forget requests.
- GET /health now includes memory_facts.
- bridge/memory.example.json. bridge/memory.json and bridge/recent_turns.json are ignored by git.
- iOS app: new SV-3 Studio Light UI (Concept A), light-first even when the system is in dark mode, built on the shared design system (`GlassHookTheme.swift`, `HairlineCard`, `LiveStatusPill`). Three screens in a single navigation stack without a tab bar: Live Session (indigo voice orb and waveform, glasses status, Grok Voice / GPT-Live switch, brain chip, Glasses POV camera card, start/stop session), Brain & Memory, and Transcript & Settings (chat-style transcript, Bridge, Meta Glasses and preferences). All earlier controls and settings are still available.
- iOS app: the Brain & Memory screen uses the bridge memory API. It lists saved facts, adds a fact (`POST /memory`), deletes a fact with the trash button or a swipe (`DELETE /memory/<id>`), and clears recent turns (`DELETE /memory/recent`).
- iOS app: logs the app version and build at startup, and logs `session.commentary.appended` events from GPT-Live.
- iOS app version `1.3.0` (build 6).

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
