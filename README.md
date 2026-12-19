<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/brand/glasshook-lockup-dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="assets/brand/glasshook-lockup-light.svg">
    <img alt="GlassHook" src="assets/brand/glasshook-lockup-light.svg" width="280">
  </picture>
</p>

# GlassHook

**Open-source bridge connecting smart glasses to real-time voice & vision LLMs and MCP agents.**

GlassHook links Meta smart glasses (Ray-Ban Meta, Oakley Meta) to real-time voice/vision models — **xAI Grok Voice** and **OpenAI GPT-Live** — and to any backend agent reachable through a webhook or MCP. Talk to an assistant through the glasses, ask about what you are looking at, delegate real-world actions to your agents, and let agents speak back into the glasses.

> Status: early MVP (v0.1). APIs and configuration may change.

Website: <https://glasshook.dev>

## Architecture

```mermaid
flowchart LR
    G[Smart glasses<br/>Ray-Ban Meta / Oakley Meta] -- Bluetooth / Wi-Fi<br/>Meta Wearables DAT --> A[GlassHook iOS app]
    A -- HTTP --> B[glasses-bridge<br/>Python 3, stdlib only, :8799]
    A -- WebSocket<br/>ephemeral token --> GV[xAI Grok Voice]
    A <-- WebRTC<br/>audio + live video --> OA[OpenAI GPT-Live]
    B -- POST /session, /vision --> X[xAI API]
    B -- POST /openai/session<br/>SDP exchange --> OA
    B -- POST /grokbot --> W[Agent webhook]
    M[MCP clients / agents] -- POST /mcp, /speak, /status --> B
    B -- SSE /events<br/>proactive audio --> A
```

```
Smart glasses  <== Bluetooth/Wi-Fi ==>  GlassHook iOS app
                                          |-- wss  --> Grok Voice (xAI realtime)
                                          |-- WebRTC <-> GPT-Live (audio + live video)
                                          `-- HTTP --> glasses-bridge (:8799)
                                                         |-- xAI API (ephemeral tokens, vision)
                                                         |-- OpenAI Live API (SDP exchange)
                                                         |-- agent webhook (delegated actions)
                                                         |-- MCP server: glasses_status, glasses_speak
                                                         `-- SSE /events --> app speaks queued text
```

API keys and webhook secrets stay on the bridge host (`bridge/.env`). The iOS app only receives short-lived credentials (a 10-minute xAI client secret, or an SDP answer for GPT-Live).

## Supported providers

| Provider | Transport | Notes |
|---|---|---|
| **xAI Grok Voice** | WebSocket (`wss://api.grok.com/v1/realtime`) | Speech-to-speech. Vision via the `inspect_view` tool, which sends the latest glasses frame to `POST /vision` (xAI vision model). |
| **OpenAI GPT-Live** (`gpt-live-1.2`) | WebRTC (audio + live video from the glasses camera) | SDP offer/answer exchanged through `POST /openai/session`. Delegated requests are forwarded to the agent webhook. |
| **Backend agents** | Webhook (`WEBHOOK_URL`) and MCP (`POST /mcp`) | Any agent that accepts a JSON webhook, e.g. automation platforms, Home Assistant-style orchestrators, custom bots. |

## Repository layout

| Path | Description |
|---|---|
| `bridge/glasses_bridge.py` | Bridge server, Python 3 standard library only (no dependencies), default port 8799 |
| `bridge/run.sh` | `./run.sh` (foreground), `./run.sh bg`, `./run.sh stop`, `./run.sh status` |
| `bridge/.env.example` | Configuration template (copy to `.env`) |
| `bridge/brains.example.json` | Example list of backend brains for Bridge Discovery (copy to `bridge/brains.json`) |
| `bridge/smoke_test.py` | Offline test: no secrets, no outbound calls |
| `ios/GlassHook/` | Xcode project (SwiftUI, iOS 17.2+, Meta Wearables DAT SDK 1.2.0, WebRTC) |

## HTTP API

| Route | Auth | Body | Response |
|---|---|---|---|
| `GET /health` | — | — | `{ok, version, has_xai_key, has_openai_key, has_webhook_secret, port}` |
| `GET /brains` | `BRIDGE_TOKEN`* | — | `{brains: [{id, name, description, default}], default_brain}` (Bridge Discovery) |
| `POST /session` | `BRIDGE_TOKEN`* | `{}` | `{client_secret, ws_url, expires_at}` (ephemeral xAI realtime token) |
| `POST /openai/session` | `BRIDGE_TOKEN`* | `{sdp, voice?, with_video?, instructions?}` | `{ok, sdp, session_id}` (GPT-Live WebRTC answer) |
| `POST /vision` | `BRIDGE_TOKEN`* | `{image_base64, question}` | `{ok, answer}` |
| `POST /grokbot` | `BRIDGE_TOKEN`* | `{command, context, vision_summary, brain?}` | `{ok, status_code, brain?}` — forwarded to `WEBHOOK_URL` (or the brain's own `webhook_url`) |
| `POST /log` | `BRIDGE_TOKEN`* | `{text, ts?, source?}` | mirrors app log lines to the bridge log |
| `GET /events` | `BRIDGE_TOKEN`* | — | Server-Sent Events stream for the app (`connected`, `speak`, keep-alive pings) |
| `POST /client-status` | `BRIDGE_TOKEN`* | `{client_id, bluetooth_connected, glasses_connected, route_name}` | app reports its audio route |
| `GET /status` | `SPEAK_BEARER_TOKEN` | — | app / audio-route snapshot |
| `POST /speak` | `SPEAK_BEARER_TOKEN` | `{text, only_if_bluetooth?, voice?}` | queues text for the app to speak aloud |
| `POST /mcp` | `SPEAK_BEARER_TOKEN` | JSON-RPC 2.0 | MCP Streamable HTTP |

\* Required only when `BRIDGE_TOKEN` is set (send `X-Bridge-Token: <token>` or `Authorization: Bearer <token>`).
`/speak`, `/status` and `/mcp` always require `Authorization: Bearer <SPEAK_BEARER_TOKEN>` and return 401 if it is not configured.

### Bridge Discovery (brains)

A bridge can offer several backend **brains** (agents or destinations). The iOS app reads them with `GET /brains`, shows a Brain selector, and tells the voice models which brains exist so you can pick one by voice.

```bash
cp bridge/brains.example.json bridge/brains.json
curl -s http://YOUR-BRIDGE-HOST:8799/brains
```

```json
{"brains": [{"id": "auto", "name": "Auto", "description": "Routes automatically to the default backend.", "default": true}], "default_brain": "auto"}
```

- `brains.json` is a JSON list of brains, or an object `{"brains": [...]}`. Each brain has `id`, `name`, `description` and optionally `"default": true`. If the file is missing, the bridge returns a single `default` brain.
- `BRAINS_CONFIG` (environment or `bridge/.env`) can point to a different file. The file is read on every request, so edits apply without a restart.
- A brain may define its own `webhook_url` and optionally `webhook_secret_env` (the **name** of an environment variable holding that webhook's secret). `POST /grokbot` with `"brain": "<id>"` is then sent to that webhook. Brains without `webhook_url` go to the default `WEBHOOK_URL`, and the forwarded JSON includes `"brain"` and `"brain_name"` so the backend can route.
- `GET /brains` only returns `id`, `name`, `description` and `default`; `webhook_url`, `webhook_secret_env` and secrets are never exposed.
- Requests without `"brain"` behave exactly as before.

### MCP tools

| Tool | Description |
|---|---|
| `glasses_status` | Whether the GlassHook iOS app is connected and whether the glasses / Bluetooth audio are active. |
| `glasses_speak` | Speak a short message aloud in the glasses via the iPhone app (`text`, `only_if_bluetooth`, `voice`). |

Example:

```bash
curl -s http://YOUR-BRIDGE-HOST:8799/mcp \
  -H "Authorization: Bearer $SPEAK_BEARER_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"glasses_speak","arguments":{"text":"Dinner is ready"}}}'
```

## Quickstart

### 1. Bridge

Requirements: Python 3.9+ (standard library only).

```bash
git clone https://github.com/glasshook/glasshook.git
cd glasshook/bridge
cp .env.example .env && chmod 600 .env
$EDITOR .env          # fill in XAI_API_KEY and/or OPENAI_API_KEY, optional webhook + tokens
./run.sh bg           # or ./run.sh for foreground
./run.sh status
curl http://127.0.0.1:8799/health
```

Offline self-test (no keys, no outbound calls): `python3 smoke_test.py 8799` (pick another port if the bridge is already running).

Configuration (`bridge/.env`):

| Variable | Purpose |
|---|---|
| `XAI_API_KEY` | Grok Voice ephemeral tokens and vision |
| `OPENAI_API_KEY` | GPT-Live sessions |
| `WEBHOOK_URL` / `WEBHOOK_SECRET` | Agent webhook for delegated actions (`POST /grokbot`) |
| `BRIDGE_TOKEN` | Optional shared token between the app and the bridge |
| `SPEAK_BEARER_TOKEN` | Bearer token for `/speak`, `/status`, `/mcp` |
| `BRIDGE_PORT` | Listen port (default 8799) |
| `HOST` | Bind address (default `0.0.0.0`) |
| `ASSISTANT_INSTRUCTIONS` / `ASSISTANT_INSTRUCTIONS_FILE` | Override the GPT-Live system prompt (e.g. language or persona) |
| `BRAINS_CONFIG` | Path to the brains file for `GET /brains` (default `bridge/brains.json`) |

Never commit `.env`. The bridge never logs secrets.

### 2. Remote access with Tailscale (optional)

To reach the bridge away from home (for example over cellular), install [Tailscale](https://tailscale.com) on the bridge host and on the iPhone, then use the host's Tailscale IP or MagicDNS name as the bridge URL (`http://<tailscale-ip>:8799`). The app allows plain HTTP on the local network (`NSAllowsLocalNetworking`). If you use plain HTTP to a host that iOS does not treat as local, add an App Transport Security exception for that host in `Info.plist`, or put the bridge behind HTTPS.

### 3. iOS app

Requirements: macOS with Xcode 26.4+ (Swift 6), an iPhone on iOS 17.2+, Meta smart glasses paired with the Meta AI app.

1. Open `ios/GlassHook/GlassHook.xcodeproj`. Xcode resolves the Swift packages automatically:
   [`meta-wearables-dat-ios`](https://github.com/meta/meta-wearables-dat-ios) 1.2.0 and [`stasel/WebRTC`](https://github.com/stasel/WebRTC).
2. **Signing:** select the **GlassHook** target → *Signing & Capabilities* → enable *Automatically manage signing* and choose **your** Team. The bundle identifier is `dev.glasshook.app`; change it if it is already taken. `DEVELOPMENT_TEAM` is intentionally empty in the repository.
3. **Meta Wearables SDK:** enable Developer Mode in the Meta AI app (Settings → App Info → tap the version number 5 times). For development, `META_APP_ID` and `CLIENT_TOKEN` build settings can stay empty; to distribute, register the app in the Meta Wearables Developer Center and fill them in. The callback URL scheme is `glasshook://` (`Info.plist` → `MWDAT.AppLinkURLScheme`).
4. Build and run on the iPhone, trust your developer certificate (Settings → General → VPN & Device Management).
5. In the app: enter your bridge URL (e.g. `http://YOUR-BRIDGE-HOST:8799`) and optional bridge token → **Test bridge**, then pair the glasses, start the camera, and start a voice session (Grok Voice or GPT-Live).

Headless build check (no signing):

```bash
xcodebuild -project ios/GlassHook/GlassHook.xcodeproj -scheme GlassHook \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

### How the tools work

- **`inspect_view(question)`** (Grok Voice): Grok asks about the current view; the app sends the latest glasses JPEG plus the question to `POST /vision` and returns the answer to Grok.
- **`grokbot_action(command, context?)`** (Grok Voice) and GPT-Live client delegation: the app calls `POST /grokbot`, and the bridge forwards `{command, context, vision_summary}` to `WEBHOOK_URL` with `WEBHOOK_SECRET` as bearer. The assistant confirms receipt, not completion.
- **Proactive audio:** agents call `POST /speak` or the `glasses_speak` MCP tool; the bridge pushes a `speak` event over SSE (`GET /events`) and the app reads it aloud, optionally only when Bluetooth audio (glasses) is active.

Audio uses the glasses microphone and speakers over Bluetooth HFP (`AVAudioSession` `.playAndRecord` + `.allowBluetoothHFP`).

## Roadmap

- [ ] Android app
- [ ] `glasses_photo` MCP tool (capture a still from the glasses on demand)
- [ ] Video recording
- [ ] Google Gemini Live provider
- [ ] More wearables and camera devices
- [ ] Configurable assistant prompts in the iOS UI

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md).

## License

[MIT](LICENSE)

GlassHook is an independent open-source project and is not affiliated with Meta, Oakley, xAI or OpenAI.
