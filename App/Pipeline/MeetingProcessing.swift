import Foundation
import OpenMicCore
import SwiftData

// Unscheduled meetings (Harvey 2026-12-12): find where a meeting starts and ends inside a
// recording, put a meeting back together when a pause cut it in two, and give a clear
// meeting its own conversation (the chat before and after get their own rows). A meeting
// OpenMic is less sure of stays inside its conversation as a band with a one-tap Split.
// Works from the transcript alone, so older conversations can be checked too (backfill).

extension ConversationProcessor {
    /// Runs meeting detection on a transcribed conversation. Returns every conversation
    /// that now needs a summary: the original (or the one it joined), plus any split-out pieces.
    func findMeetings(in conversation: Conversation, allowJoin: Bool = true) async -> [Conversation] {
        let settings = deps.settings.meetings
        conversation.meetingCheckedAt = deps.now()
        guard settings.findMeetings, !conversation.kindIsUserSet, !conversation.isArchived,
              deps.calendar?.event(overlapping: conversation.startedAt, conversation.endedAt) == nil
        else { return [conversation] }

        let segments = conversation.orderedSegments
        let lines = await meetingLines(for: segments, in: conversation)
        let spans = MeetingBoundaryDetector.detect(lines, settings: settings)

        // A pause in a meeting (a break, screen sharing) closed the conversation: join it back.
        if allowJoin, let previous = openMeeting(before: conversation) {
            let opensOwn = spans.first.map { lines[$0.firstLine].start.timeIntervalSince(conversation.startedAt) < MeetingSettings.startWindow } ?? false
            let gap = conversation.startedAt.timeIntervalSince(previous.endedAt)
            if MeetingJoin.continues(previousOpenAtEnd: true, gap: gap, nextOpensMeeting: opensOwn, settings: settings) {
                join(conversation, into: previous)
                return await findMeetings(in: previous, allowJoin: false)
            }
        }

        conversation.meetingSpans = spans
        let clear = spans.filter { $0.confidence == .high }
        guard settings.splitBeforeAfter, !clear.isEmpty else { return [conversation] }
        let pieces = MeetingSplitPlan.pieces(lineCount: segments.count, spans: clear,
                                             words: segments.map { Chunker.wordCount($0.text) })
        guard !pieces.isEmpty else { return [conversation] }
        return split(conversation, segments: segments, into: pieces, otherSpans: spans.filter { $0.confidence == .low })
    }

    /// The one-tap Split on a meeting band: the meeting becomes its own conversation.
    func splitOutMeeting(_ span: MeetingSpan, from conversation: Conversation) async {
        let segments = conversation.orderedSegments
        let pieces = MeetingSplitPlan.pieces(lineCount: segments.count, spans: [span],
                                             words: segments.map { Chunker.wordCount($0.text) }, minimumWords: 1)
        guard !pieces.isEmpty else { return }
        let others = conversation.meetingSpans.filter { $0 != span }
        let parts = split(conversation, segments: segments, into: pieces, otherSpans: others)
        for part in parts {
            if part.meetingSpans.contains(where: { $0.firstLine == 0 }) {
                part.kind = .meeting
                part.kindIsUserSet = true          // the user said so
                part.kindReason = "you split it out"
            }
            await summarize(part)
        }
        save()       // talk time was already counted for the whole conversation
    }

    /// "Not a meeting": forget the bands and summarize it as everyday.
    func dismissMeetings(in conversation: Conversation) async {
        conversation.meetingSpans = []
        conversation.kind = .everyday
        conversation.kindIsUserSet = true
        conversation.kindReason = "you chose"
        await summarize(conversation)
        save()
    }

    // MARK: Backfill (Settings › Meetings › Check older conversations)

    /// Older conversations that still have a transcript and haven't been checked for meetings.
    func meetingBackfillCount() -> Int {
        (try? context.fetchCount(meetingBackfillDescriptor())) ?? 0
    }

    /// Oldest first, so a meeting cut by a pause joins the part before it. Each one is
    /// re-summarized with the new Outcomes (decisions, action items, follow-ups).
    /// Pins, edits and checked-off to-dos are kept.
    func findMeetingsInOlderConversations(progress: (Int, Int) -> Void) async {
        guard !isCheckingMeetings else { return }
        isCheckingMeetings = true
        defer { isCheckingMeetings = false }
        let conversations = ((try? context.fetch(meetingBackfillDescriptor())) ?? []).filter { !$0.segments.isEmpty }
        for (index, conversation) in conversations.enumerated() {
            guard !Task.isCancelled, deps.summarizer.isAvailable else {
                return announce(ProcessingNotice(job: .meetingCheck, total: conversations.count, done: index, paused: true))
            }
            progress(index + 1, conversations.count)
            guard !conversation.isGone, conversation.meetingCheckedAt == nil else { continue }    // joined earlier
            let pieces = await findMeetings(in: conversation)
            for piece in pieces { await summarize(piece) }
            save()       // talk time was already counted when these were first processed
        }
        announce(ProcessingNotice(job: .meetingCheck, total: conversations.count, done: conversations.count))
    }

    /// Older conversations are checked by themselves after the update (Javier 2026-12-13), so sure
    /// meetings get "Meeting: …" without a tap. A few per pass on battery, all of them while charging;
    /// it carries on at the next app open or background run until none are left. Quiet (no
    /// "Processing finished" notice) until the last one is done.
    func checkOlderMeetingsAutomatically(limit: Int = 5) async {
        guard !isCheckingMeetings, !isProcessing, deps.settings.meetings.findMeetings, deps.summarizer.isAvailable,
              deps.settings.processingMode.mayProcess(isCharging: deps.conditions.isCharging,
                                                      thermalIsSerious: deps.conditions.thermalIsSerious)
        else { return }
        isCheckingMeetings = true
        defer { isCheckingMeetings = false }
        var descriptor = meetingBackfillDescriptor()
        if !deps.conditions.isCharging { descriptor.fetchLimit = limit }
        var checked = 0
        for conversation in (try? context.fetch(descriptor)) ?? [] {
            guard !Task.isCancelled, deps.summarizer.isAvailable, !isProcessing else { break }
            guard !conversation.isGone, conversation.meetingCheckedAt == nil else { continue }    // joined earlier
            guard !conversation.segments.isEmpty else {
                conversation.meetingCheckedAt = deps.now()     // nothing left to check
                continue
            }
            let pieces = await findMeetings(in: conversation)
            for piece in pieces { await summarize(piece) }
            checked += 1
            save()
        }
        save()
        if checked > 0, meetingBackfillCount() == 0 {
            announce(ProcessingNotice(job: .meetingCheck, total: checked, done: checked))
        }
    }

    private func meetingBackfillDescriptor() -> FetchDescriptor<Conversation> {
        let summarized = ConversationStatus.summarized.rawValue
        return FetchDescriptor<Conversation>(
            predicate: #Predicate { $0.statusRaw == summarized && !$0.isArchived && $0.meetingCheckedAt == nil },
            sortBy: [SortDescriptor(\.startedAt)])
    }

    // MARK: Helpers

    /// Transcript lines for the detector, with the on-device model's reading of the likely spots.
    private func meetingLines(for segments: [TranscriptSegment], in conversation: Conversation) async -> [MeetingLine] {
        var lines = segments.map { MeetingLine(start: $0.startedAt, end: $0.endedAt, speaker: $0.speakerKey, text: $0.text) }
        guard deps.summarizer.isAvailable, MeetingCueWindows.worthReading(lines) else { return lines }
        let picked = MeetingCueWindows.candidates(lines)
        let numbered = picked.map { index in
            let speaker = lines[index].speaker.map(conversation.speakerName(for:)) ?? "Unknown"
            return "[\(index + 1)] \(speaker): \(lines[index].text)"
        }.joined(separator: "\n")
        if let cues = try? await deps.summarizer.meetingCues(for: numbered) {
            for (number, kind) in cues where lines.indices.contains(number - 1) && picked.contains(number - 1) {
                lines[number - 1].modelCue = kind
            }
        }
        return lines
    }

    /// The conversation just before this one, if it ends in a meeting that was still going.
    private func openMeeting(before conversation: Conversation) -> Conversation? {
        let start = conversation.startedAt
        let earliest = start.addingTimeInterval(-deps.settings.meetings.quietWithoutClosing)
        let id = conversation.id
        let candidates = ((try? context.fetch(FetchDescriptor<Conversation>(
            predicate: #Predicate { $0.endedAt >= earliest && $0.endedAt <= start && $0.id != id },
            sortBy: [SortDescriptor(\.endedAt, order: .reverse)]))) ?? []).live
        guard let previous = candidates.first, !previous.isArchived, !previous.kindIsUserSet,
              previous.status == .summarized || previous.status == .transcribed,
              let last = previous.meetingSpans.last, last.openAtEnd,
              last.lastLine >= previous.segments.count - 1 else { return nil }
        return previous
    }

    /// Moves everything from `later` into `earlier` and deletes `later`.
    private func join(_ later: Conversation, into earlier: Conversation) {
        let moving = later.segments
        later.segments.removeAll()
        earlier.segments.append(contentsOf: moving)
        let have = Set(earlier.audioClips.map(\.fileName))     // a clip shared after a split
        earlier.audioClips += later.audioClips.filter { !have.contains($0.fileName) }
        later.audioClips = []
        earlier.taskItems += later.taskItems.filter(\.hasUserState)
        for (key, name) in later.speakerNames where earlier.speakerNames[key] == nil { earlier.speakerNames[key] = name }
        earlier.endedAt = max(earlier.endedAt, later.endedAt)
        earlier.status = .transcribed
        context.delete(later)
    }

    /// Splits a conversation into pieces. The biggest meeting piece stays in the original
    /// (so its pins, edits and to-dos stay put); the others become new conversations.
    private func split(_ conversation: Conversation, segments: [TranscriptSegment], into pieces: [MeetingPiece],
                       otherSpans: [MeetingSpan]) -> [Conversation] {
        let keep = pieces.indices.max { lhs, rhs in
            let a = (pieces[lhs].span != nil ? 1 : 0, pieces[lhs].lines.count)
            let b = (pieces[rhs].span != nil ? 1 : 0, pieces[rhs].lines.count)
            return a < b
        } ?? 0
        var result: [Conversation] = []
        for (index, piece) in pieces.enumerated() {
            let pieceSegments = Array(segments[piece.lines])
            guard let first = pieceSegments.first, let last = pieceSegments.last else { continue }
            let target: Conversation
            if index == keep {
                target = conversation
            } else {
                target = Conversation(startedAt: first.startedAt)
                context.insert(target)
                copyContext(from: conversation, to: target)
                let ids = Set(pieceSegments.map(\.id))
                conversation.segments.removeAll { ids.contains($0.id) }
                target.segments.append(contentsOf: pieceSegments)
                moveUserItems(from: conversation, to: target, sourceIDs: ids)
            }
            target.startedAt = first.startedAt
            target.endedAt = last.endedAt
            // Spans are stored with line numbers inside their own conversation.
            var spans = piece.span.map { [$0] } ?? []
            spans += otherSpans.filter { piece.lines.contains($0.firstLine) && piece.lines.contains($0.lastLine) }
            target.meetingSpans = spans.map { span in
                var moved = span
                moved.firstLine -= piece.lines.lowerBound
                moved.lastLine -= piece.lines.lowerBound
                return moved
            }
            target.meetingCheckedAt = deps.now()
            if piece.span == nil, !target.kindIsUserSet, target !== conversation { target.kind = nil }
            result.append(target)
        }
        // Audio goes with every piece it overlaps. A clip (up to 60 s) that straddles a cut
        // used to go only to the piece its middle fell in, so the other piece's lines there had
        // no audio: a tap opened the menu instead of playing (Javier 2026-12-15). The file is
        // shared; `deleteAudio` keeps it while another conversation still uses it.
        let clips = conversation.audioClips
        conversation.audioClips = []
        for clip in clips {
            var owners = result.filter { clip.startedAt <= $0.endedAt && clip.endedAt >= $0.startedAt }
            if owners.isEmpty {
                let middle = clip.startedAt.addingTimeInterval(clip.endedAt.timeIntervalSince(clip.startedAt) / 2)
                owners = [result.min { abs($0.startedAt.timeIntervalSince(middle)) < abs($1.startedAt.timeIntervalSince(middle)) }
                          ?? conversation]
            }
            owners.forEach { $0.audioClips.append(clip) }
        }
        shareRetime(from: conversation, to: result)
        return result.sorted { $0.startedAt < $1.startedAt }
    }

    private func copyContext(from source: Conversation, to target: Conversation) {
        target.speakerNames = source.speakerNames
        target.speakerSuggestions = source.speakerSuggestions
        target.speakerIssueRaw = source.speakerIssueRaw
        target.latitude = source.latitude
        target.longitude = source.longitude
        target.placeName = source.placeName
        target.geocodedName = source.geocodedName
        target.placeID = source.placeID
        target.transcriptionEngineRaw = source.transcriptionEngineRaw
        target.status = .transcribed
    }

    /// To-dos and pinned or edited summary lines that came only from the moved lines go with them.
    private func moveUserItems(from source: Conversation, to target: Conversation, sourceIDs ids: Set<UUID>) {
        func belongs(_ sources: [UUID]) -> Bool { !sources.isEmpty && Set(sources).isSubset(of: ids) }
        let tasks = source.taskItems.filter { belongs($0.sourceIDs) }
        source.taskItems.removeAll { belongs($0.sourceIDs) }
        target.taskItems += tasks
        let keyPoints = source.keyPointItems.filter { belongs($0.sourceIDs) && ($0.isPinned || $0.isUserEdited) }
        source.keyPointItems.removeAll { belongs($0.sourceIDs) }
        target.keyPointItems += keyPoints
        source.summaryItems.removeAll { belongs($0.sourceIDs) && !$0.isPinned && !$0.isUserEdited }
        source.noteItems.removeAll { belongs($0.sourceIDs) }
    }
}
