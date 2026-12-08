import Foundation
import Testing
@testable import OpenMicCore

@Suite("VectorMath")
struct VectorMathTests {
    @Test func normalizesToUnitLength() throws {
        let v = try #require(VectorMath.normalized([3, 4]))
        #expect(abs(VectorMath.dot(v, v) - 1) < 1e-6)
        #expect(VectorMath.normalized([0, 0]) == nil)
    }

    @Test func dotOfMismatchedVectorsIsZero() {
        #expect(VectorMath.dot([1, 2], [1]) == 0)
        #expect(VectorMath.dot([], []) == 0)
    }

    @Test func meanSkipsWrongDimensions() throws {
        let mean = try #require(VectorMath.meanNormalized([[1, 0], [0, 1], [5, 5, 5]]))
        #expect(abs(mean[0] - mean[1]) < 1e-6)
        #expect(VectorMath.meanNormalized([]) == nil)
    }

    @Test func encodeDecodeRoundTrip() {
        let v: [Float] = [0.25, -1, 3.5]
        #expect(VectorMath.decode(VectorMath.encode(v)) == v)
        #expect(VectorMath.decode([1, 2, 3]).isEmpty)
    }
}

@Suite("HybridRanker")
struct HybridRankerTests {
    typealias C = HybridRanker.Candidate<Int>

    @Test func termsDropStopWordsAndShortWords() {
        #expect(HybridRanker.terms("What did Maya say about the Q3 budget?") == ["maya", "budget"])
    }

    @Test func keywordOnlyWhenNoEmbedding() {
        let ranker = HybridRanker()
        let results = ranker.rank(query: "Maya budget", queryEmbedding: nil, candidates: [
            C(id: 1, text: "Maya: the budget is approved", embedding: []),
            C(id: 2, text: "lunch plans", embedding: []),
            C(id: 3, text: "budget review", embedding: []),
        ])
        #expect(results.map(\.id) == [1, 3])
        #expect(results[0].score == 1)
    }

    @Test func blendsSemanticAndKeyword() {
        let ranker = HybridRanker(semanticWeight: 0.5, minimumScore: 0, topK: 2)
        let results = ranker.rank(query: "launch date", queryEmbedding: [1, 0], candidates: [
            C(id: 1, text: "we shipped on Friday", embedding: [1, 0]),     // semantic only: 0.5
            C(id: 2, text: "launch date moved", embedding: [0, 1]),        // keyword only: 0.5
            C(id: 3, text: "launch date moved again", embedding: [1, 0]),  // both: 1.0
            C(id: 4, text: "unrelated", embedding: [0, 1]),
        ])
        #expect(results.count == 2)
        #expect(results[0].id == 3)
    }
}

@Suite("Query hints")
struct QueryHintTests {
    var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Chicago")!
        c.firstWeekday = 1
        return c
    }
    // Wednesday 2026-12-02 15:00 Chicago
    var now: Date { calendar.date(from: DateComponents(year: 2026, month: 12, day: 2, hour: 15))! }

    @Test func yesterday() throws {
        let range = try #require(DateHint.range(in: "What did we decide yesterday?", calendar: calendar, now: now))
        #expect(range.lowerBound == calendar.date(from: DateComponents(year: 2026, month: 12, day: 1)))
        #expect(range.upperBound == calendar.date(from: DateComponents(year: 2026, month: 12, day: 2)))
    }

    @Test func thisAndLastWeek() throws {
        let this = try #require(DateHint.range(in: "this week", calendar: calendar, now: now))
        let last = try #require(DateHint.range(in: "last week", calendar: calendar, now: now))
        #expect(this.lowerBound == calendar.date(from: DateComponents(year: 2026, month: 11, day: 29)))
        #expect(last.upperBound == this.lowerBound)
    }

    @Test func today() {
        #expect(DateHint.range(in: "this morning", calendar: calendar, now: now)?.contains(now) == true)
        #expect(DateHint.range(in: "Who is Maya?", calendar: calendar, now: now) == nil)
    }

    @Test func placeMatchPrefersLongestName() {
        let places: Set<String> = ["Office", "Office Annex", "Blue Bottle Coffee"]
        #expect(PlaceHint.match(in: "at the office annex", places: places) == "Office Annex")
        #expect(PlaceHint.match(in: "at the office", places: places) == "Office")
        #expect(PlaceHint.match(in: "what did we say at blue bottle", places: places) == "Blue Bottle Coffee")
        #expect(PlaceHint.match(in: "at home", places: places) == nil)
    }
}

@Suite("HybridRanker keyword fallback")
struct HybridRankerFallbackTests {
    @Test func chunksWithoutVectorsStillRank() {
        let ranker = HybridRanker()
        let candidates = [HybridRanker.Candidate(id: 1, text: "Key points: A party for Alex is scheduled at 4:30.", embedding: []),
                          HybridRanker.Candidate(id: 2, text: "Budget review", embedding: [1, 0])]
        let ranked = ranker.rank(query: "What time is the party?", queryEmbedding: [0, 1], candidates: candidates)
        #expect(ranked.map(\.id) == [1])
        #expect(ranker.rank(query: "What time is the party?", queryEmbedding: nil, candidates: candidates).map(\.id) == [1])
    }
}
