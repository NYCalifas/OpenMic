import Foundation
import OpenMicCore
import Testing
@testable import OpenMic

/// Lock Screen card vs the recorder. Dec 15 report: the card said "Listening
/// 1:52:07" while Today said "Not listening": updates had stopped reaching it.
@MainActor
@Suite("LiveActivityManager")
struct LiveActivityManagerTests {
    typealias State = ListeningActivityAttributes.ContentState

    @MainActor
    final class FakeHost: LiveActivityHost {
        var areActivitiesEnabled = true
        var inForeground = true
        var cards: [(id: String, state: State)] = []
        var staleDates: [String: Date] = [:]
        var log: [String] = []
        private var next = 0

        func liveCards() -> [(id: String, state: State)] { cards }
        func request(_ state: State, staleDate: Date?) throws -> String {
            guard inForeground else { throw CancellationError() }      // iOS: only from the foreground
            next += 1
            let id = "card\(next)"
            cards.append((id, state))
            staleDates[id] = staleDate
            log.append("request \(id)")
            return id
        }
        func update(id: String, state: State, staleDate: Date?) async {
            await Task.yield()
            guard let i = cards.firstIndex(where: { $0.id == id }) else { return }
            cards[i].state = state
            staleDates[id] = staleDate
            log.append("update \(id) \(state.isListening ? "listening" : "paused")")
        }
        func end(id: String) async {
            cards.removeAll { $0.id == id }
            log.append("end \(id)")
        }
        func card(_ id: String) -> State? { cards.first { $0.id == id }?.state }
    }

    let host = FakeHost()
    let clock = Box(Date(timeIntervalSince1970: 1_800_000_000))

    func makeManager() -> LiveActivityManager { LiveActivityManager(host: host, now: { [clock] in clock.value }) }

    func sync(_ manager: LiveActivityManager, _ state: ListeningSupervisor.State, since: Date? = nil) async {
        manager.sync(state: state, listeningSince: since, mic: "iPhone", airPodsAvailable: false)
        await manager.flush()
    }

    /// The card on screen says "Listening" exactly when the recorder records.
    func expectMatches(_ state: ListeningSupervisor.State) {
        for card in host.cards { #expect(card.state.isListening == (state == .listening), "\(state)") }
    }

    @Test func followsRecorderThroughCallAndStop() async {
        let manager = makeManager()
        await sync(manager, .recovering(attempt: 1))
        await sync(manager, .listening, since: clock.value)
        expectMatches(.listening)
        host.inForeground = false
        for state: ListeningSupervisor.State in [.interrupted, .recovering(attempt: 1), .listening, .idle] {
            clock.value += 10
            await sync(manager, state, since: clock.value)
            expectMatches(state)
        }
        #expect(host.cards.count == 1 && host.cards[0].state.pausedAt != nil)    // option A: kept, paused
    }

    /// The bug: after a relaunch (or a lost handle) the old green card stayed on
    /// screen while the app was stopped. Now the manager adopts it and updates it.
    @Test func leftoverListeningCardIsCorrectedWhenStopped() async {
        host.cards = [("old", State(isListening: true, since: clock.value, mic: "iPhone",
                                    airPodsAvailable: false, pausedAt: nil))]
        host.inForeground = false
        let manager = makeManager()
        await sync(manager, .idle)
        #expect(host.card("old")?.isListening == false)
        #expect(host.card("old")?.pausedAt != nil)
    }

    @Test func extraCardsAreEndedSoOnlyOneShows() async {
        let listening = State(isListening: true, since: clock.value, mic: "iPhone", airPodsAvailable: false, pausedAt: nil)
        host.cards = [("a", listening), ("b", listening)]
        let manager = makeManager()
        await sync(manager, .idle)
        #expect(host.cards.count == 1)
        expectMatches(.idle)
    }

    @Test func updatesLandInOrder() async {
        let manager = makeManager()
        await sync(manager, .listening, since: clock.value)
        for state: ListeningSupervisor.State in [.interrupted, .listening, .interrupted, .listening, .idle] {
            clock.value += 1
            manager.sync(state: state, listeningSince: clock.value, mic: "iPhone", airPodsAvailable: false)
        }
        await manager.flush()
        expectMatches(.idle)
        #expect(host.log.last == "update card1 paused")
    }

    @Test func listeningCardIsReconfirmedSoItCanGoStale() async throws {
        let manager = makeManager()
        let start = clock.value
        await sync(manager, .listening, since: start)
        #expect(host.staleDates["card1"] == start + LockScreenCard.listeningStaleAfter)
        clock.value += 30                                   // heartbeat, too soon to re-send
        await sync(manager, .listening, since: start)
        #expect(host.staleDates["card1"] == start + LockScreenCard.listeningStaleAfter)
        clock.value = start + LockScreenCard.keepAliveInterval + 1
        await sync(manager, .listening, since: start)
        #expect(host.staleDates["card1"] == clock.value + LockScreenCard.listeningStaleAfter)
    }

    @Test func swipedAwayCardIsForgottenAndPauseDoesNotBringItBack() async {
        let manager = makeManager()
        await sync(manager, .listening, since: clock.value)
        host.cards.removeAll()                              // user swiped it off
        await sync(manager, .idle)
        #expect(host.cards.isEmpty)
        await sync(manager, .listening, since: clock.value)
        #expect(host.cards.count == 1)
    }
}
