# Bilby

A free, open-source macOS app that records the audio of your calls, in any app, has it transcribed and summarized by the engine you choose, and lets you replay any moment with an editable transcript in sync.

Bring your own engine: any service that speaks the OpenAI audio and chat formats, with your URL, API key and model. Local models included.

## Status

Early development. Nothing to install yet.

## Requirements

- macOS 14.2 or later
- Xcode 27 to build

## Build

```sh
git clone https://github.com/Cassidy321/bilby.git
cd bilby
xcodebuild -project Bilby.xcodeproj -scheme Bilby -destination 'platform=macOS' build
```

## License

Apache License 2.0. See [LICENSE](LICENSE).
