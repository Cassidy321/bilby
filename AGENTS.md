# Bilby

Native macOS app (SwiftUI, Swift 6) that records video calls, sends audio to a user-configured transcription and summary engine (OpenAI-compatible URL, API key, model), and replays meetings with an editable, synced transcript.

## Commands

```sh
xcodebuild -project Bilby.xcodeproj -scheme Bilby -destination 'platform=macOS' build
xcrun swift-format format --in-place --recursive Bilby
xcrun swift-format lint --strict --recursive Bilby
```

Run the lint before every commit. CI fails on any lint warning.

## Project

- `Bilby.xcodeproj/project.xcproj` is the Xcode 27 project file, readable JSON. The `Bilby/` folder is synchronized: adding a file on disk adds it to the target.
- Minimum macOS 14.2. Swift 6 language mode, main-actor isolation by default.

## Code

- Fix data-race errors, never silence them with `@unchecked Sendable` or `nonisolated(unsafe)`.
- SwiftUI with `@Observable` models, one per feature. No TCA, no view models for trivial views.
- No comments in code or config. Names carry the meaning.
- No force unwrap, no `try!`. Enforced by swift-format.
- Logging with `os.Logger`, never `print`.
- User-facing strings go through the String Catalog, French and English.
- Colors come from the asset catalog. Never hardcode a color.
- Engines are never hardcoded: no provider name in code paths, only the configured URL, key and model.

## Security

- API keys live in the Keychain only.
- Never log API keys, audio, transcripts or summaries.
- HTTPS only, except local network addresses for local models.
- Sparkle is the only third-party dependency. Any new dependency needs an ADR in `docs/adr/`.

## Git

- Never commit to `main`. Short branches with a prefix: `feat/`, `fix/`, `docs/`, `refactor/`, `test/`, `build/`, `ci/`, `chore/`.
- Pull request titles follow Conventional Commits; pull requests are squash-merged.
- No `Co-Authored-By` trailers, no mention of AI tools in commits or pull requests.
- Everything in the repository is in English.
