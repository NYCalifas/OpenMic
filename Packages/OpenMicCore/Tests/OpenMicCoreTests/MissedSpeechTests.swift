import Foundation
import Testing
@testable import OpenMicCore

@Suite("Speech Whisper wrote nothing for")
struct MissedSpeechTests {
    /// The real classifier's shape: 1 s windows every 0.5 s. A window counts as speech if any of it is.
    private func heard(_ talk: [ClosedRange<Double>], duration: Double) -> SpeechPresence {
        SpeechPresence(windows: stride(from: 0, through: duration - 1, by: 0.5).map { start in
            let speaks = talk.contains { $0.lowerBound < start + 1 && $0.upperBound > start }
            return .init(start: start, end: start + 1, speech: speaks ? 0.9 : 0.05, typing: 0)
        })
    }

    @Test func aSkippedStretchIsFound() {
        let gaps = MissedSpeech.gaps(written: [0...10, 22...30], speech: heard([0...30], duration: 30), duration: 30)
        #expect(gaps == [10...22])
    }

    @Test func aRecordingWithNothingWrittenIsOneStretch() {
        #expect(MissedSpeech.gaps(written: [], speech: heard([0...20], duration: 20), duration: 20) == [0...20])
        #expect(MissedSpeech.gaps(written: [], speech: heard([0...2], duration: 2), duration: 2) == [0...2])
    }

    @Test func aSkippedEndIsFound() {
        #expect(MissedSpeech.gaps(written: [0...12], speech: heard([0...30], duration: 30), duration: 30) == [12...30])
    }

    /// The classifier's windows spill up to 1 s past a line on both sides.
    @Test(arguments: [1.0, 2.0, 2.9, 4.0, 8.0]) func aQuietPauseBetweenLinesIsNotRetried(pause: Double) {
        let next = 10.3 + pause
        let speech = heard([0...10.3, next...30], duration: 30)
        #expect(MissedSpeech.gaps(written: [0...10.3, next...30], speech: speech, duration: 30).isEmpty)
    }

    @Test func silenceAroundMissedTalkIsLeftOut() throws {
        let gaps = MissedSpeech.gaps(written: [0...5], speech: heard([0...5, 40...45], duration: 90), duration: 90)
        let gap = try #require(gaps.first)
        #expect(gaps.count == 1)
        #expect(gap.lowerBound >= 38 && gap.lowerBound <= 40)
        #expect(gap.upperBound >= 45 && gap.upperBound <= 47)
    }

    @Test func overlappingAndUnsortedLinesAreMerged() {
        let speech = heard([0...30], duration: 30)
        #expect(MissedSpeech.gaps(written: [12...30, 0...8, 2...13], speech: speech, duration: 30).isEmpty)
    }

    @Test func noSpeechOrNoResultMeansNoRetry() {
        #expect(MissedSpeech.gaps(written: [], speech: heard([], duration: 30), duration: 30).isEmpty)
        #expect(MissedSpeech.gaps(written: [], speech: SpeechPresence(windows: []), duration: 30).isEmpty)
        #expect(MissedSpeech.gaps(written: [], speech: heard([0...5], duration: 5), duration: 0).isEmpty)
    }
}

@Suite("Every piece of a recording is transcribed")
struct EveryPieceTests {
    private struct Broken: Error {}
    private actor Runs {
        var calls: [[Int]] = []
        func add(_ pieces: [Int]) -> Int { calls.append(pieces); return calls.count }
    }

    private func run(failing: Set<Int>, onlyFirstTime: Bool, runs: Runs) async throws -> [String] {
        try await EveryPiece.run([1, 2, 3]) { pieces in
            let call = await runs.add(pieces)
            return pieces.map { failing.contains($0) && (call == 1 || !onlyFirstTime) ? .failure(Broken()) : .success("part \($0)") }
        }
    }

    @Test func allGoodRunsOnce() async throws {
        let runs = Runs()
        #expect(try await run(failing: [], onlyFirstTime: true, runs: runs) == ["part 1", "part 2", "part 3"])
        #expect(await runs.calls == [[1, 2, 3]])
    }

    @Test func aFailedPieceIsRunAgainAndKeepsItsPlace() async throws {
        let runs = Runs()
        #expect(try await run(failing: [2], onlyFirstTime: true, runs: runs) == ["part 1", "part 2", "part 3"])
        #expect(await runs.calls == [[1, 2, 3], [2]])
    }

    @Test func aPieceThatKeepsFailingIsAnErrorNotSilence() async {
        await #expect(throws: Broken.self) { try await run(failing: [3], onlyFirstTime: false, runs: Runs()) }
    }

    @Test func missingResultsAreAnError() async {
        await #expect(throws: OpenMicError.self) {
            try await EveryPiece.run([1, 2]) { _ in [Result<String, any Error>.success("only one")] }
        }
    }

    @Test func beingCutOffIsACancellation() async {
        let task = Task { () throws -> [String] in
            try await EveryPiece.run([1]) { _ in
                while !Task.isCancelled { await Task.yield() }
                return [Result<String, any Error>.failure(Broken())]
            }
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
