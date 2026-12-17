# 3. Meeting folder format

Date: 2026-12-11
Status: Accepted

## Context

A meeting is the unit of Bilby: an audio file, its transcription, later its summary. The product rule is that files are the source of truth, not a database. Whatever lands on disk in the first release has to stay readable in every later one, because users keep their meetings across updates.

Two later milestones constrain the format now:
- The synced transcript editor needs a time for every piece of text. Engines do not agree on the unit: Mistral only times segments, Groq and OpenAI `whisper-1` also time words, OpenAI's current `gpt-transcribe` documents neither (see ADR 4).
- Call recording adds two raw tracks, the microphone and the system audio (ADR 1).

## Decision

### Location

Meetings live in `Application Support/Bilby/Meetings/` inside the app container. The App Sandbox grants it without any entitlement. Choosing a visible folder can come later as a setting.

Each meeting is one folder named after a UUID. The title lives in `meeting.json`, so renaming a meeting moves nothing.

A deleted meeting moves, folder and all, to `Application Support/Bilby/Deleted/`, next to `Meetings/`, and Bilby lists it under Recently Deleted. Recovering it moves the folder back. Bilby erases a folder at launch or at midnight once more than 30 calendar days have passed since its deletion, so a meeting always stays at least 30 full days. Nothing goes to the Mac's Trash: from the sandbox, the Finder cannot put a folder back, and the folder name says nothing to the user.

### Files

| File | Written | Content |
|---|---|---|
| `meeting.json` | always | metadata and transcription state |
| `audio.m4a` | once the import or the recording is ready | the audio played back, and sent to engines for an import or when an engine returns no times |
| `microphone.m4a`, `system.m4a` | recorded calls only, for each track that has sound | the raw tracks, on the timeline of `audio.m4a` |
| `transcript.json` | after a transcription | segments with times and speakers |
| `transcript.raw.json` | after a transcription | the engine responses, untouched |
| `edits.json` | once a voice is named or the text corrected | the user's corrections and voice names, applied over `transcript.json` (ADR 6) |
| `summary.json` | not yet | |

An imported file is converted to `audio.m4a` (AAC, mono) and the original is not kept: one format to play and to send. A video file keeps only its audio.

A recorded call is written as ADR 5 describes, with `recording.json` and an optional `track` field in `transcript.json`.

### `meeting.json`

```json
{
  "formatVersion": 1,
  "id": "8F1C2A4E-5B7D-4C1E-9A3F-2D6B8E0C1F47",
  "title": "Weekly sync",
  "createdAt": "2026-12-11T09:30:00Z",
  "origin": { "kind": "imported", "fileName": "weekly-sync.mp3" },
  "duration": 2537.4,
  "transcription": { "state": "failed", "error": "unauthorized", "engineId": "E2B1…" }
}
```

`duration` is 0 until the audio is in place: the import is converted, or the recording is assembled (ADR 5).

`transcription.state` is one of `none`, `queued`, `running`, `done`, `failed`. `error` names the class of failure from ADR 4, never a raw server message. At launch, a meeting left in `queued` or `running` goes back to `none`: the app never sends audio by itself after a restart.

Optional fields, absent from the files written before them, which stay readable without a new `formatVersion`. A value of `error` or `result` that an older Bilby does not know is ignored, so the meeting stays listed:

| Field | Content |
|---|---|
| `origin.fileSize` | size of the imported file, or of all the segments of a recording, in bytes |
| `transcription.httpStatus` | HTTP status of a failure, so the app can still name it after a restart |
| `transcription.result` | what the last transcription gave, for the meeting list: `engine` (as in `transcript.json`), `timing`, `voices` when the engine separated them in one upload, `finishedAt`, and `elapsed`, the seconds spent waiting for the engine once the audio was sent. For a recorded call, the microphone counts as one voice and the call as at least one, and `elapsed` is the longer wait of the two tracks. When the user joins, separates or adds voices, `voices` follows (ADR 6) |
| `deletedAt` | when the meeting was deleted, written before its folder moves to `Deleted/` and removed when it comes back. A meeting from a newer Bilby is never rewritten: its folder's modification date stands in |

```json
"transcription": {
  "state": "done",
  "engineId": "E2B1…",
  "result": {
    "engine": { "name": "Voxtral mini", "baseURL": "https://api.mistral.ai/v1", "model": "voxtral-mini-transcribe-3" },
    "timing": "segment",
    "voices": 3,
    "finishedAt": "2026-12-11T09:41:12Z",
    "elapsed": 65.2
  }
}
```

### `transcript.json`

```json
{
  "formatVersion": 1,
  "createdAt": "2026-12-11T09:41:12Z",
  "engine": { "name": "Voxtral mini", "baseURL": "https://api.mistral.ai/v1", "model": "voxtral-mini-transcribe-3" },
  "language": "fr",
  "timing": "segment",
  "segments": [
    { "start": 0.0, "end": 4.2, "speaker": "speaker_1", "text": "On commence par le budget." },
    { "start": 4.2, "end": 7.9, "speaker": "speaker_2", "text": "Oui, j'ai les chiffres.",
      "words": [{ "start": 4.2, "end": 4.5, "text": "Oui" }] }
  ]
}
```

- Times are seconds from the start of `audio.m4a`, as numbers.
- `timing` is `word`, `segment` or `none`. The player marks the segment being read, and the word too when the engine timed it. Bilby never guesses the time of a word. With `none`, the transcription is plain text and the app says so.
- `speaker` is the engine's label, kept as is. The names the user gives ("Camille") live in `edits.json`. A label can be someone else in the next transcription, so a new one finds the names again by time, and can lose some (ADR 6).
- `words` is present only when the engine returned word times.
- `track` is present on the segments of a call sent as two tracks: `microphone` or `system` (ADR 5). The interface names the microphone "Me", whatever label the engine gave it.
- No API key, no request header, nothing but what the engine answered and which engine it was.

### `transcript.raw.json`

The engine responses as received, with the offset of each chunk when the audio was split (ADR 4). For a call sent as two tracks, each response also has its `track` and its `map`, the pieces of speech it was made of: `uploadStart`, `callStart` and `duration`, in seconds. `offset` is then the chunk's place in that track's upload. Parsing can improve later without paying for a new transcription. It stays in the meeting folder and is never logged.

### Versions

Every JSON file carries `formatVersion`. The app reads every version it has ever written and writes only the latest. A file with a newer version than the app knows is opened read-only, with a message to update Bilby.

## Consequences

- No database and no index: the meeting list reads every `meeting.json` at launch. To be measured with a few hundred meetings; an index can be added later as a cache, never as the source of truth.
- The format is public in practice: users can open these files, scripts can read them. Changing a field means a new `formatVersion` and a reader for the old one.
- Bilby needs no new entitlement for this ADR: imports are read with `com.apple.security.files.user-selected.read-only`, and the container is writable.
