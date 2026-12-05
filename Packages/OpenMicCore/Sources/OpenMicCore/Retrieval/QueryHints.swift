import Foundation

/// Small, deterministic understanding of time words in a question.
/// Phase 2 replaces this with a Foundation Models tool call.
public enum DateHint {
    public static func range(in query: String, calendar: Calendar = .current, now: Date = Date()) -> Range<Date>? {
        let q = query.lowercased()
        let today = calendar.startOfDay(for: now)
        func day(_ offset: Int) -> Range<Date>? {
            guard let start = calendar.date(byAdding: .day, value: offset, to: today),
                  let end = calendar.date(byAdding: .day, value: 1, to: start) else { return nil }
            return start..<end
        }
        func week(_ offset: Int) -> Range<Date>? {
            guard let anchor = calendar.date(byAdding: .weekOfYear, value: offset, to: now),
                  let interval = calendar.dateInterval(of: .weekOfYear, for: anchor) else { return nil }
            return interval.start..<interval.end
        }
        if q.contains("yesterday") { return day(-1) }
        if q.contains("last week") { return week(-1) }
        if q.contains("this week") { return week(0) }
        if q.contains("today") || q.contains("this morning") || q.contains("this afternoon") || q.contains("tonight") {
            return day(0)
        }
        return nil
    }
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
