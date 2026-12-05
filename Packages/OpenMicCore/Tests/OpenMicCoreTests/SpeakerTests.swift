import Testing
@testable import OpenMicCore

@Suite("Speaker turns")
struct SpeakerTurnTests {
    @Test func normalizesByFirstAppearance() {
        let turns = SpeakerTurns.normalize([
            (id: "SPEAKER_07", start: 5, end: 9),
            (id: "SPEAKER_02", start: 0, end: 5),
            (id: "SPEAKER_02", start: 9, end: 12),
            (id: "SPEAKER_09", start: 3, end: 3),   // zero length, dropped
        ])
        #expect(turns.map(\.speakerKey) == ["1", "2", "1"])
        #expect(turns.first?.start == 0)
    }

    @Test func picksSpeakerWithMostOverlap() {
        let turns = [SpeakerTurn(speakerKey: "1", start: 0, end: 4), SpeakerTurn(speakerKey: "2", start: 4, end: 10)]
        #expect(SpeakerTurns.speaker(from: 3, to: 8, in: turns) == "2")
        #expect(SpeakerTurns.speaker(from: 0, to: 3, in: turns) == "1")
        #expect(SpeakerTurns.speaker(from: 20, to: 25, in: turns) == nil)
    }
}

@Suite("Speaker windows")
struct SpeakerWindowTests {
    @Test func plansTenMinuteWindows() {
        let clips = (1...25).map { (id: $0, duration: 60.0) }
        #expect(SpeakerWindows.plan(clips).map(\.count) == [10, 10, 5])
        #expect(SpeakerWindows.plan([(id: 1, duration: 900.0), (id: 2, duration: 30.0)]) == [[1], [2]])
    }

    @Test func sameVoiceKeepsItsLabelAcrossWindows() {
        var stitcher = SpeakerWindows.Stitcher()
        let me: [Float] = [1, 0, 0], maya: [Float] = [0, 1, 0]
        let first = stitcher.add([SpeakerTurn(speakerKey: "1", start: 0, end: 30), SpeakerTurn(speakerKey: "2", start: 30, end: 40)],
                                 voices: ["1": me, "2": maya])
        #expect(first.map(\.speakerKey) == ["1", "2"])
        // The diarizer numbers window 2 the other way round; voices put them back.
        let second = stitcher.add([SpeakerTurn(speakerKey: "1", start: 0, end: 20), SpeakerTurn(speakerKey: "2", start: 20, end: 60)],
                                  voices: ["1": [0, 0.9, 0.1], "2": [0.95, 0.05, 0]])
        #expect(second.map(\.speakerKey) == ["2", "1"])
        // A new voice becomes Speaker 3.
        let third = stitcher.add([SpeakerTurn(speakerKey: "1", start: 0, end: 10)], voices: ["1": [0, 0, 1]])
        #expect(third.map(\.speakerKey) == ["3"])
    }

    @Test func withoutEmbeddingsKeepsDiarizerOrder() {
        var stitcher = SpeakerWindows.Stitcher()
        _ = stitcher.add([SpeakerTurn(speakerKey: "1", start: 0, end: 5), SpeakerTurn(speakerKey: "2", start: 5, end: 9)], voices: [:])
        let next = stitcher.add([SpeakerTurn(speakerKey: "2", start: 0, end: 5)], voices: [:])
        #expect(next.map(\.speakerKey) == ["2"])
    }
}
