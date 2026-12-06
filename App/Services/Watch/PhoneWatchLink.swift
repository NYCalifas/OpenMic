import Foundation
import OpenMicCore
import os
import WatchConnectivity

/// The iPhone end of the Apple Watch link. It publishes the latest
/// `WatchSnapshot` as application context and turns Watch messages into
/// `WatchCommand`s for the coordinator. Messages from the Watch wake the app in
/// the background; replies carry a fresh snapshot.
@MainActor
final class PhoneWatchLink: NSObject {
    /// Runs a command and returns what the Watch should get back.
    var handle: (@MainActor (WatchCommand) async -> WatchReply)?
    private var lastSent: WatchSnapshot?
    private let log = Logger(subsystem: "app.openmic", category: "watch")

    func activate() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    /// Sends the snapshot if it changed and a Watch app is installed.
    func publish(_ snapshot: WatchSnapshot) {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated, session.isPaired, session.isWatchAppInstalled else { return }
        var comparable = snapshot
        comparable.updatedAt = lastSent?.updatedAt ?? snapshot.updatedAt
        guard comparable != lastSent else { return }
        do {
            try session.updateApplicationContext(WatchWire.pack(snapshot))
            lastSent = snapshot
        } catch {
            log.error("Watch context not sent: \(error.localizedDescription)")
        }
    }

    fileprivate func run(_ payload: [String: Any]) async -> [String: Any] {
        let reply: WatchReply
        do {
            let command = try WatchWire.unpack(WatchCommand.self, from: payload)
            reply = await handle?(command) ?? WatchReply(error: "OpenMic on iPhone isn't ready yet.")
        } catch {
            reply = WatchReply(error: "Update OpenMic on both devices.")
        }
        if let snapshot = reply.snapshot { lastSent = snapshot }
        return (try? WatchWire.pack(reply)) ?? [:]
    }
}

extension PhoneWatchLink: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {}
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate()   // switching to another paired Watch
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any],
                             replyHandler: @escaping ([String: Any]) -> Void) {
        let payload = Payload(value: message)
        let reply = ReplyBox(send: replyHandler)
        Task { @MainActor in
            reply.send(await self.run(payload.value))
        }
    }

    /// Queued commands (flags, completed to-dos) sent while the iPhone was away.
    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        let payload = Payload(value: userInfo)
        Task { @MainActor in _ = await self.run(payload.value) }
    }
}

/// WatchConnectivity dictionaries only hold property-list values, so they are
/// safe to hand to the main actor.
private struct Payload: @unchecked Sendable { let value: [String: Any] }
private struct ReplyBox: @unchecked Sendable { let send: ([String: Any]) -> Void }
