# 1. Audio capture and the App Sandbox

Date: 2026-12-10
Status: Accepted

## Context

Bilby records two sources separately: the microphone (AVAudioEngine) and the system audio of the call (Core Audio process tap, macOS 14.2+). The tap must be wrapped in a private aggregate device and read with an IOProc. There is no public API to request or check the System Audio Recording permission; a missing permission yields all-zero buffers and no error.

No official source states whether process taps work inside the App Sandbox, so we measured it with a throwaway spike built in two variants that differ only by `ENABLE_APP_SANDBOX` and the bundle identifier. The spike also answered how capture behaves when the output device changes, when the user mutes in the call app, and when the call plays through the built-in speakers.

## Measurements

MacBook Pro M3 (Mac15,6), macOS 27.2.1. Buffer counts are non-zero buffers over all buffers received. Levels are in dBFS.

| Test | Setup | Microphone | Call audio | Result |
|---|---|---|---|---|
| T1 | No sandbox, permissions granted, browser video | 497/499 | 4,132/4,445 | Both sources captured. Call audio is quiet (peaks at 3% of full scale); its first 2 s are silent. |
| T2 | Sandbox, permissions granted, browser video | 379/384 | 3,301/3,467 | Same as T1. Both permission prompts shown. First second of call audio silent. |
| T3 | Sandbox, System Audio Recording denied | 316/322 | 0/2,545 | No error anywhere. The call track is all zeros. |
| T4 | Sandbox, built-in speakers, then AirPods after about 25 s | 293/293, file stops at 29.3 s | 4,500/5,284 over 56 s | The tap keeps delivering call audio after the output change without being recreated. AVAudioEngine stops without an error when the default input switches to the AirPods microphone. |
| T5 | Sandbox, empty Discord voice channel, muted in Discord after 15 s | Voice at −43 to −54 before muting, −45 to −58 after | All zeros except Discord's mute sound | Muting in the call app does not mute Bilby's microphone track. |
| T6 | Sandbox, 14-minute Discord call on the built-in speakers | 839.8 s | 869.5 s | The other side is present in the microphone track in 400 of the 408 one-second windows where the call track is active (normalized cross-correlation above 0.3, median 0.56). Lag 87 ms median (77 to 115 ms). Coupling −22 dB: call speech at about −25, echo at −43, the user's own voice alone at −47. |

After T6, Bluetooth earbuds connected while the spike was still running. The spike restarted AVAudioEngine immediately on every `AVAudioEngineConfigurationChange`: it restarted 7 times in 9 s as the format changed (16 kHz, 44.1 kHz, then 2 channels), then every restart failed with `!dev` (`canPerformIO` false) every 0.3 s until the recording stopped. The last 30 s of microphone audio were lost.

On 2026-12-15 we measured a second tap next to the first one (MacBook Pro M3 Pro, macOS 27.2, synthesized sound):

- **Two global taps at once do not disturb each other.** During 41 s of a pure tone, a second tap was opened and closed 8 times. The first tap shows no break in the tone and no jump in its timestamps. Opening the second one took 11 to 14 ms.
- **An output change silences every tap for about a second.** With AirPods put on, then taken off, the tap delivered 0.99 s and 1.00 s of zeros, then the sound came back by itself. The player never paused. A new tap opened during the silence heard the sound 0.17 s later than the first one, then at the same time: there is nothing to recover there. Earlier recordings showed up to about 4 s of zeros.

One developer reports a tap that delivers only zeros for 1 to 16 minutes while the sound plays, until the tap and the aggregate device are created again ([Apple Developer Forums](https://developer.apple.com/forums/thread/825780), macOS 26.5 beta). We have not reproduced it. Instead, we silenced a real tap during a `bilby-record` run by changing its process list. It delivered zeros from 8.51 s, and the trial described below took over at 13.56 s: two adjacent segments, no gap, and the same offset between the recording and the source before and after. A 9 s pause of the player left one segment and no gap.

## Decision

Keep the App Sandbox: capture with and without it is identical (T1, T2).

Record the call with one global process tap that excludes Bilby, inside a private aggregate device, kept for the whole recording. Output changes do not require recreating it (T4).

Replace the tap only when another one proves that it went silent. After 5 s of exact zeros, open a trial tap next to it, for 10 s at most. If the trial hears a sound and the first tap still delivers zeros 1 s later, the trial takes over: the segment ends where the trial heard its first sound, and a new one starts there, so there is no gap. Otherwise the trial is closed and the next one waits longer, from 1 s up to 30 s. A trial never raises an alert. With a dead tap, this loses the 5 s before the first trial and, when a longer silence came first, up to the wait between two trials. Stopping during the 1 s confirmation also drops what the trial heard.

Record the microphone with AVAudioEngine on the system default input and follow it when it changes. On `AVAudioEngineConfigurationChange`, wait until the configuration has been stable for 1 s before restarting, then retry with an increasing delay. Each restart opens a new segment placed on the recording timeline at its start time, so the microphone stays aligned with the call track.

Record both tracks raw and separately. Echo removal and normalization happen after recording, never at capture.

## Consequences

- Entitlements: `com.apple.security.app-sandbox` stays, and `com.apple.security.device.audio-input` comes with it, from `ENABLE_RESOURCE_ACCESS_AUDIO_INPUT`. `NSMicrophoneUsageDescription` and `NSAudioCaptureUsageDescription` are written by hand in `Config/Info.plist`: Xcode's Info tab does not offer the second one, and without it the tap delivers zeros. `scripts/release/check-signature.sh` refuses to publish an app that lacks the entitlement or one of the two texts.
- Both permissions are asked for from the recording view, each by its own button, the first time the user clicks Record. Recording needs the microphone, not the call audio: its answer cannot be read, so Bilby only remembers that macOS has asked.
- All-zero buffers do not prove a missing permission: Discord itself outputs exact digital silence when nobody speaks (T5, T6). They do not prove a dead tap either, hence the trial. If the call track has delivered only zero buffers since the recording started, after a grace period longer than the permission prompt, the recording view says that no call audio has been received and links to System Settings. It does not claim that the permission is missing.
- If the microphone cannot be restarted, the recording view says that the microphone was lost while the call track keeps recording.
- An alert never stops the recording, and never names a cause Bilby has not measured: it knows that no microphone answers, not that one was unplugged. It says that the call is still being recorded only once it has heard a sound from it. The recording view shows one alert at a time, the worst first: no microphone, nothing heard from the call, low disk space, microphone changed.
- The first three also send a notification when Bilby is not in front, because the call app is. It is silent, so that it is not heard during the call, and sent once per episode. Bilby never asks for the notification permission while it records, but as soon as the user stops: before that first answer, only the window shows the alert. Turning off the notices about transcriptions does not turn these off.
- Bilby records the microphone even when the user is muted in the call app (T5). The recording view says so, and Bilby has its own mute for the microphone track, from the view or with Shift-Command-M. Nothing is written to that track while it is muted: `recording.json` keeps a `muted` gap (ADR 5), and the call goes on. While muted, the alerts about the voice stay quiet (no microphone, microphone changed); the ones about the call and the disk do not.
- On the built-in speakers, the microphone track carries the other side at about the level of the user's voice (T6). Transcribing it as is would duplicate their words under the user's name. Echo is removed before transcription, using the call track as the reference: at 16 kHz, an adaptive filter of 64 ms (NLMS), then an attenuation of each frequency where the remaining echo dominates, skipped for every 30 s slice without an echo. On T6 and on a second 14-minute call played louder, the sentences of the other side that macOS's own speech recognition still finds in the microphone track go from 95 to 1 out of 99, and from 110 to 2 out of 113. It still finds 56 of the user's 57 words and 94 of 99 when they speak alone, 113 of 130 and 15 of 22 while the other side speaks. One hour of call takes about 10 s on an M3 Pro. The recording view does not warn about the speakers: the reminder would come back at every call, for something Bilby already handles afterwards.
- Call audio is quiet: it is normalized before transcription.
- Minimum macOS stays 14.2. In a macOS 14.2 (23C64) virtual machine on 2026-12-14, the System Audio Recording prompt exists, a denial gives all-zero buffers without an error as on 27, and the global tap that excludes Bilby captures another process at its exact level. Capture follows three rules there:
  1. Request the microphone before starting the tap. On 14.2 the aggregate device also triggers the microphone prompt, and the tap delivers nothing while it is shown.
  2. Never call `AudioDeviceStart` on the main actor: it returns only once the user has answered the prompt (22.7 s measured).
  3. Place each track with the `mHostTime` of its first buffer, never by counting buffers: 14.2 delivers no buffer before the first captured sound, where 27 delivers zeros.
- Not covered by these measurements: macOS 14 on a real Mac (14.2 was measured in a virtual machine only), macOS 15, Intel Macs, call apps other than Discord, wired headsets, and AVAudioEngine's voice processing.
