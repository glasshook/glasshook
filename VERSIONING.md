# Versioning

GlassHook uses a single, unified [Semantic Versioning](https://semver.org/) version (`MAJOR.MINOR.PATCH`) for the iOS app and the bridge, so it is always clear which app and bridge builds work together. GitHub tags use the form `vX.Y.Z`. The current version is stored in [`VERSION`](VERSION) at the repository root.

## Unified SemVer

| Bump | Example | When |
|---|---|---|
| `PATCH` | `1.0.x` | Bug fixes and configuration or permission adjustments that do not change the bridge protocol. |
| `MINOR` | `1.x.0` | Backward-compatible features, such as a new voice provider, video capture, or new bridge endpoints. |
| `MAJOR` | `x.0.0` | Breaking changes to the contract between the iOS app and the bridge, requiring both to be upgraded together. |

## iOS app (`ios/GlassHook/`)

- `MARKETING_VERSION` tracks the unified SemVer version (currently `1.0.0`).
- `CURRENT_PROJECT_VERSION` is the TestFlight / App Store build number. It is a globally monotonic integer (`1`, `2`, `3`, ...) and never resets when the marketing version changes.
- Each TestFlight upload increments the build number by 1 and includes "What to Test" notes in English (EN-US) and Portuguese (PT-BR).

## Bridge (`bridge/`)

- The bridge reads `VERSION` from the repository root.
- `GET /health` reports it in the `"version"` field. If the `VERSION` file is missing, the bridge falls back to `1.0.0`.

## Website (`web/`, glasshook.dev)

- The website is deployed continuously and has no independent version.
- It reflects the latest stable release.

## Git and releases

- `main` stays compilable and free of secrets and team IDs.
- Commits use short conventional prefixes: `iOS:`, `bridge:`, `web:`, `docs:`, `chore:`.
- GitHub Releases are cut on `vX.Y.Z` tags at stable milestones.
- Notable changes are recorded in [`CHANGELOG.md`](CHANGELOG.md).
