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
