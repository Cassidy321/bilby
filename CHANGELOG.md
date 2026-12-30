# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.1.1] - 2026-12-30

A security release: update as soon as you can.

### Security

- Updates now go through a newer version of Sparkle, the component that installs them. The previous one had a known flaw: malicious code already running inside Bilby could have used it to get past the limits macOS sets for the app.
- The signature of an update is checked before the downloaded file is opened, not only after.
- An engine address that contains a name or a password is refused, because it would have been saved outside the Keychain.
- Bilby no longer keeps cookies or cached answers from the engines you use.

## [0.1.0] - 2026-12-29

The first version of Bilby. It records your calls in any app, has them transcribed by the engine you choose, and lets you find what was said.

### Added

**Record**

- Record a call in any app, with your voice and the other people's kept on two separate tracks.
- Mute your voice in the recording, and see at a glance that both sides are being heard.
- Get a warning when something is missing, such as no microphone or a call that stays silent.
- Keep the recording after a crash or a forced shutdown: Bilby finishes it at the next launch.
- Import an audio or video file, from the menu or by dropping it in the window.

**Transcribe**

- Use the engine you choose, with your own key: Mistral, Groq, any service that speaks the OpenAI transcription format, or a server on your own network.
- Test an engine before relying on it. Your keys stay in the Keychain of your Mac.
- Send a failed transcription again without losing the audio.

**Read and listen**

- Play a meeting back and follow the transcript word by word, or passage by passage when the engine gives no word timing.
- Click a time to hear that moment, change the speed, and jump five seconds back or forward.
- Double-click a passage to correct it. The engine's text is always kept.
- Name the voices, merge two of them, or give a passage to someone else.
- Copy the whole transcript.
- Recover a deleted meeting for 30 days.

**The app**

- English and French, light and dark appearance, and support for increased contrast, the keyboard and VoiceOver.
- Signed updates, installed when you decide.
- Nothing leaves your Mac except the audio sent to the engine you set up, and the check for updates.
