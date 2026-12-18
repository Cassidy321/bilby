# 4. Transcription engines

Date: 2026-12-11
Status: Accepted

## Context

Bilby has no engine of its own: users plug in the service they choose, with a base URL, an API key and a model, in the shape of OpenAI's `POST /audio/transcriptions`. No provider name may appear in a code path.

The shape is shared, the details are not (official documentation, read on 2026-12-10):

| Engine | Max upload | Times | Speakers |
|---|---|---|---|
| Mistral `voxtral-mini-transcribe-3` | not stated per model | segments only, `timestamp_granularities=segment` | `diarize=true`, label in `speaker_id` |
| Groq `whisper-large-v3(-turbo)` | 25 MB free tier, 100 MB paid | segments and words, `response_format=verbose_json` | none |
| OpenAI `whisper-1` | 25 MB | segments and words, `verbose_json` | none |
| OpenAI `gpt-4o-transcribe-diarize` | 25 MB | segments | `speaker`, with `response_format=diarized_json` |
| OpenAI `gpt-transcribe` | 25 MB | none documented | none documented |
| Ollama, speaches (local servers) | | to check per server | |

OpenAI deprecated every model that returns times on 2026-08-26; they shut down on 2027-02-26.

Sources: [OpenAI deprecations](https://developers.openai.com/api/docs/deprecations), [OpenAI speech to text](https://developers.openai.com/api/docs/guides/speech-to-text), [OpenAI API reference](https://developers.openai.com/api/reference/resources/audio/subresources/transcriptions/methods/create), [Mistral transcription](https://docs.mistral.ai/studio/audio/speech-to-text/transcribe-files), [Mistral Voxtral 3 migration](https://docs.mistral.ai/studio/audio/migrate-from-voxtral-2), [Groq speech to text](https://console.groq.com/docs/speech-to-text), [Ollama OpenAI compatibility](https://docs.ollama.com/api/openai-compatibility), [speaches](https://speaches.ai/usage/speech-to-text/).

## Decision

### Accounts and engines

Two levels, so a key is entered once and models can be switched in a click:

- An **account** is a base URL and an optional API key. The key lives in the Keychain only, under the account's id. A local server has no key.
- An **engine** is an account, a model, extra parameters, an upload limit and a name chosen by the user ("Voxtral mini", "Voxtral small, careful"). Users keep as many engines as they want; one is the default.

A transcription uses the default engine at the moment the user asks for it (drop, import, Transcribe, Try Again); changing the default later does not touch it. The default is chosen in one place, the engine menu or the settings, never in the import window. Every transcription records the engine it came from (ADR 3).

Accounts and engines, without keys, are stored in `Application Support/Bilby/engines.json`.

### Presets

Adding an engine starts from a preset or from scratch. A preset fills in the base URL, a suggested model, the extra parameters and the upload limit; the user adds the key. **Every field stays editable, the model included**: a preset never limits which models can be used. Presets in the first release: Mistral, Groq, local server. OpenAI can be added by hand.

Presets are data (a bundled JSON file), not code paths.

### Request

`POST {baseURL}/audio/transcriptions`, `multipart/form-data`:
- `file`: the audio, `model`: the engine's model;
- every extra parameter as its own form field, name and value as typed, repeated fields allowed (`timestamp_granularities[]`).
- `Authorization: Bearer <key>` when the account has a key.

HTTPS is required, except for loopback and local network addresses (`NSAllowsLocalNetworking`). Since macOS 14, App Transport Security blocks IP addresses unless that key is set, and since macOS 15 reaching a server on the local network also asks the user for the Local Network permission, explained by `NSLocalNetworkUsageDescription`.

The upload is a temporary copy of `audio.m4a` re-encoded to AAC mono at 16 kHz, 32 kbit/s: about 15 MB per hour, so most meetings fit a 25 MB limit in one request. Whisper models work at 16 kHz internally ([source](https://github.com/openai/whisper/blob/main/whisper/audio.py)). The copy is deleted after the transcription. A recorded call is sent as two uploads, one per track (ADR 5).

### Chunks

Audio is split only when the upload is larger than the engine's limit. Cuts fall on the quietest point near each limit, so a word is not split. Segment and word times are shifted by the chunk's offset. Speaker labels are prefixed with the chunk number (`2:speaker_1`), because engines number speakers per request: a label from one chunk does not match the same label in another. For a recorded call, the limit applies to each track's upload, and the cut falls on the quietest 100 ms of its speech, near enough to the target for every chunk to stay under the limit.

### Response

Read tolerantly, never failing on an unknown field:
- `text` when present;
- `segments[]` with `start`, `end`, `text`, and the speaker in `speaker` or `speaker_id`;
- `words[]`, at the top level or per segment, with `start`, `end`, and `word` or `text`.

Real calls to Mistral on 2026-12-11 confirmed this shape (`speaker_id`, empty `segments` without times, text starting with a space). Without `timestamp_granularities`, the answer dropped about 40 % of the dialogue, so presets always ask for segments. Mistral also accepts the OpenAI spelling `timestamp_granularities[]`.

The `timing` of the transcript (ADR 3) is `word` if words came back, `segment` if only segments did, `none` otherwise. For a recorded call, it is the weaker of the two tracks, without counting an empty one. A transcript without times is kept, marked as such, and the app explains that this engine cannot sync the text with the audio.

### Errors

Each failure is put in one class, with one action in the interface:

| Class | Cause | Action |
|---|---|---|
| `offline` | no network, DNS, no connection | Retry |
| `timedOut` | connected, but no answer in time | Retry |
| `server` | HTTP 5xx | Retry |
| `rateLimited` | HTTP 429 | Retry later, after `Retry-After` when given |
| `unauthorized` | HTTP 401, 403 | Change the key, which retries every meeting the account refused, except the ones that would lose corrections or names (ADR 6) |
| `tooLarge` | HTTP 413 | Limit uploads to 25 MB and retry; halve a limit already at 25 MB or less, down to 1 MB |
| `rejected` | HTTP 400, 404, 415, 422 | Edit the engine (model, parameters), or retry |
| `unreadable` | 2xx with no text; for a track of a recorded call, 2xx with neither `text` nor `segments` | Edit the engine, or retry |
| `local` | the upload could not be prepared on the Mac | Retry |
| `audioUnreadable` | the meeting's audio is missing or has no sound | Show it in the Finder, or retry |
| `noSpeech` | no speech in a recorded call: none found on the Mac, or an empty answer for every upload | Show it in the Finder, or retry |

A failure is forgotten when its cause changes: a new key for the account clears `unauthorized`, a new model, parameters or upload limit clears that engine's `rejected`, `unreadable` and `tooLarge`. This holds for a request already sent with the old key or settings. The meeting goes back to `none`, or to its last transcript.

An empty text for one track of a call is not a failure: a microphone that only heard a keyboard gives one. When one track fails, Bilby waits for the other and keeps its answer in memory, so a retry only sends the missing track. A new key or upload limit keeps that answer; another URL, model or parameters, a cancel or a restart does not. When both tracks fail, the failure shown is the one the user can fix (`unauthorized`, `tooLarge`), else the microphone's.

`alreadyRunning` is shown when a second transcription of the same meeting is refused. It is never written to `meeting.json`.

The server's message is shown to the user when it helps (a wrong model name), never written to the logs or to disk. The key is masked in it.

### Test

The Test button sends three seconds of synthesized speech for real, because `GET /models` is not available everywhere. It reports three things: the engine answers, it returns times (segment or word), it separates speakers. An engine without times is allowed, with a warning before the first transcription.

## Consequences

- One HTTP code path for every engine. Supporting a new provider is a preset, not code.
- Users who type parameters by hand can get a transcript without times; the Test button and the transcript's `timing` make it visible instead of silent.
- Chunked transcripts lose speaker continuity across chunks. Engines with large limits (Mistral) avoid chunks for most meetings.
- The Test costs a few seconds of transcription on paid engines (Groq bills at least 10 seconds).
- On-device engines (Apple `SpeechTranscriber`, models downloaded in the app) are not part of this ADR. They would be another kind of engine behind the same "engine" choice, decided in their own ADR.
- The OpenAI shutdown of 2027-02-26 needs no app update: no OpenAI preset ships.
