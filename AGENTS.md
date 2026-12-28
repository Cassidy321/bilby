# Bilby

Native macOS app (SwiftUI, Swift 6) that records the audio of calls in any app (microphone and system audio, kept separate), sends it to a user-configured transcription engine (OpenAI-compatible URL, API key, model), and replays meetings with an editable, synced transcript.

## Commands

```sh
xcodebuild -project Bilby.xcodeproj -scheme Bilby -destination 'platform=macOS' build
xcodebuild -project Bilby.xcodeproj -scheme Bilby -destination 'platform=macOS' test
xcrun swift-format format --in-place --recursive Bilby BilbyKit
xcrun swift-format lint --strict --recursive Bilby BilbyKit
```

Run the lint before every commit. CI fails on any lint warning.

## Project

- `Bilby.xcodeproj/project.xcproj` is the Xcode 27 project file, readable JSON. The `Bilby/` folder is synchronized: adding a file on disk adds it to the target.
- Minimum macOS 14.2. Swift 6 language mode, main-actor isolation by default.
- `BilbyKit/` is a local Swift package. `BilbyUI` holds the views; the app target stays a thin entry point. `BilbyCore` holds the meeting and transcript types, with no I/O. `BilbyStorage` reads and writes meeting folders (ADR 3), converts audio and assembles a recording into its tracks (ADR 5). `BilbyEngines` holds the engine settings, the Keychain access and the transcription requests (ADR 4). `BilbyAudio` records calls to disk and asks for the permissions (ADR 1 and 5). The real-time audio thread runs only the C of `BilbyRing`, whose `nonblocking` functions the compiler checks: no allocation, no lock, no log. Manage the package link with `xcrun xcodeproj pkg`, never by editing `project.xcproj` by hand: unknown keys are silently ignored.
- `BilbyKit` uses Swift 6 without default main-actor isolation: views are main-actor through `View`, pure logic stays nonisolated so tests call it directly.
- The shared `Bilby` scheme builds the app, `bilby-record` and every test target in one pass. Add a new test target to it: CI fails if one is missing.
- Tests never rely on how fast the machine is: hold the conversion (`Conversions`) or the server (`StubProtocol.hold`), check, then release it.
- Tests use Swift Testing and live in `BilbyKit/Tests`. Suites that read or write audio are `.serialized`: in parallel, AVFoundation's blocking calls starve the few threads of a CI runner.

## Code

- Fix data-race errors, never silence them with `@unchecked Sendable` or `nonisolated(unsafe)`.
- SwiftUI with `@Observable` models, one per feature. No TCA, no view models for trivial views.
- No comments in code or config. Names carry the meaning.
- No force unwrap, no `try!`. Enforced by swift-format.
- Logging with `os.Logger`, never `print`.
- User-facing strings go through the String Catalog, French and English.
- Colors come from `BilbyKit/Sources/BilbyUI/Resources/Colors.xcassets`, generated from the design tokens. Use the generated symbols (`Color(.text2)`), never a color literal or a name string. Do not edit a colorset by hand.
- What names something (titles, row titles, voice names, buttons) is set in Bilby Rounded, what is read in the system font (ADR 8). Use `textStyle(_:)`, or `RoundedFont` where AppKit needs an `NSFont`, never `Font.custom` or a font name. `scripts/fonts/subset.py` makes the files; their license ships from `BilbyUI/Licenses`.
- Icons are MingCute files in `BilbyUI/Resources/Icons.xcassets`, never SF Symbols (ADR 9). Draw one with `Icon(.trash, side: IconSize.regular)`, by its generated symbol. `Icon` is hidden from VoiceOver: a button with no text needs an `accessibilityLabel`. A new file comes unmodified from the MingCute repository and joins the list in `IconTests`.
- Controls are ours: use `BilbyUI`'s `Controls`, `Menus` and `Lists`, with the sizes in `Theme`, rather than a native `Picker`, `Menu`, `List` or bordered button. Windows, sheets and the menu bar stay native.
- Engines are never hardcoded: no provider name in code paths, only the configured URL, key and model.

## Responsiveness

Every click, key press and menu command shows its effect within 100 ms, the limit under which a reaction feels instantaneous. This is a product requirement, not a polish item.

- The main actor only updates state and views. File reads and writes, JSON coding, audio conversion, Keychain access and network calls run off the main actor.
- Update the interface first, then do the work: a new meeting appears in the list as soon as the file is dropped, with its state, before conversion starts.
- Anything longer than about one second shows progress and can be cancelled.
- Launch shows the window at once and loads the meeting list after.
- Slow paths are measured with `os_signpost` and Instruments, not guessed.

## Security

- API keys live in the Keychain only.
- Never log API keys, audio, transcripts or summaries.
- HTTPS only, except local network addresses for local models.
- Sparkle is the only third-party dependency of the app. The release also uses dmgbuild, a build-time tool for the DMG window (ADR 7). Any new dependency needs an ADR in `docs/adr/`.

## Git

- Never commit to `main`. Short branches with a prefix: `feat/`, `fix/`, `docs/`, `refactor/`, `test/`, `build/`, `ci/`, `chore/`.
- Pull request titles follow Conventional Commits; pull requests are squash-merged.
- No `Co-Authored-By` trailers, no mention of AI tools in commits or pull requests.
- Everything in the repository is in English.
