import Foundation
import Testing

@testable import BilbyCore

struct EditsTests {
    private let created = Date(timeIntervalSince1970: 1_796_982_072)
    private let engine = EngineReference(
        name: "Voxtral mini", baseURL: URL(filePath: "/"), model: "voxtral-mini-transcribe-3")

    private func call(timing: Timing = .segment) -> Transcript {
        Transcript(
            createdAt: created, engine: engine, timing: timing,
            segments: [
                Segment(start: 0, end: 2, track: .system, speaker: "speaker_1", text: "On commence."),
                Segment(start: 2, end: 4, track: .microphone, speaker: "speaker_1", text: "Oui."),
                Segment(start: 4, end: 6, track: .system, speaker: "speaker_3", text: "Bonjour."),
            ])
    }

    private let camille = VoiceLabel(track: .system, speaker: "speaker_1")
    private let other = VoiceLabel(track: .system, speaker: "speaker_3")

    @Test func readsTheEditsOfTheADR() throws {
        let json = """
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
            """
        let edits = try BilbyJSON.decoder().decode(Edits.self, from: Data(json.utf8))

        #expect(edits.voices.count == 4)
        #expect(edits.name(of: camille) == "Camille")
        #expect(edits.name(of: other) == "Camille")
        #expect(edits.name(of: .microphone) == "Alix")
        #expect(
            edits.segments == [.init(index: 6, text: "On attend la réponse de Mahaut."), .init(index: 12, voice: 4)])
    }

    @Test func writesTheKeysOfTheADRAndAlwaysTheCurrentVersion() throws {
        let edits = Edits(transcriptCreatedAt: created).naming(camille, "Camille").naming(.microphone, "Alix")
        let json = try #require(String(data: BilbyJSON.encoder().encode(edits), encoding: .utf8))

        #expect(json.contains(#""formatVersion" : 1"#))
        #expect(json.contains(#""transcriptCreatedAt" : "2026-12-11T"#))
        #expect(json.contains(#""track" : "system""#))
        #expect(json.contains(#""speaker" : "speaker_1""#))
        #expect(json.contains(#""segments" : ["#))
        #expect(!json.contains("sameAs"))
        let microphone = try #require(edits.voices.first { $0.track == .microphone })
        #expect(microphone.speaker == nil)
        #expect(try BilbyJSON.decoder().decode(Edits.self, from: BilbyJSON.encoder().encode(edits)) == edits)
    }

    @Test func namingAddsAVoiceOnceAndClearingTheNameRemovesIt() {
        let named = Edits(transcriptCreatedAt: created).naming(camille, "Camille")
        let renamed = named.naming(camille, "Idriss")
        let cleared = renamed.naming(camille, "  ")

        #expect(named.voices == [.init(id: 1, track: .system, speaker: "speaker_1", name: "Camille")])
        #expect(renamed.voices == [.init(id: 1, track: .system, speaker: "speaker_1", name: "Idriss")])
        #expect(cleared.voices.isEmpty)
        #expect(cleared.naming(other, "Lina").naming(camille, "Mahaut").voices.map(\.id) == [1, 2])
        #expect(named.naming(other, "Lina").voices.map(\.id) == [1, 2])
    }

    @Test func aJoinedVoiceIsNamedThroughTheVoiceItJoins() {
        let edits = Edits(
            transcriptCreatedAt: created,
            voices: [
                .init(id: 1, track: .system, speaker: "speaker_1", name: "Camille"),
                .init(id: 2, track: .system, speaker: "speaker_3", name: "Lina", sameAs: 1),
            ])

        let renamed = edits.naming(other, "Mahaut")

        #expect(renamed.name(of: camille) == "Mahaut")
        #expect(renamed.voices[1].name == "Lina")
        #expect(edits.naming(camille, nil).voices.count == 2)
    }

    @Test(arguments: [
        ("  Camille  ", "Camille"), ("Jean\n  Paul", "Jean Paul"), ("", nil), ("   ", nil), ("Idriss", "Idriss"),
    ])
    func aTypedNameIsCleaned(typed: String, name: String?) {
        #expect(Edits.cleaned(typed) == name)
    }

    @Test func editsFitTheTranscriptTheyWereMadeOn() {
        let edits = Edits(transcriptCreatedAt: created).naming(camille, "Camille").naming(.microphone, "Alix")

        #expect(edits.fits(call()))
        #expect(Edits(transcriptCreatedAt: created).fits(call()))
        var later = call()
        later = Transcript(
            createdAt: created.addingTimeInterval(60), engine: engine, timing: .segment, segments: later.segments)
        #expect(!edits.fits(later))
    }

    @Test(arguments: [
        [Edits.Voice(id: 1, track: .system, speaker: "speaker_9", name: "X")],
        [Edits.Voice(id: 1, speaker: "speaker_1", name: "X")],
        [Edits.Voice(id: 1, track: .microphone, speaker: "speaker_1", name: "X")],
        [Edits.Voice(id: 1, track: .system, speaker: "speaker_1", name: "X"), Edits.Voice(id: 1, name: "Y")],
        [
            Edits.Voice(id: 1, track: .system, speaker: "speaker_1", name: "X"),
            Edits.Voice(id: 2, track: .system, speaker: "speaker_1", name: "Y"),
        ],
        [Edits.Voice(id: 1, track: .system, speaker: "speaker_1", sameAs: 1)],
        [Edits.Voice(id: 1, track: .system, speaker: "speaker_1", name: "")],
        [Edits.Voice(id: 1, track: .system, speaker: "speaker_1", name: " Camille")],
        [Edits.Voice(id: 1, track: .system, speaker: "speaker_1", name: "Jean\nPaul")],
        [Edits.Voice(id: 1, track: .system, speaker: "speaker_1", sameAs: 5)],
        [
            Edits.Voice(id: 1, track: .system, speaker: "speaker_1", sameAs: 2),
            Edits.Voice(id: 2, track: .system, speaker: "speaker_3", sameAs: 3),
            Edits.Voice(id: 3, track: .microphone, name: "Alix"),
        ],
    ])
    func voicesThatBreakARuleDoNotFit(voices: [Edits.Voice]) {
        #expect(!Edits(transcriptCreatedAt: created, voices: voices).fits(call()))
    }

    @Test(arguments: [
        [Edits.SegmentEdit(index: 3, text: "Hors du texte.")],
        [Edits.SegmentEdit(index: -1, text: "Avant le texte.")],
        [Edits.SegmentEdit(index: 1, text: "Un."), Edits.SegmentEdit(index: 1, text: "Deux.")],
        [Edits.SegmentEdit(index: 0, voice: 7)],
    ])
    func segmentsThatBreakARuleDoNotFit(segments: [Edits.SegmentEdit]) {
        #expect(!Edits(transcriptCreatedAt: created, segments: segments).fits(call()))
    }

    @Test func aVoiceAddedByTheUserHasNoLabelAndFits() {
        let edits = Edits(
            transcriptCreatedAt: created, voices: [.init(id: 1, name: "Mahaut")],
            segments: [.init(index: 2, voice: 1), .init(index: 0, text: "")])

        #expect(edits.fits(call()))
    }

    @Test func onlyTheMicrophoneKeepsItsNameInANewTranscription() {
        let edits = Edits(transcriptCreatedAt: created).naming(camille, "Camille").naming(.microphone, "Alix")
        let again = Transcript(
            createdAt: created.addingTimeInterval(600), engine: engine, timing: .segment, segments: call().segments)

        let carried = edits.carried(to: again)

        #expect(carried.transcriptCreatedAt == again.createdAt)
        #expect(carried.voices == [.init(id: 1, track: .microphone, name: "Alix")])
        #expect(carried.fits(again))
    }

    @Test func withoutTimesOrWithoutAMicrophoneNoNameIsKept() {
        let edits = Edits(transcriptCreatedAt: created).naming(.microphone, "Alix")
        let mixed = Transcript(
            createdAt: created.addingTimeInterval(600), engine: engine, timing: .none,
            segments: [Segment(track: .microphone, text: "Oui."), Segment(text: "Tout le texte.")])
        let imported = Transcript(
            createdAt: created.addingTimeInterval(600), engine: engine, timing: .segment,
            segments: [Segment(start: 0, end: 1, speaker: "speaker_1", text: "Bonjour.")])

        #expect(edits.carried(to: mixed).voices.isEmpty)
        #expect(edits.carried(to: imported).voices.isEmpty)
    }

    @Test func onlyNamesOtherThanTheMicrophoneAreLostByANewTranscription() {
        let blank = Edits(transcriptCreatedAt: created)

        #expect(!blank.losesNamesWhenTranscribedAgain)
        #expect(!blank.naming(.microphone, "Alix").losesNamesWhenTranscribedAgain)
        #expect(blank.naming(camille, "Camille").losesNamesWhenTranscribedAgain)
        #expect(blank.naming(VoiceLabel(track: .system, speaker: nil), "Client").losesNamesWhenTranscribedAgain)
    }

    @Test func namesAreListedOnceWhateverTheirCase() {
        let edits = Edits(
            transcriptCreatedAt: created,
            voices: [
                .init(id: 1, track: .system, speaker: "speaker_1", name: "Camille"),
                .init(id: 2, track: .system, speaker: "speaker_3", name: "camille"),
                .init(id: 3, track: .microphone, name: "Alix"),
            ])

        #expect(edits.names == ["Camille", "Alix"])
    }

    @Test func aLabelFromTheTextFindsItsVoice() {
        #expect(VoiceLabel(of: Segment(track: .microphone, speaker: "speaker_2", text: "Oui.")) == .microphone)
        #expect(VoiceLabel(of: Segment(track: .system, text: "Oui.")) == VoiceLabel(track: .system, speaker: nil))
        #expect(
            VoiceLabel(of: Segment(speaker: "speaker_2", text: "Oui.")) == VoiceLabel(track: nil, speaker: "speaker_2"))
        #expect(VoiceLabel(of: Segment(text: "Oui.")) == nil)
    }

    private let microphone = VoiceLabel.microphone

    @Test func joiningPointsAVoiceToTheOtherAndKeepsItsOwnName() {
        let edits = Edits(transcriptCreatedAt: created).naming(camille, "Camille").naming(other, "Lina")

        let joined = edits.joining(other, to: camille)

        #expect(joined.name(of: other) == "Camille")
        #expect(joined.ownName(of: other) == "Lina")
        #expect(joined.rootLabel(of: other) == camille)
        #expect(joined.joinedLabels(to: camille) == [other])
        #expect(joined.joinedLabels(to: other) == [other])
        #expect(joined.fits(call()))
        #expect(joined.names == ["Camille"])
        #expect(joined.joining(other, to: camille) == joined)
    }

    @Test func joiningAVoiceOthersAreJoinedToPointsThemAllToTheNewOne() {
        let fourth = VoiceLabel(track: .system, speaker: "speaker_4")
        let edits = Edits(transcriptCreatedAt: created).joining(other, to: camille).joining(camille, to: fourth)

        #expect(edits.rootLabel(of: other) == fourth)
        #expect(edits.rootLabel(of: camille) == fourth)
        #expect(Set(edits.joinedLabels(to: fourth)) == [camille, other])
        #expect(
            edits.voices.allSatisfy { voice in
                voice.sameAs.map { root in edits.voices.first { $0.id == root }?.sameAs == nil } ?? true
            })
    }

    @Test func theMicrophoneStaysTheVoiceOthersJoinAndTakesTheName() {
        let named = Edits(transcriptCreatedAt: created).naming(camille, "Camille")

        let fromMe = named.joining(microphone, to: camille)
        let toMe = named.joining(camille, to: microphone)

        #expect(fromMe.rootLabel(of: camille) == microphone)
        #expect(fromMe.name(of: microphone) == "Camille")
        #expect(toMe.rootLabel(of: camille) == microphone)
        #expect(toMe.name(of: camille) == nil)
    }

    @Test func separatingGivesAVoiceBackItsOwnName() {
        let edits = Edits(transcriptCreatedAt: created).naming(camille, "Camille").naming(other, "Lina")
            .joining(other, to: camille)

        let separated = edits.separating(other)

        #expect(separated.name(of: other) == "Lina")
        #expect(separated.rootLabel(of: other) == other)
        #expect(separated.joinedLabels(to: camille).isEmpty)
        #expect(Edits(transcriptCreatedAt: created).joining(other, to: camille).separating(other).voices.isEmpty)
        #expect(edits.separating(camille) == edits)
    }

    @Test func aJoinIsLostByANewTranscription() {
        #expect(Edits(transcriptCreatedAt: created).joining(other, to: camille).losesNamesWhenTranscribedAgain)
    }

    @Test func joinedVoicesAreCountedOnce() {
        let transcript = call()
        #expect(transcript.voices == 3)

        let joined = Edits(transcriptCreatedAt: created).joining(other, to: camille)

        #expect(joined.voiceCount(in: transcript) == 2)
        #expect(joined.joining(microphone, to: camille).voiceCount(in: transcript) == 1)
        #expect(joined.separating(other).voiceCount(in: transcript) == 3)
        #expect(Edits(transcriptCreatedAt: created).voiceCount(in: transcript) == 3)
    }

    @Test func aVoiceWhoseEverySegmentIsRemovedIsNotCounted() {
        let transcript = call()
        let blank = Edits(transcriptCreatedAt: created)

        #expect(blank.correcting(2, to: "").voiceCount(in: transcript) == 2)
        #expect(blank.correcting(2, to: "Bonsoir.").voiceCount(in: transcript) == 3)
        #expect(blank.joining(other, to: camille).correcting(2, to: "").voiceCount(in: transcript) == 2)
        #expect(
            blank.joining(other, to: camille).correcting(0, to: "").correcting(2, to: "").voiceCount(in: transcript)
                == 1)
    }

    @Test func aSegmentGivenToAnotherVoicePointsToItAndBackToItsOwnLeavesNoEntry() {
        let transcript = call()
        let blank = Edits(transcriptCreatedAt: created)

        let given = blank.giving([2], of: transcript, to: camille)

        #expect(given.voices == [.init(id: 1, track: .system, speaker: "speaker_1")])
        #expect(given.segments == [.init(index: 2, voice: 1)])
        #expect(given.givenVoices == [2: camille])
        #expect(given.voice(of: 2, in: transcript) == camille)
        #expect(given.voice(of: 0, in: transcript) == camille)
        #expect(given.hasCorrections)
        #expect(given.fits(transcript))
        #expect(given.giving([2], of: transcript, to: other) == blank)
        #expect(
            given.correcting(2, to: "Bonsoir.").giving([2], of: transcript, to: other).segments == [
                .init(index: 2, text: "Bonsoir.")
            ])
        #expect(blank.giving([0], of: transcript, to: camille) == blank)
    }

    @Test func givingToAJoinedVoiceOfTheSameGroupIsGivingItBack() {
        let transcript = call()
        let joined = Edits(transcriptCreatedAt: created).naming(camille, "Camille").joining(other, to: camille)

        #expect(joined.giving([2], of: transcript, to: camille) == joined)
        let given = joined.giving([0], of: transcript, to: .microphone)
        #expect(given.name(of: given.voice(of: 0, in: transcript) ?? camille) == nil)
        #expect(given.giving([0], of: transcript, to: other).segments.isEmpty)
    }

    @Test func anAddedVoiceHasNeitherTrackNorSpeakerAndGoesWhenItNoLongerSpeaks() throws {
        let transcript = call()
        let (added, label) = Edits(transcriptCreatedAt: created).naming(camille, "Camille").addingVoice()
        #expect(label == VoiceLabel(added: 2))

        let given = added.giving([2], of: transcript, to: label).naming(label, "Lina")

        #expect(given.voices.last == .init(id: 2, name: "Lina"))
        #expect(given.addedLabels == [label])
        #expect(given.name(of: label) == "Lina")
        #expect(given.fits(transcript))
        let json = try #require(String(data: BilbyJSON.encoder().encode(given), encoding: .utf8))
        #expect(json.contains(#""id" : 2,"#))
        #expect(!json.contains("added"))
        let read = try BilbyJSON.decoder().decode(Edits.self, from: BilbyJSON.encoder().encode(given))
        #expect(read == given)
        #expect(given.losesWorkWhenTranscribedAgain)
        let back = given.giving([2], of: transcript, to: other)
        #expect(back.voices == [.init(id: 1, track: .system, speaker: "speaker_1", name: "Camille")])
        #expect(back.segments.isEmpty)
        #expect(added.giving([2], of: transcript, to: other).voices.count == 1)
    }

    @Test func anAddedVoiceThatOthersJoinStaysWhenItNoLongerSpeaks() {
        let transcript = call()
        let (added, label) = Edits(transcriptCreatedAt: created).addingVoice()
        let joined = added.giving([2], of: transcript, to: label).naming(label, "Lina").joining(camille, to: label)

        let back = joined.giving([2], of: transcript, to: other)

        #expect(back.name(of: camille) == "Lina")
        #expect(back.addedLabels == [label])
    }

    @Test func givenAndAddedVoicesAreCountedByWhoStillSpeaks() {
        let transcript = call()
        let blank = Edits(transcriptCreatedAt: created)
        let (added, label) = blank.addingVoice()

        #expect(blank.giving([2], of: transcript, to: camille).voiceCount(in: transcript) == 2)
        #expect(blank.giving([0], of: transcript, to: other).voiceCount(in: transcript) == 2)
        #expect(added.giving([2], of: transcript, to: label).voiceCount(in: transcript) == 3)
        #expect(added.giving([0], of: transcript, to: label).voiceCount(in: transcript) == 3)
        #expect(added.giving([0, 2], of: transcript, to: label).voiceCount(in: transcript) == 2)
        #expect(
            blank.giving([2], of: transcript, to: camille).correcting(2, to: "").voiceCount(in: transcript) == 2)
    }

    @Test func aSegmentPointingToAnUnknownVoiceDoesNotFit() {
        let voices = [Edits.Voice(id: 1, name: "Lina")]

        #expect(Edits(transcriptCreatedAt: created, voices: voices, segments: [.init(index: 0, voice: 1)]).fits(call()))
        #expect(
            !Edits(transcriptCreatedAt: created, voices: voices, segments: [.init(index: 0, voice: 2)]).fits(call()))
    }

}
