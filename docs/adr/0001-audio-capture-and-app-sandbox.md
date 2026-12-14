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

## Decision

Keep the App Sandbox: capture with and without it is identical (T1, T2).

Record the call with one global process tap that excludes Bilby, inside a private aggregate device, kept for the whole recording. Output changes do not require recreating it (T4).

Record the microphone with AVAudioEngine on the system default input and follow it when it changes. On `AVAudioEngineConfigurationChange`, wait until the configuration has been stable for 1 s before restarting, then retry with an increasing delay. Each restart opens a new segment placed on the recording timeline at its start time, so the microphone stays aligned with the call track.

Record both tracks raw and separately. Echo removal and normalization happen after recording, never at capture.

## Consequences

- Entitlements: `com.apple.security.app-sandbox` stays. `com.apple.security.device.audio-input` (`ENABLE_RESOURCE_ACCESS_AUDIO_INPUT`), `NSMicrophoneUsageDescription` and `NSAudioCaptureUsageDescription` are added with the capture code in milestone 2. `NSAudioCaptureUsageDescription` is not offered by Xcode's Info tab and must be written by hand; without it, the tap delivers zeros.
- All-zero buffers do not prove a missing permission: Discord itself outputs exact digital silence when nobody speaks (T5, T6). If the call track has delivered only zero buffers since the recording started, after a grace period longer than the permission prompt, the recording view says that no call audio has been received and links to System Settings. It does not claim that the permission is missing.
- If the microphone cannot be restarted, the recording view says that the microphone was lost while the call track keeps recording.
- Bilby records the microphone even when the user is muted in the call app (T5). The recording view says so, and Bilby gets its own mute control for the microphone track.
- On the built-in speakers, the microphone track carries the other side at about the level of the user's voice (T6). Transcribing it as is would duplicate their words under the user's name. Echo is removed before transcription, using the call track as the reference; the method is chosen and measured in milestone 2. The recording view recommends headphones when the output is the built-in speakers.
- Call audio is quiet: it is normalized before transcription.
- Minimum macOS stays 14.2. In a macOS 14.2 (23C64) virtual machine on 2026-12-14, the System Audio Recording prompt exists, a denial gives all-zero buffers without an error as on 27, and the global tap that excludes Bilby captures another process at its exact level. Capture follows three rules there:
  1. Request the microphone before starting the tap. On 14.2 the aggregate device also triggers the microphone prompt, and the tap delivers nothing while it is shown.
  2. Never call `AudioDeviceStart` on the main actor: it returns only once the user has answered the prompt (22.7 s measured).
  3. Place each track with the `mHostTime` of its first buffer, never by counting buffers: 14.2 delivers no buffer before the first captured sound, where 27 delivers zeros.
- Not covered by these measurements: macOS 14 on a real Mac (14.2 was measured in a virtual machine only), macOS 15, Intel Macs, call apps other than Discord, wired headsets, and AVAudioEngine's voice processing.
