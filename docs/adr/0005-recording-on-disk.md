# 5. Recording on disk

Date: 2026-12-14
Status: Accepted

## Context

A recorded call is two tracks, the microphone and the system audio, and each track is cut into segments: every restart of the microphone after a device change opens a new one (ADR 1). The audio has to survive a crash in the middle of a one-hour call, and the result has to fit the meeting folder of ADR 3, which already names `microphone.m4a` and `system.m4a`. Like the rest of the folder, what lands on disk stays readable in every later Bilby.

On 2026-12-14 we measured which formats survive a crash (MacBook Pro M3 Pro, macOS 27.2). A throwaway tool wrote 30 s of a synthesized tone to seven files at once with `ExtAudioFile` and was killed with `kill -9`. Each file was then read back with `AVAudioFile`.

| Format | Size for 30 s | After `kill -9` |
|---|---|---|
| 16-bit PCM in CAF | 2,816 KiB | reads 30.00 s of 30 |
| AAC in ADTS (`.aac`) | 185 KiB | reads 29.99 s; `afinfo` estimates 68 s, as there is no index |
| AAC in m4a | 236 KiB | unreadable |
| AAC in CAF | 204 KiB | unreadable (-66567), 0 packets |
| ALAC in CAF | 603 KiB | unreadable (-66567), 0 packets |
| FLAC | 525 KiB | unreadable |
| 16-bit PCM in WAV | 2,816 KiB | unreadable (-39), the size is never written in the header |

CAF was designed for this. An Audio Data chunk of size -1 runs to the end of the file, so a reader finds the audio even when the header was never finalized. A WAV or AIFF file interrupted before its header is updated is unusable ([CAF overview](https://developer.apple.com/library/mac/documentation/musicaudio/Reference/CAFSpec/CAF_overview/CAF_overview.html), [CAF specification](https://developer.apple.com/library/archive/documentation/MusicAudio/Reference/CAFSpec/CAF_spec/CAF_spec.html)). An Apple engineer gives the same advice for recordings that must survive a crash: stream PCM to disk as it is captured, and keep each fragment's start time to put the fragments back together ([Apple Developer Forums](https://developer.apple.com/forums/thread/766774)).

## Decision

### During the call

At the click on Record, Bilby creates the meeting folder (ADR 3) with `meeting.json` and `recording.json`, so the meeting is listed at once. `origin.kind` is `recorded` and the transcription is `none`.

Each track is written as 16-bit PCM in CAF, mono, at the rate its source delivers. There is one file per track and per segment: `microphone-1.caf`, `microphone-2.caf`, `system-1.caf`. 16 bits instead of the sources' 32-bit float halves the size. The quietest signal in ADR 1, the user's voice alone at −47 dBFS, still sits about 50 dB above the 16-bit noise floor.

A writer outside the real-time audio thread appends the captured audio at least once per second. Every 10 seconds it flushes the files to the drive with `F_FULLFSYNC`, because `fsync` alone stops at the drive's cache (`man 2 fsync`). A crash of Bilby loses at most the last second. A kernel panic or a power cut loses at most about the last 10 seconds.

### `recording.json`

```json
{
  "formatVersion": 1,
  "startedAt": "2026-12-14T10:42:07Z",
  "stopReason": "user",
  "segments": [
    { "track": "microphone", "file": "microphone-1.caf", "start": 0.0 },
    { "track": "system", "file": "system-1.caf", "start": 0.42 },
    { "track": "microphone", "file": "microphone-2.caf", "start": 980.6 }
  ],
  "gaps": [
    { "track": "microphone", "start": 541.3, "end": 980.6, "reason": "unavailable" }
  ]
}
```

- Times are seconds from `startedAt`, the click on Record. A segment's `start` is the host time of its first buffer (`mHostTime`), converted to `mach_continuous_time`, which keeps counting while the Mac sleeps. A sleep during a recording then shows as a gap, not as a shorter call.
- A segment is added before its file is created, so every CAF file on disk is listed. The file's length gives the segment's end.
- A gap is written without `end` when it opens. Its `end` is written when the track comes back or the recording stops. Nothing is written to a track during a gap. `reason` is one of:
  - `unavailable`: no device, a restart after a device change, or a failed tap;
  - `muted`: Bilby's own microphone mute (ADR 1);
  - `paused`: a pause closes the files and the end of the pause opens new segments. The recorder can do it, but no screen offers it: Stop ends the recording at once.
- `stopReason` is written when the recording ends: `user`, `lowDisk` or `interrupted`.
- `heardNothingFromTheCall` is `true` when a call was found and not a single sound came from it in the 45 seconds after it was found or in the rest of the recording, the rule of the "Nothing heard from the call" alert. It is written as soon as that alert would show, removed if the call is heard after it, and set again when the recording ends. Otherwise the field is absent: no call, a call heard, or a folder written before the field, which reads as `false`. Bilby cannot know why the call was silent, so the field never names a cause. A Bilby that predates the field ignores it, and `formatVersion` stays 1.
- The file is replaced atomically at each change and follows the version rules of ADR 3. It stays in the folder after assembly as the record of the gaps.

### After the stop

When the recording has ended, Bilby assembles each track into `microphone.m4a` and `system.m4a`, in the format of `audio.m4a` for imported files (AAC, mono, 64 kbit/s). Both files start at `startedAt`. Silence fills the time before a track's first segment, its gaps and its end, so the tracks, the transcript and playback share one timeline and one duration: the end of the last segment. Every segment is resampled to the file's rate. A segment that starts before the previous one ends loses the part they share, so its sound stays on the clock. A segment whose file is missing or empty is a gap. A track without any sound has no file.

`audio.m4a` is still written, as the mix of the two tracks: echo removed from the microphone (ADR 1), both leveled. It is what the meeting plays, and what an engine without times receives. The raw tracks cannot be played together as they are:
- in T6 of ADR 1, the user's voice sat about 20 dB below the call;
- on the built-in speakers, the echo in the microphone track was louder than the voice;
- AVFoundation's audio mix can only lower a track ([volume between 0.0 and 1.0](https://developer.apple.com/documentation/avfoundation/avmutableaudiomixinputparameters/setvolume(_:at:))).

Without the mix, leveling and echo removal would have to run during playback. `audio.m4a` comes from the raw tracks, so it can be rebuilt when echo removal improves.

How the mix is made:
- **Echo** is removed at 16 kHz, separately from each segment start to the next, on either track: a new segment can mean a new device or a new offset, so a new echo path. The voice is also cut where a microphone gap starts, for the echo, the level and the background noise alike: the digital silence of a mute, counted with the speech before it, hid that the speech held an echo and made room noise pass for speech. The cleaned voice goes through a temporary file at 16 kHz, 16-bit, deleted as soon as it is open, so a crash leaves nothing behind.
- **Treble** comes back from the microphone: above 8 kHz, the original is multiplied, every 10 ms, by the share of energy that echo removal let through. On T6 of ADR 1, from 8 to 12 kHz, the voice stays at −74.0 dB and the echo falls from −65.6 to −91.7 dB.
- **Level**: one fixed gain per microphone segment and one for the call bring speech to −20 dBFS, with at most 30 dB of gain. A segment without speech keeps the gain of the previous one. A gain never lifts the background noise above −45 dBFS, so the noisy microphone of someone who only listens stays far below the call. Peaks above −2 dBFS are softened. No gain follows the voice, which would make the background noise breathe.

The three files are written in parallel, with progress, and the work can be cancelled at any block. One hour of call takes 20 s and about 75 MB of memory (T6 of ADR 1 played end to end, M3 Pro, release build).

Transcription always reads the m4a tracks, never the CAF files, so trying again later goes through the same code. The codec costs little. With the echo removed from each version of T6, then Apple's on-device recognition:

| Echo removed from | The other person's sentences left in the microphone (of 99) | The user's words kept, alone (of 57) | The user's words kept, over the other person (of 130) |
|---|---|---|---|
| CAF files | 1 | 56 | 111 |
| m4a tracks | 1 | 54 | 112 |

The CAF files are the only copy of the call until the three files are safe, so the order is fixed:
1. `recording.json` gets its `stopReason`, if it has none;
2. the files are written under temporary names, flushed to the drive with `F_FULLFSYNC`, opened again and decoded to their end;
3. they are moved into place and the folder is flushed;
4. `meeting.json` gets its `duration` and `origin.fileSize`;
5. the CAF files are deleted.

**`duration` above 0 means assembled.** A folder with CAF files and no `duration` is assembled again from the start, over whatever is there. With a `duration`, the CAF files left are deleted and nothing is rebuilt: after a crash during step 5, some are already gone, and a new assembly would replace whole tracks with partial ones.

When in doubt, assembly stops and keeps the CAF files: a segment with audio that cannot be read or that its header hides, a segment placed before the start or more than 7 days after it, a segment that changed since it was opened, a track missing next to a `duration`.

The folder is locked with `flock`, by the recorder until the recording stops, then by the assembly while it works. A running or paused recording is never assembled, and no recording is assembled twice at once, even by two copies of Bilby. The system releases the lock when the process dies.

### Recovery at launch

A crash, a force quit or a power cut leaves the CAF files in the meeting folder. At launch, once the list is shown, Bilby finds these folders and, outside the main actor:
1. reads each CAF file to its end, the last complete frame written, whatever its header says;
2. ends the recording at the latest segment end, closes any open gap there, and sets `stopReason` to `interrupted` unless a reason is already there. A `heardNothingFromTheCall` written during the call is removed if a system segment holds a single sample that is not zero, so a crash just after the call was first heard never claims it was not;
3. assembles the tracks as after a stop, or only deletes the CAF files left if `duration` is set.

Stop and Quit, from ⌘Q during a recording, closes the files, writes `stopReason` `user` and quits at once. The next launch assembles that recording the same way. If transcriptions are running, Bilby asks about them before quitting. Logging out or shutting down never waits: the next launch finds the recording as after a crash.

The transcription stays `none`. As for any meeting after a restart, nothing is sent without a click (ADR 3).

The recording in progress is left out, and so is one that a newer Bilby wrote or that another process holds. A recording whose assembly fails keeps its CAF files: the meeting says so, and Bilby tries again at a click and at the next launch.

A recording without a single sample, such as one cut in its first second, cannot be assembled. Its `duration` stays 0, `transcription` becomes `failed` with `noSpeech` (ADR 4), and Bilby does not try it again at each launch. Nothing is deleted.

After a stop, the same assembly runs, then the transcription with the engine chosen. At most two recordings are assembled at once, without taking the place of a transcription. Cancelling during the assembly gives up the transcription only. Deleting the meeting stops the assembly and keeps the CAF files, and recovering it starts the assembly again.

### Space on disk

| | Per track | Meeting |
|---|---|---|
| During the call, 16-bit PCM at 48 kHz | 96 kB/s, 346 MB/h | 691 MB/h |
| After assembly, AAC at 64 kbit/s | 28.8 MB/h | 86 MB/h with `audio.m4a` |

Free space is read with `volumeAvailableCapacityForImportantUsageKey`, which Apple recommends for content the user asked for ([Checking volume storage capacity](https://developer.apple.com/documentation/foundation/checking-volume-storage-capacity)). Bilby:
- refuses to start below 2 GB;
- stops by itself when free space falls below 200 MB plus 210 MB per hour already recorded, so assembly always has room. It keeps everything written, with `stopReason` `lowDisk`;
- warns 800 MB before that threshold, about 53 minutes of recording before the stop.

Each hour of call takes 691 MB and raises the threshold by 210 MB. From the 2 GB floor, the warning comes after about 1 h 07 min and the stop after about 2 h.

### Transcription

- **Two uploads, one per track, sent at the same time.** The echo is removed from the microphone again, from the m4a tracks. Each upload is the track's speech joined end to end, without the silences, at the levels of `audio.m4a`, then encoded and chunked as in ADR 4. For each piece of speech, Bilby keeps its place in the upload and in the recording, and maps every time the engine returns back to the recording. A track that stayed silent, such as the system track of a recording without a call, is not sent.
- **What counts as silence in the microphone.** A microphone is never silent: on headphones, with no echo to remove, the room alone kept 99% of the track. A sound now counts as speech when it is 10 dB above the background, the level that the quietest tenth of the segment stays under, echo left out. Each microphone segment has its own background, since a new segment can mean a new microphone. In a noisy room the threshold stays 12 dB below the voice, so Bilby keeps the noise rather than lose a word. The call keeps a threshold that ignores the background: Discord already delivers digital silence (T5 and T6 of ADR 1), and a faint participant can be close to the background.

  Share of the microphone kept, compared word by word with Apple's on-device recognition of the whole track:

  | Recording | Background ignored | Background measured | The user's words lost |
  |---|---|---|---|
  | Headphones, built-in microphone, 4 min | 99% | 43% | 0 of 79 |
  | T6 of ADR 1, built-in speakers, 14 min | 66% | 28% | 0 |
  | A second call on the built-in speakers, 14 min | 57% | 13% | 0 |

  On the last two, what disappears is also the other person's words, left in the microphone by echo removal.
- **Times near a cut.** Half a second of silence is kept on each side of every piece of speech. Engines often start a sentence where the last one ended, so a start in the silence before a cut belongs to the next piece, and an end in the silence after it belongs to the previous one, with 0.25 s of allowance for the engine's own error. Without this rule, such a sentence would be placed minutes too early. A timed word never crosses a cut: it goes to the side that holds most of it, not counting the kept silence.
- **A passage across more than 2 seconds of removed silence** is split there when the engine timed the words. The text is cut after the last word said before the silence, with its closing punctuation, even when the engine writes some words differently in the text and in the list of words. Without timed words, the passage keeps its start.
- **Merged by time.** Microphone passages are "Me". System passages keep the engine's speaker labels, or are all "Call" when the engine does not separate voices.
- **An engine that returns no times** (ADR 4) cannot be merged. It receives a single upload of `audio.m4a`, the two tracks mixed, and Bilby says why. When the first answer of a call reveals it, the other upload stops and `audio.m4a` is sent; later calls go straight to one upload.
- `transcript.raw.json` keeps each response with its track and its time map, so the merge can be redone without a new transcription.

This adds one field to `transcript.json` (ADR 3). A segment gets an optional `track`, `microphone` or `system`, from which the interface names "Me". `speaker` keeps the engine's label. The field is absent for imported audio and for a single mixed upload, so `formatVersion` stays 1, and a Bilby that predates it ignores it.

```json
{ "start": 612.4, "end": 615.0, "track": "system", "speaker": "speaker_1", "text": "On reprend le budget ?" }
```

### Gaps in the transcript

A gap stays in `recording.json`. The transcript opens with the `unavailable` gaps of 10 seconds or more, as positions in the audio: "Your voice is missing from 1:52 to 2:17: no microphone. The call is complete." A click on a position plays from there, which a clock time could not promise. Shorter gaps, such as a microphone switch, stay in `recording.json` only.

Each gap is also said at its place in the text, before the first passage that starts after it: "Your voice isn't recorded here · 1:52 – 2:17". A transcript without times has no such place and only opens with the sentence. Copy takes neither of them.

Two gaps less than 10 seconds apart count as one. When both tracks miss the same moment, as when the Mac sleeps, one sentence names both. "No microphone" is only said of a gap that the call does not share, at any point. The other track is called complete only when the user stopped the recording, the transcript has words from that track and it has no gap at all, however short: a denied System Audio Recording permission leaves a silent track without a gap.

A recording that ended by itself says so first, with the time given by `startedAt` and the duration: "The recording was cut off at 11:04." for `interrupted`, and the missing space for `lowDisk`.

A recording with `heardNothingFromTheCall` and no words from the call in its transcript says so next, before the gaps: "Nothing heard from the call: only your voice was recorded." It names no cause, and the sentence on the gaps of the call alone is left out, since the whole call is missing.

### Alternatives considered

- **m4a during the call**, or any other compressed format except ADTS: unreadable after `kill -9`.
- **AAC in ADTS**, which survives the crash at 60 MB/h instead of 690:
  - the audio would be compressed a second time, because segments at different rates have to be decoded and encoded again into one m4a;
  - ADTS does not signal the encoder's priming ([TN2258](https://developer.apple.com/library/archive/technotes/tn2258/_index.html)). Read back with `AVAudioFile`, an ADTS file started 2112 frames late (44 ms at 48 kHz) while an m4a landed on the exact frame (checked on 2026-12-14). Every segment would have to be trimmed by hand to keep the tracks aligned;
  - there is no index: the duration is estimated (68 s for 30).

  The space used during the call is already guarded by the thresholds above.
- **WAV**: unreadable after a crash until its header is rewritten, a repair step CAF does not need.
- **A single mixed track**, for example a mono mix streamed to a server during the call. A network cut leaves a hole, and the speaker has to be guessed where the microphone track gives "Me" for free. Echo removal also loses the call track it needs as a reference (ADR 1).
- **A database**: ADR 3 makes files the source of truth, and CAF already survives a crash without one.

## Consequences

- No entitlement beyond ADR 1: everything is written inside the container.
- Assembly needs room before the CAF files can go: per hour of call, 86 MB for its three files and 115 MB for the cleaned voice. The stop threshold keeps 210 MB per recorded hour for it. If something else takes that space during the call, the CAF files stay, and assembly waits for free space as a recovered recording does.
- The crash test covers a crash of Bilby only. Survival of a power cut relies on the 10-second flush and was not measured.
- Engines bill both uploads. Without their silences, the two together lasted as long as the call on two real calls, and 1.4 times as long on headphones with a video that never stops talking.
- The capture (milestone 2b) writes the CAF files and `recording.json`. Assembly, recovery and the two uploads (2c) read them.
