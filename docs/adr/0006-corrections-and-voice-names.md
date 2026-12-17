# 6. Corrections and voice names

Date: 2026-12-17
Status: Accepted

## Context

An engine mishears names, numbers voices instead of naming them, and sometimes gives a sentence to the wrong person. Before copying a transcript, the user names the voices, joins two voices that are the same person, gives a passage to someone else and corrects the text.

Two things make this a question of format:
- **Labels mean nothing outside one request.** `speaker_1` can be someone else in the next transcription. When the audio is sent in chunks, the same person comes back as `1:speaker_1` and `2:speaker_1` (ADR 4), so joining voices is a need, not a comfort.
- **Corrections are the user's own work.** A transcription can be paid for again; an hour of corrections cannot.

## Decision

### `edits.json`

Corrections and names live in their own file in the meeting folder. `transcript.json` and `transcript.raw.json` stay as the engine gave them, and Bilby applies `edits.json` on top when it opens the meeting. The engine's text is then always there to go back to, and saving a correction rewrites a small file instead of the whole transcript.

```json
{
  "formatVersion": 1,
  "transcriptCreatedAt": "2026-12-11T09:41:12Z",
  "voices": [
    { "id": 1, "track": "system", "speaker": "speaker_1", "name": "Camille" },
    { "id": 2, "track": "system", "speaker": "speaker_3", "sameAs": 1 },
    { "id": 3, "track": "microphone", "name": "Alix" },
    { "id": 4, "name": "Mahaut" }
  ],
  "segments": [
    { "index": 6, "text": "On attend la réponse de Mahaut." },
    { "index": 12, "voice": 4 }
  ]
}
```

- `transcriptCreatedAt` is the `createdAt` of the `transcript.json` these edits belong to. Segment numbers and labels only mean something in that file.
- `voices` lists the voices that were named or joined, or that a segment points to.
  - `track` and `speaker` are copied from the segments of that voice. The microphone has no `speaker`, since it is one voice whatever the engine says (ADR 3). A call whose voices the engine did not separate has only its `track`. A voice with neither was added by the user.
  - `id` is a number, because a label is free text from the engine: `track/speaker` as one string could be read two ways.
  - `sameAs` joins a voice to another one, which is never joined itself: joining a voice that others are joined to points them all to the new one. The joined voice keeps its own `name`, so separating them gives it back.
- `segments` lists the corrected segments by their place in `transcript.json`, from 0, at most once each. `text` replaces the engine's text, and an empty one removes it. `voice` gives this segment alone to another voice, which can be a joined one.
- A voice without a name has none in the file. "Voice 2" is counted from the engine's labels, before any edit, and the voices the user added come after. Joining two voices renumbers nothing.

**One entry per segment, not per paragraph.** A paragraph on screen is several segments, grouped by voice and pauses. Giving one of them to someone else changes the groups, so ranges would end up overlapping. When the user corrects a paragraph, Bilby compares it with its segments and stores only the ones that changed. Text typed across two segments goes to the first. The other way round, a line break in the engine's text can make two paragraphs of one segment: they share one entry, so giving one to someone else gives both. Each segment keeps the engine's time, and a corrected one no longer uses the times of its words. Bilby never makes up a time.

A segment has one voice. Splitting a segment between two people is not possible in this version.

Taking back the last edit leaves two empty lists rather than deleting the file: one way to write, not two. A transcription without times can be neither corrected nor given names.

### Writing

- When the user validates, not at each letter. The new text shows first, then the file is replaced atomically off the main actor, like `meeting.json`.
- The edits of a meeting are written one after the other, in the same queue as its renaming and its deletion.
- **If a write fails**, the text stays on screen with a message and Try Again. Edits not yet saved are kept in memory, even when another meeting is opened, and the next write of that meeting carries them all.
- **Quitting, closing the window or deleting the meeting** first keeps what is being typed and waits for the write. If it fails, Bilby stays open, or keeps the meeting, and says so. When macOS logs out or shuts down, Bilby waits for the write but is not held back by a failed one.
- An edit carries the `createdAt` of the transcript it was made on. If `transcript.json` has another one by then, the edit is not written, since its numbers would land on other sentences, and what was typed stays on screen.
- **The number of voices** in the meeting list is `transcription.result.voices` in `meeting.json`. When that field is there, Bilby updates it after `edits.json`: the voices that still have a segment, joined ones counted once. The list keeps reading one file per meeting. A crash between the two leaves a wrong count until the next edit, nothing worse.
- No name and no text is ever logged.

### Transcribing again

**Corrections are lost, so Bilby asks first.** A corrected text has no safe place in a new one. The question comes up as soon as one segment has a `text` or a `voice`. Names alone do not raise it, since Bilby puts them back.

The rule holds for every way to transcribe again: Transcribe Again, Try Again, a lower upload limit, a first engine added. A failed attempt keeps the old text, which can be corrected before the next one, so an earlier yes does not count. A new key restarts every meeting the account refused (ADR 4). That restart skips the corrected ones: they go back to their text, with Transcribe Again.

From the click, or the yes, to the result, the old text stays on screen and neither the text nor the voices can be changed, even in a meeting without corrections. Otherwise an edit made meanwhile would be lost without a question. A failure or a cancel changes nothing. Cancelling stops being possible just before the first file is written, and once `transcript.json` is replaced the transcription is done: if `edits.json` then fails, it is an unsaved edit like any other.

**Names come back by time, not by label.** When the answer arrives, Bilby reads the old transcript and its edits and adds up, for each new label, the time it shares with each old voice, joined voices and given passages included:
- the microphone keeps the name it had without any count: it is a track, not a label;
- another label takes the name of an old voice when that voice covers at least 80 % of the time the label shares with all of them, unnamed ones included, and at least 5 seconds. When both transcripts have tracks, only the same track is compared, so people talking over each other do not blur the count;
- two labels that find the same name are joined, which puts back together a person split between chunks;
- a call that was one single voice gives its name back only if the new transcription does not separate it either. Four people would otherwise all be called "Client";
- a label that finds no name is "Voice 2" again.

80 % and 5 seconds are provisional. They are to be measured on real calls before the code that uses them ships, and they are not part of the format.

When the new transcription has no times, there is nothing to compare and no voice to name: every name is lost, the microphone's included, because such an engine receives the two tracks mixed (ADR 5).

**Order.** The names are worked out in memory, then `transcript.raw.json` and `transcript.json` are written, then `edits.json` with the names and no corrections. A crash just before the last write leaves edits that belong to the old transcript: the names have to be typed again, and the corrections were already given up with the yes. A second file written ahead would close this gap, but it is too rare to pay for, and it can be added later without changing this format.

Anything else that replaces `transcript.json`, such as reading `transcript.raw.json` again with a better parser, follows these same rules. **Every replacement gets a new `createdAt`**, even when the engine's answer is the same: it is the only link between the two files, and with the old date the corrections would land on other sentences.

### A file that does not fit

| `edits.json` | What Bilby does |
|---|---|
| absent | nothing was corrected |
| belongs to another transcript, is not JSON, or breaks a rule above (an unknown or repeated `id`, a segment that does not exist or comes twice, a chain of `sameAs`, a label the transcript does not have) | shows the engine's text and says that the corrections could not be applied. Before the next write, the file is renamed `edits.old.json`, or the next free name, never over another one |
| cannot be read right now | shows the engine's text and says so. Nothing can be edited or transcribed again until it can be read |
| newer `formatVersion` | asks to update Bilby, as for a newer `transcript.json`. Nothing can be edited or transcribed again |

Only a missing file means "no corrections". When the edits cannot be applied, or when the old transcript is missing or damaged, names cannot be put back: Bilby asks before transcribing again, even for names alone, and renames the file instead of replacing it.

Edits are applied whole or not at all: half of them could put the wrong name on a sentence, and the user would send it.

**Every new field raises `formatVersion`.** This is stricter than ADR 3, where an optional field can be added without a new version. Bilby rewrites the whole file at each edit, so an older version would drop the field it does not know. In `meeting.json`, Bilby can find or ask for that value again. Here it would be the user's own work.

## Alternatives considered

- **Names and corrections inside `transcript.json`**: every correction would rewrite the whole transcript, and the engine's text would have to be kept twice to go back to it.
- **The moments each voice speaks, kept in `edits.json`**, to find the names after a crash during a new transcription. The old transcript is still on disk when Bilby needs them, so this would be a field to maintain forever for that crash alone.
- **The original text next to each correction**, to find its place in another transcript. `transcript.json` already has it, and a correction is never carried over.
- **Carrying corrections over to the new text**: two engines cut and write the same sentence differently. A correction put in the wrong place is worse than one the user knows is gone.
- **Names matched by label** after a new transcription: they would end up on someone else without a warning.

## Consequences

- The folder has two files to read to show a meeting. The list still needs only `meeting.json`.
- Names suggested from other meetings come from their `edits.json`, read after the list is shown. There is no address book to keep in step.
- A script that reads `transcript.json` gets the engine's text, not the corrected one. It has to apply `edits.json` itself.
- A very short voice, under 5 seconds, loses its name in every new transcription.
