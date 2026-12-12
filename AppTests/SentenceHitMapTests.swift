import Foundation
import Testing
@testable import OpenMic

/// Which transcript sentence a tap or hold lands on.
@Suite("SentenceHitMap")
struct SentenceHitMapTests {
    let first = UUID(), second = UUID(), third = UUID()

    private func map() -> SentenceHitMap {
        let map = SentenceHitMap()
        // Line 1: first (0–120) then second (126–300); line 2: third (0–200).
        map.record([(first, CGRect(x: 0, y: 0, width: 120, height: 20)),
                    (second, CGRect(x: 126, y: 0, width: 174, height: 20)),
                    (third, CGRect(x: 0, y: 22, width: 200, height: 20))])
        return map
    }

    @Test func picksTheSentenceUnderTheFinger() {
        #expect(map().sentence(at: CGPoint(x: 60, y: 10)) == first)
        #expect(map().sentence(at: CGPoint(x: 200, y: 10)) == second)
        #expect(map().sentence(at: CGPoint(x: 50, y: 30)) == third)
    }

    @Test func aTouchPastTheLineEndPicksTheNearestSentenceOnThatLine() {
        #expect(map().sentence(at: CGPoint(x: 330, y: 32)) == third)
    }

    @Test func nothingWhenFarFromAnyText() {
        #expect(map().sentence(at: CGPoint(x: 50, y: 120)) == nil)
    }
}
