import Foundation
import Testing
@testable import OpenMic

/// Fake iOS background time: records grants and lets a test take the time back.
@MainActor
final class FakeBackgroundTime: BackgroundTimeGranting {
    private(set) var begun: [String] = []
    private(set) var ended: Set<BackgroundTimeToken> = []
    private var handlers: [BackgroundTimeToken: @MainActor () -> Void] = [:]
    private var next = 0

    var openGrants: Int { begun.count - ended.count }

    func begin(_ name: String, expired: @escaping @MainActor () -> Void) -> BackgroundTimeToken {
        next += 1
        let token = BackgroundTimeToken(raw: next)
        begun.append(name)
        handlers[token] = expired
        return token
    }

    func end(_ token: BackgroundTimeToken) { ended.insert(token) }

    /// iOS takes the time back: run the handler, then end the grant (as UIKitBackgroundTime does).
    func expireAll() {
        for (token, handler) in handlers where !ended.contains(token) {
            handler()
            end(token)
        }
    }
}

@MainActor
@Suite("BackgroundSafeWork (0xdead10cc fix)")
struct BackgroundSafeWorkTests {
    @Test func holdsBackgroundTimeUntilTheWorkFinishes() async {
        let time = FakeBackgroundTime()
        let work = BackgroundSafeWork(time: time)
        var finished = false
        let task = work.run("catch-up") {
            try? await Task.sleep(for: .milliseconds(20))
            finished = true
        }
        #expect(time.begun == ["catch-up"])
        #expect(time.openGrants == 1)
        #expect(work.isRunning)
        await task.value
        #expect(finished)
        #expect(time.openGrants == 0)
        #expect(!work.isRunning)
    }

    @Test func leavingTheScreenStopsBetweenItemsAndKeepsTimeUntilDone() async {
        let time = FakeBackgroundTime()
        let work = BackgroundSafeWork(time: time)
        var items = 0
        let task = work.run("catch-up") {
            for _ in 0..<100 {
                if Task.isCancelled { break }
                items += 1
                await Task.yield()
            }
        }
        await Task.yield()
        work.cancelAll()
        #expect(time.openGrants == 1)          // still allowed to finish the current item
        await task.value
        #expect(items < 100)
        #expect(time.openGrants == 0)
    }

    @Test func whenIOSTakesTheTimeBackWorkIsCancelledAndChangesAreFlushed() async {
        let time = FakeBackgroundTime()
        let work = BackgroundSafeWork(time: time)
        var flushed = 0
        work.onExpired = { flushed += 1 }
        var sawCancel = false
        let task = work.run("catch-up") {
            while !Task.isCancelled { await Task.yield() }
            sawCancel = true
        }
        await Task.yield()
        time.expireAll()
        await task.value
        #expect(sawCancel)
        #expect(flushed == 1)
        #expect(time.openGrants == 0)
        #expect(!work.isRunning)
    }

    @Test func eachRunHasItsOwnGrant() async {
        let time = FakeBackgroundTime()
        let work = BackgroundSafeWork(time: time)
        let first = work.run("a") { await Task.yield() }
        let second = work.run("b") { await Task.yield() }
        #expect(time.openGrants == 2)
        await first.value
        await second.value
        #expect(time.openGrants == 0)
    }
}
