# Contributing to GlassHook

Thanks for your interest in GlassHook! Contributions of all kinds are welcome: bug reports, docs, new providers, new wearables.

## Getting started

1. Fork the repository and create a branch from `main`.
2. Bridge: `cd bridge && cp .env.example .env`, fill in your own keys, then run `python3 smoke_test.py 8799`.
3. iOS: open `ios/GlassHook/GlassHook.xcodeproj`, select your own signing Team, and build.

## Guidelines

- **Never commit secrets** (API keys, webhook URLs/secrets, tokens), personal IP addresses, Apple Team IDs, or personal data. Use `bridge/.env` (git-ignored) and placeholders in docs.
- Keep the bridge dependency-free (Python standard library only) unless discussed first.
- Keep changes focused; describe what changed and how you tested it in the pull request.
- For user-facing behavior changes, update `README.md`.

## Reporting issues

Open an issue with steps to reproduce, expected vs. actual behavior, device/OS versions, and relevant log lines (with secrets removed).

## Security

Please do not open public issues for security problems that expose secrets or allow unauthorized access; contact the maintainers privately instead.

By contributing, you agree that your contributions are licensed under the MIT License.
