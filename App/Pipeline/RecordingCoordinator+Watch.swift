import Foundation
import OpenMicCore
import os
import SwiftData

/// Apple Watch: what the Watch shows and what it can ask the iPhone to do.
extension RecordingCoordinator {
    func watchSnapshot(now: Date = .now) -> WatchSnapshot {
        let conversations = ((try? processor.context.fetch(FetchDescriptor<Conversation>())) ?? []).live
        let entries = conversations.flatMap { conversation in
            conversation.visibleTasks.map {
                TaskEntry(item: $0, conversationID: conversation.id, conversationTitle: conversation.title,
                          conversationDate: conversation.startedAt, placeName: conversation.placeName)
            }
        }
        let mine = WatchTodo.mine(from: entries, now: now)
        let today = conversations.filter { Calendar.current.isDate($0.startedAt, inSameDayAs: now) }
        return WatchSnapshot(status: watchStatus, since: listeningSince, mic: activeMic.title, micChoice: micChoice.title,
                             airPodsAvailable: route.headsetConnected, detail: watchDetail, todos: mine,
                             openTodoCount: mine.count, conversationsToday: today.count,
                             talkSecondsToday: talkTimeLedger.seconds(on: now), flagStyle: watchFlagStyle, updatedAt: now)
    }

    private var watchFlagStyle: WatchFlagStyle {
        let chosen = settings.defaults.string(forKey: SettingsKey.watchFlagStyle).flatMap(WatchFlagStyle.init(rawValue:)) ?? .default
        return chosen.effective(supportsDoubleTap: watchSupportsDoubleTap)
    }

    /// nil until the Watch app has reported in.
    var watchSupportsDoubleTap: Bool? {
        settings.defaults.object(forKey: SettingsKey.watchSupportsDoubleTap) as? Bool
    }

    private var watchStatus: WatchSnapshot.Status {
        switch status {
        case .idle: .idle
        case .listening, .capturingSpeech: .listening
        case .recovering: .recovering
        case .interrupted: .interrupted
        case .paused: .paused
        }
    }

    private var watchDetail: String? {
        switch status {
        case .interrupted: "Another app is using the mic"
        case .paused(.permissionDenied): "Microphone access is off"
        case .paused(.restartFailed), .paused(.interruptionNotResumable), .paused(.appWasTerminated):
            "Open OpenMic on iPhone to resume"
        default: nil
        }
    }

    /// Flags that touch this conversation's time span.
    func flags(in conversation: Conversation) -> [FlaggedMoment] {
        settings.flagLedger.moments(from: conversation.startedAt, to: conversation.endedAt)
    }

    func removeFlag(_ id: UUID) {
        var ledger = settings.flagLedger
        ledger.remove(id)
        settings.flagLedger = ledger
    }

    func publishToWatch() {
        watchLink.publish(watchSnapshot())
    }

    /// Runs a Watch command on the iPhone.
    func handleWatch(_ command: WatchCommand) async -> WatchReply {
        switch command {
        case .refresh:
            break
        case .setListening(let on):
            if on { await listening.start() } else { listening.stop() }
        case .setMic(let title):
            if let choice = MicChoice.allCases.first(where: { $0.title == title }) { switchMic(to: choice) }
        case let .completeTodo(id, done):
            completeTodoFromWatch(id, done: done)
        case .flag(let at):
            var ledger = settings.flagLedger
            ledger.add(FlaggedMoment(at: at))
            settings.flagLedger = ledger
        case .hello(let supportsDoubleTap):
            settings.defaults.set(supportsDoubleTap, forKey: SettingsKey.watchSupportsDoubleTap)
        case .ask(let question):
            return WatchReply(snapshot: watchSnapshot(), answer: await askFromWatch(question))
        }
        return WatchReply(snapshot: watchSnapshot())
    }

    private func completeTodoFromWatch(_ id: UUID, done: Bool) {
        let conversations = (try? processor.context.fetch(FetchDescriptor<Conversation>())) ?? []
        guard let conversation = conversations.live.first(where: { $0.taskItems.contains { $0.id == id } }) else { return }
        updateTask(id, in: conversation) { $0.setDone(done) }
    }

    private func askFromWatch(_ question: String) async -> WatchAnswer {
        do {
            let result = try await makeRecallEngine().ask(question)
            let source = result.sources.first
            let detail = source.map { src in
                ([src.date.formatted(date: .omitted, time: .shortened)] + [src.placeName].compactMap { $0 })
                    .joined(separator: " · ")
            }
            return WatchAnswer(question: question, text: result.answer, sourceTitle: source?.conversationTitle,
                               sourceDetail: detail)
        } catch {
            return WatchAnswer(question: question, text: "Ask couldn't search your conversations right now.")
        }
    }

    // MARK: Backup mic (Option B)

    /// Notes when the iPhone listens, so Watch clips only fill time it missed.
    func recordListening(_ isListening: Bool, at date: Date = .now) {
        var log = settings.listeningLog
        if isListening { log.started(at: date) } else { log.stopped(at: date) }
        log.prune(now: date)
        settings.listeningLog = log
    }

    /// iOS closed the app while listening: that span ends at the last heartbeat.
    func closeStaleListeningSpan() {
        var log = settings.listeningLog
        guard log.isOpen else { return }
        log.closeOpenSpan(at: settings.listeningHeartbeat ?? .now)
        settings.listeningLog = log
    }

    /// A clip from the Watch backup mic. Used only for time the iPhone wasn't listening
    /// (one source per moment), then transcribed like any iPhone clip.
    func receiveWatchClip(_ clip: WatchClip, file: URL) {
        defer { try? FileManager.default.removeItem(at: file) }
        let heard = processor.iPhoneSpeech(from: clip.startedAt, to: clip.endedAt)
        guard settings.listeningLog.shouldKeep(clip, now: .now, iPhoneSpeech: heard) else {
            Logger(subsystem: "app.openmic", category: "watch")
                .info("Watch clip skipped: iPhone heard that moment itself")
            return
        }
        guard processor.importWatchClip(clip, from: file) else { return }
        Task { await processor.processIfAllowed() }
        // Summarize once clips stop arriving (the Watch sends one about every minute).
        watchFinishTask?.cancel()
        watchFinishTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(ConversationProcessor.watchArrivalWindow + 5))
            guard !Task.isCancelled else { return }
            await self?.processor.processIfAllowed()
        }
    }
}
