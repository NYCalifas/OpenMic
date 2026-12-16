import Foundation
import FoundationModels
import OpenMicCore

// MARK: - Guided-generation output

private let ownerGuide = """
    Who committed to doing it, exactly as labeled in the transcript (for example "Me", "Maya" or "Speaker 2"). \
    "Unassigned" when nobody took it on ("someone needs to…").
    """
private let decisionsGuide = """
    Outcomes and decisions the group agreed on ("so we're agreed", "let's go with", "the decision is", "we're not doing"), \
    one short sentence each. Empty if none.
    """
private let linesGuide = "Numbers of the transcript lines this comes from, for example [3, 4]. Use the [n] at the start of each line."

@Generable
struct SourcedSentence {
    @Guide(description: "One sentence.")
    var text: String

    @Guide(description: linesGuide)
    var lines: [Int]
}

/// One topic of the summary (format A): short sentences, or a labeled list of related points.
@Generable
struct SummaryPart {
    @Guide(description: "A one or two word label such as \"Decisions\", \"Next steps\" or \"Concerns\", only when this part lists 2 or more related points. Empty otherwise.")
    var label: String

    @Guide(description: "Short sentences about this one topic, one idea each, under 20 words. When there is a label, each entry is one list point.",
           .maximumCount(4))
    var points: [SourcedSentence]
}

@Generable
struct ActionItemDigest {
    @Guide(description: ownerGuide)
    var owner: String

    @Guide(description: "The task, starting with a verb. Include any deadline that was said.")
    var task: String

    @Guide(description: linesGuide)
    var lines: [Int]

    @Guide(description: "Due date as YYYY-MM-DD if a day was said or clearly implied (resolve words like \"Friday\" from the conversation date). Empty if none.")
    var dueDate: String

    @Guide(description: "The best category: Work only for job tasks; Personal for home, family and self; Errand for shopping and pickups; Follow-up for checking back with someone.",
           .anyOf(TaskTag.allCases.map(\.rawValue)))
    var tag: String
}

private let discussionGuide = """
    What was discussed, naming who said what, split by topic. One short sentence per idea. \
    Use a labeled part only when 2 or more related points belong together. Do not repeat the decisions here.
    """

private let gistGuide = """
    What the conversation was about, in one or two short sentences. Add a part for each other topic that mattered. \
    Put any list of 3 or more things in a labeled part, one item per point.
    """

private let titleGuide = "A short, specific title for the conversation, at most 6 words."
private let tasksGuide = """
    Only real commitments: something a speaker said they will do ("I'll…", "I need to…", "let's…"), \
    a request someone accepted, or a concrete errand. Not wishes, ideas or "maybe someday", \
    not a description of what is happening right now, and not lines from TV, music or videos. Empty if none.
    """
private let topicsGuide = "One to three short lowercase topic tags."

/// Meeting minutes (industry-standard sections).
@Generable
struct MeetingDigest {
    @Guide(description: titleGuide)
    var title: String

    @Guide(description: "The meeting's purpose in one short sentence. Empty list if it isn't clear.", .maximumCount(1))
    var purpose: [SourcedSentence]

    @Guide(description: discussionGuide, .maximumCount(3))
    var discussion: [SummaryPart]

    @Guide(description: decisionsGuide, .maximumCount(6))
    var decisions: [SourcedSentence]

    @Guide(description: tasksGuide, .maximumCount(8))
    var actionItems: [ActionItemDigest]

    @Guide(description: "Questions raised but not answered, one each. Empty if none.", .maximumCount(4))
    var openQuestions: [SourcedSentence]

    @Guide(description: "Things to check back on or revisit later (\"let's follow up on…\", \"revisit in January\"), not action items already listed. Empty if none.",
           .maximumCount(4))
    var followUps: [FollowUpNote]

    @Guide(description: "When the next meeting is, if one was mentioned, as a short phrase like \"Thursday 11 AM\". Empty if none.")
    var nextMeeting: String

    @Guide(description: "Next meeting date as YYYY-MM-DD if a day was said. Empty if none.")
    var nextMeetingDate: String

    @Guide(description: topicsGuide, .maximumCount(3))
    var topics: [String]
}

/// Something worth remembering from an everyday conversation.
@Generable
struct RememberNote {
    @Guide(description: "One short sentence: a name, family detail, place, recommendation, date or number worth remembering.")
    var text: String

    @Guide(description: "What it is about.", .anyOf(NoteCategory.allCases.map(\.rawValue)))
    var kind: String

    @Guide(description: linesGuide)
    var lines: [Int]
}

/// Something to check back on later.
@Generable
struct FollowUpNote {
    @Guide(description: "Something the owner may want to ask or check on later, starting with a verb, written to them as \"you\".")
    var text: String

    @Guide(description: "When to follow up as YYYY-MM-DD if a day was said or clearly implied. Empty if none.")
    var date: String

    @Guide(description: linesGuide)
    var lines: [Int]
}

/// "The Gist" for everyday conversations.
@Generable
struct GistDigest {
    @Guide(description: titleGuide)
    var title: String

    @Guide(description: gistGuide, .maximumCount(3))
    var gist: [SummaryPart]

    @Guide(description: "Personal details, places, recommendations, dates and numbers worth remembering that the gist doesn't already say. Empty if none.",
           .maximumCount(6))
    var worthRemembering: [RememberNote]

    @Guide(description: "Promises: things anyone clearly said they would do (not ideas or maybes). Empty if none.", .maximumCount(8))
    var promises: [ActionItemDigest]

    @Guide(description: "Things the user may want to follow up on later. Empty if none.", .maximumCount(4))
    var followUps: [FollowUpNote]

    @Guide(description: topicsGuide, .maximumCount(3))
    var topics: [String]
}

// MARK: - Model choice (the "hybrid" switch)

/// Where summaries and answers are generated. Audio and transcription never leave
/// the device in any mode; only the transcript TEXT is sent for `.privateCloud`.
enum IntelligenceProvider: String, CaseIterable, Identifiable {
    /// Apple on-device model: free, offline, ~8K-token context on iOS 27.
    case onDevice
    /// Apple Private Cloud Compute: larger model and context (~32K), no API keys,
    /// free for developers under Apple's download threshold. Requires Apple's
    /// managed PCC entitlement; falls back to on-device automatically.
    case privateCloud

    var id: String { rawValue }
    var title: String {
        switch self {
        case .onDevice: "On device"
        case .privateCloud: "Private Cloud Compute"
        }
    }
}

/// Builds sessions for the chosen provider with automatic fallback.
/// Adding Claude or another server model later = one more case here, backed by a
/// `LanguageModel` conformance that calls your own backend proxy (never ship API keys).
enum ModelFactory {
    /// Off until Apple grants the Private Cloud Compute entitlement
    /// (com.apple.developer.private-cloud-compute). Harvey chose to hide the switch (2026-12-08).
    static let cloudChoiceEnabled = false

    static var current: IntelligenceProvider {
        guard cloudChoiceEnabled else { return .onDevice }
        return IntelligenceProvider(rawValue: UserDefaults.standard.string(forKey: SettingsKey.intelligenceProvider) ?? "") ?? .onDevice
    }

    static var effective: IntelligenceProvider {
        if current == .privateCloud, PrivateCloudComputeLanguageModel().isAvailable { return .privateCloud }
        return .onDevice
    }

    static var isAvailable: Bool {
        SystemLanguageModel.default.isAvailable || PrivateCloudComputeLanguageModel().isAvailable
    }

    /// Waits for this request's turn (one model request at a time, background work not in the
    /// first 30 s after launch), then checks Apple Intelligence is still ready, since it can stop
    /// being available while a request waits. Pair every successful call with `endRequest()`.
    static func beginRequest(_ priority: ModelGate.Priority) async throws {
        try await ModelGate.shared.acquire(priority)
        guard isAvailable else {
            ModelGate.shared.release()
            throw unavailableError ?? OpenMicError.intelligenceUnavailable("")
        }
    }

    static func endRequest() { ModelGate.shared.release() }

    /// Longest one background request (a cleanup window, a summary pass, a check batch) may take.
    /// They usually take 5–60 s on device; past this the request is treated as stuck and dropped,
    /// so it can't hold up every other summary and Re-transcribe (bug 2026-12-13).
    static let backgroundTimeout: TimeInterval = 180
    /// Ask: the user is waiting.
    static let userTimeout: TimeInterval = 90

    static func session(instructions: String, tools: [any Tool] = []) -> LanguageModelSession {
        switch effective {
        case .privateCloud:
            LanguageModelSession(model: PrivateCloudComputeLanguageModel(), tools: tools, instructions: instructions)
        case .onDevice:
            LanguageModelSession(model: SystemLanguageModel.default, tools: tools, instructions: instructions)
        }
    }

    /// Words of transcript per request, leaving room for instructions, the output format and
    /// the answer. The on-device model reads about 4,000 tokens in total (≈ 3,000 words), so a
    /// pass gets ~1,500 words of transcript. The old 3,500 overflowed it on long conversations.
    static var wordsPerPass: Int { effective == .privateCloud ? 14_000 : 1_500 }

    /// Why summaries can't run on this iPhone, as a specific, fixable error.
    static var unavailableError: OpenMicError? {
        if isAvailable { return nil }
        switch SystemLanguageModel.default.availability {
        case .available: return nil
        case .unavailable(.deviceNotEligible): return .appleIntelligenceUnsupportedDevice
        case .unavailable(.appleIntelligenceNotEnabled): return .appleIntelligenceOff
        case .unavailable(.modelNotReady): return .appleIntelligenceDownloading
        case .unavailable: return .intelligenceUnavailable("unavailable")
        }
    }

    /// Turns a Foundation Models failure into something the user can act on.
    static func userFacing(_ error: LanguageModelSession.GenerationError) -> OpenMicError {
        switch error {
        case .exceededContextWindowSize: .intelligenceContextTooLong
        case .assetsUnavailable: .appleIntelligenceDownloading
        case .unsupportedLanguageOrLocale: .summaryLanguageUnsupported
        case .guardrailViolation, .refusal: .summaryBlocked
        // iOS limits Apple Intelligence for apps in the background, or another request is running.
        case .rateLimited, .concurrentRequests: .summaryBusy
        default: .intelligenceUnavailable(error.localizedDescription)
        }
    }

    static var unavailableReason: String? {
        if isAvailable { return nil }
        switch SystemLanguageModel.default.availability {
        case .available: return nil
        case .unavailable(.deviceNotEligible): return "This iPhone doesn't support Apple Intelligence."
        case .unavailable(.appleIntelligenceNotEnabled): return "Turn on Apple Intelligence in Settings to get summaries."
        case .unavailable(.modelNotReady): return "Apple Intelligence is still downloading. Summaries will appear soon."
        case .unavailable: return "Summaries aren't available right now."
        }
    }
}

// MARK: - Progress

/// Tells the Today banner which step of a summary is running ("part 3 of 9"). The processor
/// sets `current` around one conversation's summary; the summarizer reports each step.
enum SummaryPassReporter {
    @TaskLocal static var current: (@Sendable (SummaryRunProgress.Step) -> Void)?
    static func report(_ step: SummaryRunProgress.Step) { current?(step) }
}

// MARK: - Summarizer

/// Summarises a speaker-labeled transcript with Apple Foundation Models
/// (on device or Private Cloud Compute), map-reduce style when it is longer
/// than the model's context window.
struct FoundationModelsSummarizer: Summarizing {
    var isAvailable: Bool { ModelFactory.isAvailable }
    var unavailableError: OpenMicError? { ModelFactory.unavailableError }

    private static let instructions = """
    You summarize transcripts of real conversations captured by the user's phone.
    Each line starts with its number in brackets, like [12], then the speaker's label; "Me" is the phone's owner.
    For every sentence, key point and to-do, cite the numbers of the lines it is based on.
    Transcripts may contain recognition errors and missing words; never invent details.
    Attribute decisions and commitments to the speaker who made them.
    A to-do or promise must be a real commitment, an accepted request or a concrete errand; leave out ideas, wishes and \
    "maybe someday" plans, descriptions of what is happening right now, and anything said on TV, music or videos.
    Be factual, concise and neutral. Write short sentences with one idea each so the summary is easy to skim.
    When there are 3 or more items (a shopping list, errands, options), use a labeled part with one item per point; never pack a list into one sentence.
    Never repeat the same fact in two sections.
    Keep the speakers' own words for what people will do and for names of places and things (for example "pick up the kids", \
    not "collect the children"); don't swap in a different verb. If a word looks misheard, keep it as said rather than guessing.
    Write about the owner in the second person ("You agreed to…", "You're reminded to…"); never use "Me" as a name in sentences.
    """

    /// Flattens topic parts into sentences tagged with their group and label.
    static func summaryLines(_ parts: [SummaryPart]) -> [SourcedLine] {
        parts.enumerated().flatMap { group, part in
            let label = part.label.trimmingCharacters(in: .whitespacesAndNewlines)
            return part.points.map {
                SourcedLine(text: $0.text, lines: $0.lines, group: group,
                            label: label.isEmpty || part.points.count < 2 ? nil : label)
            }
        }
    }

    func digest(for numberedTranscript: String, date: Date, context: SummaryContext) async throws -> SummaryDigest {
        guard isAvailable else { throw ModelFactory.unavailableError ?? OpenMicError.intelligenceUnavailable("") }
        do {
            var digest: SummaryDigest
            do {
                digest = try await generate(numberedTranscript, date: date, context: context, budget: ModelFactory.wordsPerPass)
            } catch LanguageModelSession.GenerationError.exceededContextWindowSize {
                // Still too long for the model: smaller slices.
                digest = try await generate(numberedTranscript, date: date, context: context, budget: ModelFactory.wordsPerPass / 2)
            }
            if context.checkAgainstTranscript {
                SummaryPassReporter.report(.checking)
                digest = await Self.check(digest, against: numberedTranscript)
            }
            return digest
        } catch let error as LanguageModelSession.GenerationError {
            throw ModelFactory.userFacing(error)
        } catch is ModelGate.ModelTimeout {
            // Bug 2026-12-16 (Javier): this showed as the vague "Summaries are unavailable right now."
            throw OpenMicError.summaryTimedOut
        }
    }

    /// - Parameter isRetry: this is the smaller-parts second try after a request ran out of time.
    private func generate(_ numberedTranscript: String, date: Date, context: SummaryContext, budget: Int,
                          isRetry: Bool = false) async throws -> SummaryDigest {
        let text: String
        var notes: [String] = []
        if Chunker.wordCount(numberedTranscript) <= budget {
            text = numberedTranscript
        } else {
            // Map: condense slices of whole lines into speaker-attributed notes, carrying the story so far
            // so each slice is read in context. Reduce: summarise the notes.
            var declined: LanguageModelSession.GenerationError?
            // (slice, already a half of a part that ran out of time)
            var parts = Chunker.lineSlices(of: numberedTranscript, maxWords: budget).map { ($0, false) }
            var index = 0
            while index < parts.count {
                let (slice, isHalf) = parts[index]
                index += 1
                SummaryPassReporter.report(.reading(part: index, of: parts.count))
                do {
                    notes.append(try await Self.note(for: slice, after: notes))
                } catch let error as LanguageModelSession.GenerationError {
                    // One part the safety filter declined, or in a language the model can't read
                    // (noise, another language), no longer loses the whole conversation's summary
                    // (Javier 2026-12-13: a 1h 41m conversation had none). The rest is still summarized.
                    switch error {
                    case .guardrailViolation, .refusal, .unsupportedLanguageOrLocale: declined = error
                    default: throw error
                    }
                } catch let timeout as ModelGate.ModelTimeout where !isHalf {
                    // Javier 2026-12-16: a 1h 09m conversation got no summary because one part took
                    // longer than allowed. Read that part again as two smaller halves and carry on.
                    let halves = Chunker.lineSlices(of: slice, maxWords: max(budget / 2, 100))
                    guard halves.count > 1 else { throw timeout }
                    parts.insert(contentsOf: halves.map { ($0, true) }, at: index)
                }
            }
            if notes.isEmpty, let declined { throw declined }
            // The notes of a very long conversation can be too long to read in one request:
            // condense them until they fit, instead of failing with "too long".
            notes = try await Self.condense(notes, toWords: budget)
            text = Self.notesText(notes)
        }
        SummaryPassReporter.report(.writing)
        do {
            return try await Self.write(text, date: date, context: context)
        } catch let timeout as ModelGate.ModelTimeout where !isRetry {
            // Writing the summary ran out of time: try once more with less to read.
            if notes.isEmpty {
                let smaller = max(budget / 2, 100)
                guard Chunker.wordCount(numberedTranscript) > smaller else { throw timeout }   // would read the same text again
                return try await generate(numberedTranscript, date: date, context: context, budget: smaller, isRetry: true)
            }
            let shorter = try await Self.condense(notes, toWords: max(budget / 2, 100))
            SummaryPassReporter.report(.writing)
            return try await Self.write(Self.notesText(shorter), date: date, context: context)
        }
    }

    private static func notesText(_ notes: [String]) -> String {
        "Notes from a long conversation, in order:\n" + notes.joined(separator: "\n")
    }

    /// Terse notes for one slice of a long conversation, read with the story so far.
    private static func note(for slice: String, after notes: [String]) async throws -> String {
        try Task.checkCancellation()
        try await ModelFactory.beginRequest(.background)
        defer { ModelFactory.endRequest() }
        let story = storySoFar(notes, maxWords: 200)
        let prompt = (story.isEmpty ? "" : "Story so far (earlier parts, for context only):\n\(story)\n\n")
            + "Write terse bullet notes of facts, decisions and who committed to what in this part of a conversation. "
            + "Name who said or promised each thing. End each note with the [n] line numbers it comes from:\n\n\(slice)"
        let instructions = Self.instructions
        return try await ModelGate.withDeadline(seconds: ModelFactory.backgroundTimeout) {
            try await ModelFactory.session(instructions: instructions).respond(to: prompt).content
        }
    }

    /// The minutes or the Gist, from the transcript or from the notes of a long conversation.
    private static func write(_ text: String, date: Date, context: SummaryContext) async throws -> SummaryDigest {
        var header = "Conversation date: \(date.formatted(.dateTime.weekday(.wide).year().month().day()))"
        if let title = context.calendarTitle { header += "\nCalendar event: \(title)" }
        if !context.attendees.isEmpty { header += "\nInvited: \(context.attendees.joined(separator: ", "))" }
        if let name = context.ownerName {
            header += "\nThe owner (\"Me\") is \(name). Write about \(name) as \"you\", never by name."
        }
        try await ModelFactory.beginRequest(.background)
        defer { ModelFactory.endRequest() }
        let instructions = Self.instructions
        switch context.kind {
        case .meeting:
            let prompt = "\(header)\n\nWrite meeting minutes for this work meeting transcript:\n\n\(text)"
            let digest = try await ModelGate.withDeadline(seconds: ModelFactory.backgroundTimeout) {
                try await ModelFactory.session(instructions: instructions).respond(to: prompt, generating: MeetingDigest.self).content
            }
            return Self.makeDigest(digest)
        case .everyday:
            let prompt = "\(header)\n\nSummarize this everyday conversation (not a meeting) as a short gist:\n\n\(text)"
            let digest = try await ModelGate.withDeadline(seconds: ModelFactory.backgroundTimeout) {
                try await ModelFactory.session(instructions: instructions).respond(to: prompt, generating: GistDigest.self).content
            }
            return Self.makeDigest(digest)
        }
    }

    /// Merges neighboring notes into shorter ones until all of them fit in `maxWords`,
    /// keeping their order, who said what and the [n] line numbers.
    static func condense(_ notes: [String], toWords maxWords: Int) async throws -> [String] {
        var notes = notes
        var rounds = 0
        while notes.count > 1, Chunker.wordCount(notes.joined(separator: "\n")) > maxWords, rounds < 4 {
            rounds += 1
            var merged: [String] = []
            for group in groupNotes(notes, maxWords: maxWords) {
                guard group.count > 1 else { merged += group; continue }
                try Task.checkCancellation()
                try await ModelFactory.beginRequest(.background)
                defer { ModelFactory.endRequest() }
                let prompt = "Combine these notes from consecutive parts of one conversation into fewer, shorter bullet notes. "
                    + "Keep who said or promised each thing, decisions and dates. Keep the [n] line numbers:\n\n"
                    + group.joined(separator: "\n")
                let instructions = Self.instructions
                do {
                    merged.append(try await ModelGate.withDeadline(seconds: ModelFactory.backgroundTimeout) {
                        try await ModelFactory.session(instructions: instructions).respond(to: prompt).content
                    })
                } catch let error as LanguageModelSession.GenerationError {
                    switch error {
                    case .guardrailViolation, .refusal, .unsupportedLanguageOrLocale, .exceededContextWindowSize:
                        merged += group.map { trimmed($0, toWords: maxWords / max(group.count, 1)) }
                    default: throw error
                    }
                }
            }
            notes = merged
        }
        // Still too long after a few rounds: keep the start of each note.
        let total = Chunker.wordCount(notes.joined(separator: "\n"))
        if total > maxWords { notes = notes.map { trimmed($0, toWords: max(maxWords / max(notes.count, 1), 20)) } }
        return notes
    }

    /// Consecutive notes in groups of about `maxWords` words.
    static func groupNotes(_ notes: [String], maxWords: Int) -> [[String]] {
        var groups: [[String]] = [], current: [String] = [], words = 0
        for note in notes {
            let count = Chunker.wordCount(note)
            if !current.isEmpty, words + count > maxWords { groups.append(current); current = []; words = 0 }
            current.append(note); words += count
        }
        if !current.isEmpty { groups.append(current) }
        return groups
    }

    static func trimmed(_ text: String, toWords maxWords: Int) -> String {
        let words = text.split(separator: " ", omittingEmptySubsequences: true)
        return words.count <= maxWords ? text : words.prefix(maxWords).joined(separator: " ") + " …"
    }

    /// The last notes, up to `maxWords` words.
    static func storySoFar(_ notes: [String], maxWords: Int) -> String {
        let words = notes.joined(separator: "\n").split(separator: " ", omittingEmptySubsequences: true)
        return words.suffix(maxWords).joined(separator: " ")
    }

    private static func tasks(_ items: [ActionItemDigest]) -> [DigestTask] {
        items.map {
            DigestTask(owner: $0.owner, task: $0.task, lines: $0.lines, dueDate: DueDateParser.parse($0.dueDate),
                       tags: TaskTag(loose: $0.tag).map { [$0] } ?? [])
        }
    }

    private static func lines(_ items: [SourcedSentence], _ section: SummarySection) -> [SourcedLine] {
        items.map { SourcedLine(text: $0.text, lines: $0.lines, section: section) }
    }

    static func makeDigest(_ digest: MeetingDigest) -> SummaryDigest {
        var notes = lines(digest.purpose, .purpose) + lines(digest.decisions, .decision) + lines(digest.openQuestions, .openQuestion)
        notes += digest.followUps.map {
            SourcedLine(text: $0.text, lines: $0.lines, section: .followUp, date: DueDateParser.parse($0.date))
        }
        let next = digest.nextMeeting.trimmingCharacters(in: .whitespacesAndNewlines)
        if !next.isEmpty { notes.append(SourcedLine(text: next, section: .nextMeeting, date: DueDateParser.parse(digest.nextMeetingDate))) }
        return SummaryDigest(title: digest.title,
                             summary: summaryLines(digest.discussion),
                             keyPoints: digest.decisions.map { SourcedLine(text: $0.text, lines: $0.lines) },
                             actionItems: tasks(digest.actionItems),
                             topics: digest.topics,
                             notes: notes)
    }

    static func makeDigest(_ digest: GistDigest) -> SummaryDigest {
        let remember = digest.worthRemembering.map {
            SourcedLine(text: $0.text, lines: $0.lines, section: .remember, category: NoteCategory(loose: $0.kind))
        }
        let followUps = digest.followUps.map {
            SourcedLine(text: $0.text, lines: $0.lines, section: .followUp, date: DueDateParser.parse($0.date))
        }
        return SummaryDigest(title: digest.title,
                             summary: summaryLines(digest.gist),
                             keyPoints: remember.map { SourcedLine(text: $0.text, lines: $0.lines) },
                             actionItems: tasks(digest.promises),
                             topics: digest.topics,
                             notes: remember + followUps)
    }
}

// MARK: - Meeting cues

@Generable
struct MeetingCueGuess {
    @Guide(description: "The line's number, from the [n] at its start.")
    var line: Int

    @Guide(description: "start: opens a meeting. late: someone arrives after it began. nearEnd: the meeting is close to ending. end: closes the meeting.",
           .anyOf(MeetingCueKind.allCases.map(\.rawValue)))
    var kind: String
}

@Generable
struct MeetingCueGuesses {
    @Guide(description: "Only lines that clearly do one of these things. Empty if none.", .maximumCount(16))
    var cues: [MeetingCueGuess]
}

extension FoundationModelsSummarizer {
    private static let cueInstructions = """
    You read numbered lines from a transcript of the user's day and mark where a meeting (a call or an in-person meeting) \
    starts or ends. Judge by meaning, not exact words. Examples of each kind:
    start: "Hi, how's everyone doing?", "Let's wait a few minutes for others to join", "Can everyone hear me?", \
    "Okay, let's get started", "Are we ready?". "How was everybody's weekend?" only counts next to other start lines.
    late: "Sorry I'm late" (the meeting was already underway).
    nearEnd: "I have to drop" (may be one person leaving), scheduling the next meeting.
    end: "Our meeting is about to wrap up", "Thanks, everyone", "Let's wrap up here", \
    "I'll send out the notes / minutes / an update", "Talk soon", "Have a good one".
    Casual chat between friends or family is not a meeting. Leave out lines you aren't sure of.
    """

    func meetingCues(for numberedLines: String) async throws -> [Int: MeetingCueKind] {
        guard isAvailable else { return [:] }
        var result: [Int: MeetingCueKind] = [:]
        for slice in Chunker.lineSlices(of: numberedLines, maxWords: 900) {
            try Task.checkCancellation()
            try await ModelFactory.beginRequest(.background)
            defer { ModelFactory.endRequest() }
            do {
                let instructions = Self.cueInstructions
                let prompt = "Mark the meeting start and end lines:\n\n\(slice)"
                let guesses = try await ModelGate.withDeadline(seconds: ModelFactory.backgroundTimeout) {
                    try await ModelFactory.session(instructions: instructions).respond(to: prompt, generating: MeetingCueGuesses.self).content
                }
                for guess in guesses.cues {
                    if let kind = MeetingCueKind(rawValue: guess.kind) { result[guess.line] = kind }
                }
            } catch let error as LanguageModelSession.GenerationError {
                // Declined or too long: the phrase hints still work without the model.
                switch error {
                case .exceededContextWindowSize, .guardrailViolation, .refusal: continue
                default: throw ModelFactory.userFacing(error)
                }
            }
        }
        return result
    }
}

// MARK: - Recall answers

@Generable
struct RecallResponse {
    @Guide(description: "A direct, concise answer to the question using only the excerpts. If the excerpts do not contain the answer, say you couldn't find it.")
    var answer: String

    @Guide(description: "Numbers of the excerpts that support the answer, for example [1, 3].")
    var citedExcerpts: [Int]
}

struct FoundationModelsRecallAnswerer: RecallAnswering {
    var isAvailable: Bool { ModelFactory.isAvailable }

    func answer(question: String, excerpts: [RecallExcerpt], facts: [ConversationFact],
                history: [RecallTurn]) async throws -> (answer: String, cited: [Int]) {
        let context = excerpts.map { excerpt in
            let place = excerpt.placeName.map { " at \($0)" } ?? ""
            return "[\(excerpt.number)] \(excerpt.date.formatted(date: .abbreviated, time: .shortened))\(place) — \(excerpt.conversationTitle):\n\(excerpt.text)"
        }.joined(separator: "\n\n")
        let earlier = history.map { "Q: \($0.question)\nA: \($0.answer)" }.joined(separator: "\n")

        let instructions = """
        You help the user remember things from their own past conversations.
        Excerpts are labeled by speaker; "Me" is the user. Talk to the user as "you" ("you had 3 conversations").
        Say who said what. Use plain text without Markdown.
        Answer using only the numbered excerpts and the lookup tools. Excerpts are speech transcripts
        and may contain recognition errors. Never invent facts. Mention when it was said.
        Excerpts that start with "Summary of" are the conversation's summary, key points and to-dos:
        use them first for outcomes, decisions and next steps.
        If the excerpts don't answer the question, say "I couldn't find that in your conversations"
        (you are "I"; never say "you couldn't find") and cite no excerpts.
        For to-dos, counts ("how many", "how often"), lists ("all my…") or who the user talks with,
        call the lookup tools: they cover every stored conversation, not just these excerpts.
        A follow-up comes with its full meaning in parentheses, like "What day? (meaning: What day is
        the next meeting Juan set up?)": answer the meaning, briefly.
        Today is \(Date.now.formatted(date: .complete, time: .omitted)).
        """
        // Counts and lists are answered from complete data up front (the model may skip tools).
        let lookup = StructuredLookup.run(for: question, facts: facts)
            .map { "Complete lookup from all stored conversations (trust this for counts and lists):\n\($0)\n\n" } ?? ""
        let prompt = (earlier.isEmpty ? "" : "Earlier in this chat:\n\(earlier)\n\n")
            + lookup
            + "Excerpts:\n\(context.isEmpty ? "(none matched)" : context)\n\nQuestion: \(question)"
        try await ModelFactory.beginRequest(.userInitiated)
        defer { ModelFactory.endRequest() }
        do {
            let response = try await ModelGate.withDeadline(seconds: ModelFactory.userTimeout) {
                let tools: [any Tool] = [FindTodosTool(facts: facts), FindConversationsTool(facts: facts), PeopleTool(facts: facts)]
                return try await ModelFactory.session(instructions: instructions, tools: tools)
                    .respond(to: prompt, generating: RecallResponse.self).content
            }
            return (response.answer, response.citedExcerpts)
        } catch let error as LanguageModelSession.GenerationError {
            throw ModelFactory.userFacing(error)
        } catch {
            throw OpenMicError.intelligenceUnavailable(error.localizedDescription)
        }
    }
}

// MARK: - Follow-up rewrite ("What day?" → "What day is the next meeting Juan set up?")

@Generable
struct FollowUpRewriteResponse {
    @Guide(description: "The follow-up as one question that makes sense alone, with names, dates and the subject from the chat. Do not answer it.")
    var standaloneQuestion: String

    @Guide(description: "What the new question continues, in 1 to 4 words, like \"next meeting\" or \"Maya's budget\".")
    var topic: String
}

extension FoundationModelsRecallAnswerer {
    /// Short wait: the user is waiting, and the search falls back to "previous + new question".
    static let rewriteTimeout: TimeInterval = 8

    func rewrite(followUp: String, history: [RecallTurn]) async -> FollowUpRewrite? {
        guard !history.isEmpty, (try? await ModelFactory.beginRequest(.userInitiated)) != nil else { return nil }
        defer { ModelFactory.endRequest() }
        let earlier = history.map { "Q: \($0.question)\nA: \($0.answer)" }.joined(separator: "\n")
        let instructions = """
        You rewrite a follow-up question from a chat about the user's own past conversations.
        Rewrite it as one question that makes sense without the chat. Do not answer it.
        """
        let prompt = "Earlier in this chat:\n\(earlier)\n\nFollow-up: \(followUp)"
        let response = try? await ModelGate.withDeadline(seconds: Self.rewriteTimeout) {
            try await ModelFactory.session(instructions: instructions)
                .respond(to: prompt, generating: FollowUpRewriteResponse.self).content
        }
        return response.map { FollowUpRewrite(question: $0.standaloneQuestion, topic: $0.topic) }
    }
}

// MARK: - Lookup tools (structured questions over all stored conversations)

private let periodGuide = "Time period in plain words, like \"today\", \"last week\", \"in March\", \"past 30 days\", or \"all\"."

private func period(_ text: String) -> Range<Date>? { DateHint.range(in: text) }

struct FindTodosTool: Tool {
    let name = "findTodos"
    let description = "Lists to-dos from the user's conversations, filtered by owner, status and time period."
    let facts: [ConversationFact]

    @Generable
    struct Arguments {
        @Guide(description: "Whose to-dos: \"Me\" for the user, a person's name, or \"anyone\".")
        var owner: String
        @Guide(description: "Which to-dos.", .anyOf(["open", "done", "all"]))
        var status: String
        @Guide(description: periodGuide)
        var period: String
    }

    func call(arguments: Arguments) async throws -> String {
        RecallFacts.todos(facts, owner: arguments.owner,
                          status: RecallFacts.TodoStatus(rawValue: arguments.status) ?? .open,
                          range: period(arguments.period))
    }
}

struct FindConversationsTool: Tool {
    let name = "findConversations"
    let description = "Counts and lists the user's conversations, with total talk time, filtered by person, place and time period."
    let facts: [ConversationFact]

    @Generable
    struct Arguments {
        @Guide(description: "A person's name, or \"anyone\".")
        var person: String
        @Guide(description: "A place name, or \"any\".")
        var place: String
        @Guide(description: periodGuide)
        var period: String
    }

    func call(arguments: Arguments) async throws -> String {
        RecallFacts.conversations(facts, person: arguments.person, place: arguments.place, range: period(arguments.period))
    }
}

struct PeopleTool: Tool {
    let name = "listPeople"
    let description = "Lists the people the user talks with most, with how many conversations."
    let facts: [ConversationFact]

    @Generable
    struct Arguments {
        @Guide(description: periodGuide)
        var period: String
    }

    func call(arguments: Arguments) async throws -> String {
        RecallFacts.people(facts, range: period(arguments.period))
    }
}

// MARK: - Checking summaries against the transcript

@Generable
struct StatementVerdict {
    @Guide(description: "The statement's number.")
    var index: Int
    @Guide(description: "supported: the lines say this. corrected: partly wrong (wrong person, date, number or detail). unsupported: the lines don't say this.",
           .anyOf(SummaryCheck.Verdict.allCases.map(\.rawValue)))
    var verdict: String
    @Guide(description: "For corrected only: the statement fixed using only what the lines say, in the same style. Empty otherwise.")
    var corrected: String
}

@Generable
struct StatementVerdicts {
    var verdicts: [StatementVerdict]
}

extension FoundationModelsSummarizer {
    private static let checkInstructions = """
    You check a summary of a conversation against the transcript lines each statement cites. \
    Judge only by those lines. A statement about who will do something must name the person who said they would. \
    Statements about the phone's owner say "you"; lines from the owner are labeled "Me". \
    For to-dos the statement is "Owner: task"; a correction keeps that form.
    """

    /// One kind of statement in the digest, so verdicts can be written back.
    private enum Slot { case summary(Int), keyPoint(Int), note(Int), task(Int) }

    /// Checks cited statements in batches; fixes or drops what the lines don't support.
    /// A failed check leaves the summary as it was.
    static func check(_ digest: SummaryDigest, against numberedTranscript: String) async -> SummaryDigest {
        let lineTexts = SummaryCheck.lineTexts(numberedTranscript)
        var slots: [Slot] = [], statements: [String] = [], citations: [[Int]] = []
        func add(_ slot: Slot, _ text: String, _ lines: [Int]) {
            guard !lines.isEmpty else { return }       // nothing to check against
            slots.append(slot); statements.append(text); citations.append(lines)
        }
        for (i, line) in digest.summary.enumerated() { add(.summary(i), line.text, line.lines) }
        for (i, line) in digest.keyPoints.enumerated() { add(.keyPoint(i), line.text, line.lines) }
        for (i, line) in digest.notes.enumerated() where line.section != .nextMeeting { add(.note(i), line.text, line.lines) }
        for (i, task) in digest.actionItems.enumerated() { add(.task(i), "\(task.owner): \(task.task)", task.lines) }
        guard !statements.isEmpty else { return digest }

        var results: [SummaryCheck.Result] = []
        var start = 0
        while start < statements.count {
            // Batches of up to 6 statements and ~600 words of cited lines.
            var end = start, words = 0
            while end < statements.count, end - start < 6 {
                let cited = citations[end].compactMap { lineTexts[$0] }.joined(separator: " ")
                if end > start, words + Chunker.wordCount(cited) > 600 { break }
                words += Chunker.wordCount(cited)
                end += 1
            }
            var prompt = "Statements:\n"
            for index in start..<end { prompt += "\(index). \(statements[index])\n" }
            prompt += "\nTranscript lines they cite:\n"
            let numbers = Set(citations[start..<end].flatMap { $0 }).sorted()
            for number in numbers { if let text = lineTexts[number] { prompt += "[\(number)] \(text)\n" } }
            do {
                try await ModelFactory.beginRequest(.background)
                defer { ModelFactory.endRequest() }
                let instructions = checkInstructions, batch = prompt
                let response = try await ModelGate.withDeadline(seconds: ModelFactory.backgroundTimeout) {
                    try await ModelFactory.session(instructions: instructions).respond(to: batch, generating: StatementVerdicts.self).content
                }
                for verdict in response.verdicts where (start..<end).contains(verdict.index) {
                    guard let kind = SummaryCheck.Verdict(rawValue: verdict.verdict) else { continue }
                    results.append(.init(index: verdict.index, verdict: kind, corrected: verdict.corrected))
                }
            } catch {
                return digest      // keep the summary rather than half-check it
            }
            start = end
        }

        let outcome = SummaryCheck.apply(statements, results: results)
        var summary = digest.summary.map { Optional($0) }, keyPoints = digest.keyPoints.map { Optional($0) }
        var notes = digest.notes.map { Optional($0) }, tasks = digest.actionItems.map { Optional($0) }
        for (position, slot) in slots.enumerated() {
            let text = outcome.texts[position]
            switch slot {
            case .summary(let i): summary[i] = text.map { var line = digest.summary[i]; line.text = $0; return line }
            case .keyPoint(let i): keyPoints[i] = text.map { var line = digest.keyPoints[i]; line.text = $0; return line }
            case .note(let i): notes[i] = text.map { var line = digest.notes[i]; line.text = $0; return line }
            case .task(let i):
                guard let text else { tasks[i] = nil; continue }
                var task = digest.actionItems[i]
                if let colon = text.range(of: ": ") {
                    let owner = text[..<colon.lowerBound].trimmingCharacters(in: .whitespaces)
                    let what = text[colon.upperBound...].trimmingCharacters(in: .whitespaces)
                    if !owner.isEmpty, !what.isEmpty { task.owner = owner; task.task = what }
                }
                tasks[i] = task
            }
        }
        var checked = digest
        checked.summary = summary.compactMap { $0 }
        checked.keyPoints = keyPoints.compactMap { $0 }
        checked.notes = notes.compactMap { $0 }
        checked.actionItems = tasks.compactMap { $0 }
        checked.check = SummaryCheckReport(corrections: outcome.corrections, removed: outcome.removed)
        return checked
    }
}
