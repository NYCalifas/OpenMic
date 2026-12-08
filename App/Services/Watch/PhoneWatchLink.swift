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
    /// A backup-mic clip from the Watch, already moved out of WatchConnectivity's
    /// temporary folder. The receiver owns (and deletes) the file.
    var onClip: (@MainActor (WatchClip, URL) -> Void)?
    private var lastSent: WatchSnapshot?
    private let log = Logger(subsystem: "app.openmic", category: "watch")

    func activate() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
        drainInbox()
    }

    // MARK: Watch clips

    /// Clips land here first (with a .json sidecar) so a clip received just before
    /// iOS suspends or closes the app is picked up at the next launch.
    nonisolated static let inbox: URL = {
        let url = URL.applicationSupportDirectory.appending(path: "WatchInbox", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(
            at: url, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        return url
    }()

    /// Hands any clips waiting in the inbox to `onClip`.
    func drainInbox() {
        let files = (try? FileManager.default.contentsOfDirectory(at: Self.inbox, includingPropertiesForKeys: nil)) ?? []
        for sidecar in files where sidecar.pathExtension == "json" {
            let audio = sidecar.deletingPathExtension()
            defer { try? FileManager.default.removeItem(at: sidecar) }
            guard let data = try? Data(contentsOf: sidecar),
                  let clip = try? WatchWire.decodeClip(data),
                  FileManager.default.fileExists(atPath: audio.path) else {
                try? FileManager.default.removeItem(at: audio)
                continue
            }
            onClip?(clip, audio)
        }
    }

    /// Runs on WatchConnectivity's queue: the file is deleted when this returns, so move it now.
    nonisolated static func stash(_ file: URL, clip: WatchClip) -> Bool {
        let audio = inbox.appending(path: clip.fileName)
        do {
            try? FileManager.default.removeItem(at: audio)
            try FileManager.default.moveItem(at: file, to: audio)
            try WatchWire.encodeClip(clip).write(to: audio.appendingPathExtension("json"), options: .atomic)
            return true
        } catch {
            Logger(subsystem: "app.openmic", category: "watch").error("Watch clip not saved: \(error.localizedDescription)")
            return false
        }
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

    /// A clip from the Watch backup mic.
    nonisolated func session(_ session: WCSession, didReceive file: WCSessionFile) {
        guard let clip = try? WatchClip.from(metadata: file.metadata) else { return }
        guard Self.stash(file.fileURL, clip: clip) else { return }
        Task { @MainActor in self.drainInbox() }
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
