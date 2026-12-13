import Foundation

/// Small, deterministic understanding of time words in a question:
/// today, yesterday, this/last week or month, "last Tuesday", "in March",
/// "3 days ago", "past 2 weeks".
public enum DateHint {
    public struct Match: Equatable, Sendable {
        public let range: Range<Date>
        /// Short phrase for "Searched … · last week".
        public let label: String
    }

    public static func range(in query: String, calendar: Calendar = .current, now: Date = Date()) -> Range<Date>? {
        match(in: query, calendar: calendar, now: now)?.range
    }

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    public static func match(in query: String, calendar: Calendar = .current, now: Date = Date()) -> Match? {
        let q = " " + query.lowercased().replacingOccurrences(of: "?", with: " ") + " "
        let today = calendar.startOfDay(for: now)
        func days(_ offset: Int, count: Int = 1) -> Range<Date>? {
            guard let start = calendar.date(byAdding: .day, value: offset, to: today),
                  let end = calendar.date(byAdding: .day, value: count, to: start) else { return nil }
            return start..<end
        }
        func interval(_ unit: Calendar.Component, offset: Int) -> Range<Date>? {
            guard let anchor = calendar.date(byAdding: unit, value: offset, to: now),
                  let interval = calendar.dateInterval(of: unit, for: anchor) else { return nil }
            return interval.start..<interval.end
        }
        func make(_ range: Range<Date>?, _ label: String) -> Match? { range.map { Match(range: $0, label: label) } }

        if q.contains(" yesterday ") { return make(days(-1), "yesterday") }
        if q.contains(" last week ") { return make(interval(.weekOfYear, offset: -1), "last week") }
        if q.contains(" this week ") { return make(interval(.weekOfYear, offset: 0), "this week") }
        if q.contains(" last month ") { return make(interval(.month, offset: -1), "last month") }
        if q.contains(" this month ") { return make(interval(.month, offset: 0), "this month") }
        if q.contains(" today ") || q.contains(" this morning ") || q.contains(" this afternoon ")
            || q.contains(" tonight ") || q.contains(" this evening ") {
            return make(days(0), "today")
        }

        // "3 days ago", "2 weeks ago" → that day / that week.
        if let (number, unit) = numberAndUnit(before: " ago ", in: q) {
            switch unit {
            case "day": return make(days(-number), "\(number) day\(number == 1 ? "" : "s") ago")
            case "week": return make(interval(.weekOfYear, offset: -number), "\(number) week\(number == 1 ? "" : "s") ago")
            case "month": return make(interval(.month, offset: -number), "\(number) month\(number == 1 ? "" : "s") ago")
            default: break
            }
        }
        // "past 2 weeks", "last 10 days" → up to now.
        for prefix in [" past ", " last "] {
            if let (number, unit) = numberAndUnit(after: prefix, in: q),
               let component: Calendar.Component = ["day": .day, "week": .weekOfYear, "month": .month][unit],
               let start = calendar.date(byAdding: component, value: -number, to: today),
               let end = calendar.date(byAdding: .day, value: 1, to: today) {
                return Match(range: start..<end, label: "past \(number) \(unit)\(number == 1 ? "" : "s")")
            }
        }

        // "last Tuesday", "on Monday" → the most recent such day (before today for "last").
        let weekdays = calendar.weekdaySymbols.map { $0.lowercased() }
        for (index, name) in weekdays.enumerated() where q.contains(" \(name) ") {
            let target = index + 1
            let current = calendar.component(.weekday, from: today)
            var back = (current - target + 7) % 7
            if back == 0 && q.contains(" last \(name) ") { back = 7 }
            return make(days(-back), (back == 0 ? "today" : name.capitalized))
        }

        // "in March", "March" → that month, this year or last year if it hasn't come yet.
        let months = calendar.monthSymbols.map { $0.lowercased() }
        for (index, name) in months.enumerated() where mentionsMonth(name, in: q) {
            var year = calendar.component(.year, from: now)
            if index + 1 > calendar.component(.month, from: now) { year -= 1 }
            guard let start = calendar.date(from: DateComponents(year: year, month: index + 1, day: 1)),
                  let end = calendar.date(byAdding: .month, value: 1, to: start) else { return nil }
            return Match(range: start..<end, label: name.capitalized)
        }
        return nil
    }

    /// "May" is also a verb, so it needs "in/during/of/since May"; other months can stand alone.
    static func mentionsMonth(_ name: String, in q: String) -> Bool {
        let anchored = [" in ", " during ", " of ", " since ", " back in "].contains { q.contains($0 + name + " ") }
            || q.contains(" in \(name.prefix(3)) ")
        return name == "may" ? anchored : (anchored || q.contains(" \(name) "))
    }

    private static let numberWords = ["a": 1, "an": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5,
                                      "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10, "couple": 2, "few": 3]

    private static func unitAndNumber(_ words: [Substring]) -> (Int, String)? {
        guard words.count >= 2 else { return nil }
        let unitWord = String(words[words.count - 1])
        let numberWord = String(words[words.count - 2])
        guard let number = Int(numberWord) ?? numberWords[numberWord], number > 0, number < 400 else { return nil }
        let unit = unitWord.hasSuffix("s") ? String(unitWord.dropLast()) : unitWord
        guard ["day", "week", "month"].contains(unit) else { return nil }
        return (number, unit)
    }

    static func numberAndUnit(before marker: String, in q: String) -> (Int, String)? {
        guard let range = q.range(of: marker) else { return nil }
        let words = q[..<range.lowerBound].split(separator: " ").suffix(2)
        return unitAndNumber(Array(words))
    }

    static func numberAndUnit(after marker: String, in q: String) -> (Int, String)? {
        guard let range = q.range(of: marker) else { return nil }
        let words = q[range.upperBound...].split(separator: " ").prefix(2)
        return unitAndNumber(Array(words))
    }
}

/// Finds a person named in a question ("What did Maya say…").
public enum PersonHint {
    /// The first named person in the question (longest name first).
    public static func match(in query: String, names: Set<String>) -> String? {
        candidates(in: query, names: names).first
    }

    /// Everyone named in the question, in the order they're mentioned
    /// ("Juan and Peter's meeting" → Juan, Peter).
    public static func matches(in query: String, names: Set<String>) -> [String] {
        let words = query.lowercased().split { !$0.isLetter && $0 != "'" && $0 != "’" }
            .map { $0.replacingOccurrences(of: "'s", with: "").replacingOccurrences(of: "’s", with: "") }
        func position(_ name: String) -> Int {
            let first = name.lowercased().split(separator: " ").first.map(String.init) ?? ""
            return words.firstIndex(of: first) ?? .max
        }
        var seenFirstNames = Set<String>()
        return candidates(in: query, names: names)
            .filter { seenFirstNames.insert($0.lowercased().split(separator: " ").first.map(String.init) ?? $0).inserted }
            .sorted { position($0) < position($1) }
    }

    /// Names whose first name appears in the question, longest name first.
    static func candidates(in query: String, names: Set<String>) -> [String] {
        let words = Set(query.lowercased().split { !$0.isLetter && $0 != "'" && $0 != "’" }
            .map { $0.replacingOccurrences(of: "'s", with: "").replacingOccurrences(of: "’s", with: "") })
        return names.filter { $0.lowercased() != "me" && !$0.hasPrefix("Speaker ") }
            .sorted { $0.count == $1.count ? $0 < $1 : $0.count > $1.count }
            .filter { name in
                let parts = name.lowercased().split(separator: " ").map(String.init)
                return parts.first.map(words.contains) ?? false
            }
    }
}

/// Questions about what came out of a conversation ("outcomes", "what did we decide").
/// Those are answered best from the conversation's summary, key points and to-dos,
/// which plain word matching on the transcript misses.
public enum OutcomeHint {
    static let phrases = ["outcome", "result", "decid", "decision", "conclu", "takeaway", "take away",
                          "summary", "summarize", "summarise", "recap", "next step", "action item",
                          "what happened", "how did", "what came out", "agreed", "agree on", "minutes",
                          "key point", "main point", "gist", "follow up", "follow-up"]

    public static func matches(_ query: String) -> Bool {
        let q = query.lowercased()
        return phrases.contains { q.contains($0) }
    }
}

/// Follow-up questions ("what about Daniel?", "when was that?", "what day?") reuse the
/// previous question for retrieval so pronouns and ellipses still find the right moments.
/// The app first asks the on-device model to rewrite a follow-up as a standalone question
/// (the standard "condense the question" step of chat-over-your-data apps); this is the
/// fallback when the model is busy or unavailable.
public enum FollowUp {
    static let openers = ["and ", "what about ", "how about ", "also ", "then ", "why ", "where was that", "when was that", "who else"]
    static let pronouns: Set<String> = ["he", "she", "they", "them", "him", "her", "it", "that", "this", "those", "there"]
    /// Words that ask for a detail without naming a subject: "What day?", "Where?", "How long?".
    static let detailWords: Set<String> = [
        "what", "when", "where", "who", "whom", "whose", "why", "how", "which", "else", "more",
        "day", "days", "date", "time", "times", "week", "month", "year", "hour", "o'clock",
        "place", "room", "much", "many", "long", "often", "cost", "price", "exactly", "again",
        "detail", "details", "is", "was", "are", "were", "will", "did", "does", "do", "the", "a", "an",
        "for", "at", "on", "in", "about", "of", "to", "so", "ok", "okay", "really", "anything",
    ]

    public static func isFollowUp(_ question: String) -> Bool {
        let q = question.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if openers.contains(where: q.hasPrefix) { return true }
        let words = q.split { !$0.isLetter && $0 != "'" }.map(String.init)
        if words.count <= 8 && words.contains(where: pronouns.contains) { return true }
        // A short question with no subject of its own: "What day?", "Where?", "How much?".
        return !words.isEmpty && words.count <= 4 && words.allSatisfy(detailWords.contains)
    }

    /// The text to search with: the follow-up plus what it refers back to.
    public static func retrievalQuery(_ question: String, previous: String?) -> String {
        guard let previous, isFollowUp(question) else { return question }
        return previous + " " + question
    }

    /// A short label for what the previous question was about, for the "Following up on" line
    /// when the model can't name it: "Who set up the next meeting?" → "next meeting".
    public static func topic(of previous: String) -> String {
        let fillers: Set<String> = detailWords.union(pronouns).union([
            "i", "me", "my", "we", "us", "our", "you", "your", "say", "said", "tell", "told", "set", "up",
            "talk", "talked", "with", "and", "or", "has", "have", "had", "can", "could", "should", "would",
            "get", "got", "make", "made", "go", "going", "agree", "agreed", "any", "all", "there",
        ])
        let words = previous.split { !$0.isLetter && !$0.isNumber && $0 != "'" }.map(String.init)
        let kept = words.filter { !fillers.contains($0.lowercased()) }
        if kept.isEmpty { return previous.trimmingCharacters(in: CharacterSet(charactersIn: "?.! ")) }
        // Keep names capitalized, except a sentence's first word ("Budget review?" → "budget review").
        return kept.suffix(4).map { word in
            word == words.first ? word.lowercased() : word
        }.joined(separator: " ")
    }

    /// Earlier turns for the answering model, newest last, kept within `characters`
    /// (about 4 characters per token) so the prompt fits the on-device model's small
    /// context (4K tokens on iPhone 15 Pro). Long answers are cut first.
    public static func trimmedHistory(_ turns: [(question: String, answer: String)], maxTurns: Int = 3,
                                      answerLimit: Int = 400, characters: Int = 1_600)
        -> [(question: String, answer: String)] {
        var kept: [(question: String, answer: String)] = []
        var used = 0
        for turn in turns.suffix(maxTurns).reversed() {
            let answer = turn.answer.count > answerLimit ? String(turn.answer.prefix(answerLimit)) + "…" : turn.answer
            let cost = turn.question.count + answer.count
            if used + cost > characters { break }
            used += cost
            kept.insert((turn.question, answer), at: 0)
        }
        return kept
    }
}

/// Settings › Ask › Follow-ups: whether a short question continues the last topic.
public enum AskFollowUpMode: String, CaseIterable, Identifiable, Sendable {
    case smart, showTopic, off

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .smart: "Smart"
        case .showTopic: "Smart, show topic"
        case .off: "Off"
        }
    }
    public var detail: String {
        switch self {
        case .smart: "Short questions like \u{201C}What day?\u{201D} continue the last topic."
        case .showTopic: "Same, plus a \u{201C}Following up on\u{201D} line with a New topic button."
        case .off: "Every question stands alone."
        }
    }
    public var usesHistory: Bool { self != .off }
    public var showsTopic: Bool { self == .showTopic }
}

/// Finds a known place mentioned in a question ("at the office" → "Office — 5th Ave").
public enum PlaceHint {
    public static func match(in query: String, places: Set<String>) -> String? {
        let q = " " + query.lowercased() + " "
        // Exact names win (longest first, so "Office Annex" beats "Office"); then a
        // distinctive first word ("blue bottle" → "Blue Bottle Coffee").
        let ordered = places.sorted { ($0.count, $0) > ($1.count, $1) }
        if let exact = ordered.first(where: { q.contains(" " + $0.lowercased()) }) { return exact }
        return ordered.first { place in
            let p = place.lowercased()
            let head = p.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).first.map(String.init) ?? p
            return head.count >= 4 && q.contains(" " + head)
        }
    }
}
