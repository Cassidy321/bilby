# Bilby

A free, open-source macOS app that records the audio of your calls, in any app, has it transcribed by the engine you choose, and lets you replay any moment with an editable transcript in sync.

Bring your own engine: any service that speaks the OpenAI transcription format, with your URL, API key and model. Local models included.

## Install

Download the disk image from the [latest release](https://github.com/Cassidy321/bilby/releases/latest), open it and drag Bilby to Applications.

Or with [Homebrew](https://brew.sh):

```sh
brew install --cask cassidy321/tap/bilby
```

Bilby updates itself. To check now: Bilby > Check for Updates….

## First steps

1. Open Settings > Engines and add an engine: a service with your API key, or a server on your own network.
2. Join your call, in any app, and click Record. macOS asks once for the microphone and once for the sound of your Mac.
3. Click Stop. The transcript arrives in the meeting, in sync with the audio.

Tell the people on the call that you are recording.

## Privacy

Meetings stay on your Mac. The audio goes only to the engine you set up, and your API keys live in the Keychain. There is no account and no tracking.

## Requirements

- macOS 14.2 or later, on Apple silicon or Intel
- Xcode 27 to build

## Build

```sh
git clone https://github.com/Cassidy321/bilby.git
cd bilby
xcodebuild -project Bilby.xcodeproj -scheme Bilby -destination 'platform=macOS' build
```

## License

Apache License 2.0. See [LICENSE](LICENSE).
