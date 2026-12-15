import Foundation
import Testing
@testable import OpenMicCore

/// The Lock Screen card must never say "Listening" unless the recorder is
/// recording (Dec 15 report: card said Listening 1:52:07 while the app said
/// Not listening).
@Suite("LockScreenCard")
struct LockScreenCardTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    /// Every event, in random order, many times: the card's "Listening" always
    /// equals the recorder's.
    @Test func cardListeningAlwaysMatchesRecorder() {
        let events: [ListeningSupervisor.Event] = [
            .userStarted, .userStopped, .engineStarted, .engineFailed(isPermissionError: false),
            .engineFailed(isPermissionError: true), .interruptionBegan, .interruptionEnded(shouldResume: true),
            .interruptionEnded(shouldResume: false), .routeChanged, .mediaServicesReset, .retryTimerFired,
            .appLaunched(wantedListening: true, isForeground: false), .appLaunched(wantedListening: true, isForeground: true),
            .appBecameActive,
        ]
        var rng = SeededRandom(seed: 15)
        for _ in 0..<200 {
            var supervisor = ListeningSupervisor(micCheckLimit: 3)
            var card: LockScreenCard?
            var now = t0
            for _ in 0..<60 {
                _ = supervisor.handle(events[Int(rng.next() % UInt64(events.count))])
                now = now.addingTimeInterval(7)
                card = LockScreenCard.make(state: supervisor.state, listeningSince: supervisor.isListening ? t0 : nil,
                                           previous: card, cardExists: card != nil, now: now)
                #expect((card?.isListening ?? false) == supervisor.isListening, "state \(supervisor.state)")
                if supervisor.wantsListening { #expect(card != nil) }
            }
        }
    }

    @Test func listeningCardGoesStaleUnlessReconfirmed() throws {
        let card = try #require(LockScreenCard.make(state: .listening, listeningSince: t0, previous: nil, cardExists: false, now: t0))
        #expect(card.isListening && card.since == t0)
        #expect(card.staleDate == t0.addingTimeInterval(LockScreenCard.listeningStaleAfter))
        #expect(LockScreenCard.keepAliveInterval < LockScreenCard.listeningStaleAfter)
    }

    @Test func userPauseKeepsCardInPausedLookButNeverCreatesOne() throws {
        let listening = LockScreenCard.make(state: .listening, listeningSince: t0, previous: nil, cardExists: false, now: t0)
        let later = t0.addingTimeInterval(60)
        let paused = try #require(LockScreenCard.make(state: .idle, listeningSince: nil, previous: listening, cardExists: true, now: later))
        #expect(!paused.isListening && paused.pausedAt == later)
        #expect(paused.staleDate == later.addingTimeInterval(LockScreenCard.maxPausedDuration))
        // Paused time keeps counting from the first pause.
        let again = LockScreenCard.make(state: .idle, listeningSince: nil, previous: paused, cardExists: true, now: later.addingTimeInterval(30))
        #expect(again?.pausedAt == later)
        #expect(LockScreenCard.make(state: .idle, listeningSince: nil, previous: nil, cardExists: false, now: t0) == nil)
    }

    @Test func callOrOtherAppShowsPausedNotListening() {
        for state: ListeningSupervisor.State in [.interrupted, .recovering(attempt: 2), .paused(.restartFailed), .paused(.appWasTerminated)] {
            let card = LockScreenCard.make(state: state, listeningSince: nil, previous: nil, cardExists: true, now: t0)
            #expect(card?.isListening == false && card?.pausedAt == nil)
        }
    }
}

/// Small deterministic generator (SplitMix64) so failures reproduce.
struct SeededRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
