import Foundation
import Observation
import OpenMicCore
import WatchConnectivity
import WatchKit
import WidgetKit

/// The Watch end of the link: holds the latest snapshot from the iPhone and
/// sends commands. Pause, mic and Ask need the iPhone in reach; flags and
/// completed to-dos queue and arrive later.
@MainActor
@Observable
final class WatchLink: NSObject {
    private(set) var snapshot: WatchSnapshot = WatchSnapshotStore.load()
    private(set) var isReachable = false
    /// Short message after a command fails, e.g. "iPhone isn't in reach".
    var notice: String?
    /// When the iPhone stopped answering; nil while it's in reach.
    private(set) var unreachableSince: Date?
    /// Backup-mic clips not yet confirmed by the iPhone (W9 "3 clips waiting to sync").
    private(set) var unsentClips: [WatchClip] = WatchLink.loadUnsent()
    /// The iPhone started listening again (the Watch backup mic can stop).
    @ObservationIgnored var onPhoneListeningAgain: (() -> Void)?

    override init() {
        super.init()
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    var hasHeardFromPhone: Bool { snapshot.updatedAt > .distantPast }

    /// Series 9, Ultra 2, SE 3 and later have the Double Tap gesture.
    let supportsDoubleTap: Bool = {
        var info = utsname()
        uname(&info)
        let machine = withUnsafeBytes(of: &info.machine) { String(bytes: $0.prefix { $0 != 0 }, encoding: .utf8) } ?? ""
        return DoubleTapSupport.isSupported(machine: machine)
    }()

    /// Where the flag goes on this Watch: the iPhone setting, with a visible
    /// button instead of "Double Tap only" if this Watch can't Double Tap.
    var flagStyle: WatchFlagStyle { snapshot.flagStyle.effective(supportsDoubleTap: supportsDoubleTap) }

    func refresh() { Task { await send(.refresh) } }

    func setListening(_ on: Bool) {
        Task { await send(.setListening(on)) }
    }

    func setMic(_ mic: String) {
        Task { await send(.setMic(mic)) }
    }

    func completeTodo(_ id: UUID, done: Bool) {
        Task { await send(.completeTodo(id: id, done: done)) }
    }

    /// Marks that something important was said just now.
    func flagMoment() {
        WKInterfaceDevice.current().play(.notification)
        Task { await send(.flag(at: .now)) }
    }

    /// Sends a question; returns the answer, or nil with `notice` set.
    func ask(_ question: String) async -> WatchAnswer? {
        await send(.ask(question))?.answer
    }

    @discardableResult
    private func send(_ command: WatchCommand) async -> WatchReply? {
        let session = WCSession.default
        guard session.activationState == .activated, let payload = try? WatchWire.pack(command) else { return nil }
        guard session.isReachable else {
            if command.canQueue {
                session.transferUserInfo(payload)       // delivered when the iPhone is back
            } else if command != .refresh {
                notice = "iPhone isn't in reach"
            }
            return nil
        }
        do {
            let response = try await session.request(payload)
            let reply = try WatchWire.unpack(WatchReply.self, from: response)
            if let snapshot = reply.snapshot { apply(snapshot) }
            if let error = reply.error { notice = error }
            return reply
        } catch {
            if command.canQueue { session.transferUserInfo(payload) } else { notice = "Couldn't reach iPhone" }
            return nil
        }
    }

    private func apply(_ new: WatchSnapshot) {
        guard new.updatedAt >= snapshot.updatedAt else { return }
        if new.isListening, !snapshot.isListening { onPhoneListeningAgain?() }
        let changedForComplications = new.status != snapshot.status || new.mic != snapshot.mic
            || new.openTodoCount != snapshot.openTodoCount || new.since != snapshot.since
        snapshot = new
        WatchSnapshotStore.save(new)
        if changedForComplications { WidgetCenter.shared.reloadAllTimelines() }
    }
}

// MARK: Backup-mic clips

extension WatchLink {
    /// Seconds of audio waiting on the Watch (storage cap).
    var unsentSeconds: TimeInterval { unsentClips.reduce(0) { $0 + $1.duration } }

    /// Queues a clip for the iPhone. WatchConnectivity delivers it in the background,
    /// now or when the iPhone is back in range; the file is deleted once delivered.
    func sendClip(_ clip: WatchClip, file: URL) {
        if !unsentClips.contains(where: { $0.id == clip.id }) {
            unsentClips.append(clip)
            saveUnsent()
        }
        transfer(clip, file: file)
    }

    private func transfer(_ clip: WatchClip, file: URL) {
        let session = WCSession.default
        guard session.activationState == .activated, let metadata = try? clip.metadata() else { return }
        session.transferFile(file, metadata: metadata)
    }

    /// Re-sends clips that aren't in flight (after a relaunch or a failed transfer).
    func resendUnsentClips() {
        let session = WCSession.default
        guard session.activationState == .activated else { return }
        let inFlight = Set(session.outstandingFileTransfers.compactMap { try? WatchClip.from(metadata: $0.file.metadata).id })
        var kept: [WatchClip] = []
        for clip in unsentClips {
            let file = WatchRecorder.directory.appending(path: clip.fileName)
            guard FileManager.default.fileExists(atPath: file.path) else { continue }   // already gone
            kept.append(clip)
            if !inFlight.contains(clip.id) { transfer(clip, file: file) }
        }
        if kept.count != unsentClips.count {
            unsentClips = kept
            saveUnsent()
        }
    }

    fileprivate func clipDelivered(_ id: UUID) {
        try? FileManager.default.removeItem(at: WatchRecorder.directory.appending(path: WatchClip.fileName(for: id)))
        unsentClips.removeAll { $0.id == id }
        saveUnsent()
    }

    private static let unsentKey = "unsentWatchClips"

    private static func loadUnsent() -> [WatchClip] {
        guard let data = UserDefaults.standard.data(forKey: unsentKey) else { return [] }
        return (try? JSONDecoder().decode([WatchClip].self, from: data)) ?? []
    }

    private func saveUnsent() {
        UserDefaults.standard.set(try? JSONEncoder().encode(unsentClips), forKey: Self.unsentKey)
    }

    fileprivate func reachabilityChanged(_ reachable: Bool) {
        isReachable = reachable
        if reachable {
            unreachableSince = nil
        } else if unreachableSince == nil {
            unreachableSince = .now
        }
    }
}

extension WatchLink: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        let reachable = session.isReachable
        Task { @MainActor in
            self.reachabilityChanged(reachable)
            self.resendUnsentClips()
            await self.send(.hello(supportsDoubleTap: self.supportsDoubleTap))
            self.refresh()
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        let reachable = session.isReachable
        Task { @MainActor in
            self.reachabilityChanged(reachable)
            if reachable { self.refresh() }
        }
    }

    /// The iPhone has the clip: delete the Watch copy. On error it's retried later.
    nonisolated func session(_ session: WCSession, didFinish fileTransfer: WCSessionFileTransfer, error: Error?) {
        guard error == nil, let clip = try? WatchClip.from(metadata: fileTransfer.file.metadata) else { return }
        let id = clip.id
        Task { @MainActor in self.clipDelivered(id) }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext context: [String: Any]) {
        guard let snapshot = try? WatchWire.unpack(WatchSnapshot.self, from: context) else { return }
        Task { @MainActor in self.apply(snapshot) }
    }
}

private extension WCSession {
    /// async wrapper; WatchConnectivity calls back on a background queue.
    func request(_ message: [String: Any]) async throws -> [String: Any] {
        let box = MessageBox(value: message)
        let reply: MessageBox = try await withCheckedThrowingContinuation { continuation in
            sendMessage(box.value, replyHandler: { reply in
                continuation.resume(returning: MessageBox(value: reply))
            }, errorHandler: { error in
                continuation.resume(throwing: error)
            })
        }
        return reply.value
    }
}

private struct MessageBox: @unchecked Sendable { let value: [String: Any] }
