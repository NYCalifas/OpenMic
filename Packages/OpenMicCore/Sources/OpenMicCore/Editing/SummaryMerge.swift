import Foundation

/// Combines a regenerated summary with what the user already did, so
/// "Update summary" never undoes a pin, an edit, a checked-off to-do or a delete.
public enum SummaryMerge {
    /// Locked (pinned or edited) items keep their text and position; the rest is replaced.
    public static func mergeTexts(existing: [SourcedText], fresh: [SourcedText]) -> [SourcedText] {
        let locked = existing.enumerated().filter { $0.element.isLocked }
        var result = fresh.filter { item in
            !locked.contains { isSameItem($0.element, item) }
        }
        for (index, item) in locked {
            result.insert(item, at: min(index, result.count))
        }
        return result
    }

    /// Matches regenerated to-dos to existing ones and carries over the user's state.
    public static func mergeTasks(existing: [TaskItem], fresh: [TaskItem]) -> [TaskItem] {
        var unmatched = existing
        var result: [TaskItem] = []
        for item in fresh {
            guard let index = bestMatch(for: item, in: unmatched) else {
                result.append(item)
                continue
            }
            let old = unmatched.remove(at: index)
            if old.isDeleted {
                result.append(old)          // keep the tombstone, don't resurrect
                continue
            }
            var merged = item
            merged.id = old.id
            merged.isDone = old.isDone
            merged.completedAt = old.completedAt
            merged.dueDate = old.dueDate ?? item.dueDate
            merged.snoozedUntil = old.snoozedUntil
            merged.reminderID = old.reminderID
            // Only new to-dos wait for review; ones already in To-dos or touched by the user stay put.
            merged.needsReview = item.needsReview && old.needsReview && !old.hasUserState
            if old.isUserEdited {
                merged.task = old.task
                merged.owner = old.owner
                merged.tags = old.tags
                merged.isUserEdited = true
            }
            result.append(merged)
        }
        // Keep anything the user touched even if the model no longer mentions it. The rest is
        // stale (e.g. its transcript line was corrected) and goes; one already in Reminders is
        // kept as a hidden tombstone so the sync removes the reminder too.
        result += unmatched.filter(\.hasUserState)
        result += unmatched.filter { !$0.hasUserState && $0.reminderID != nil }.map {
            var gone = $0
            gone.isDeleted = true
            return gone
        }
        return result
    }

    // MARK: Matching

    /// A regenerated sentence restating a locked one (same wording, or similar and from the same lines).
    static func isSameItem(_ locked: SourcedText, _ fresh: SourcedText) -> Bool {
        let score = similarity(locked.text, fresh.text)
        if score >= 0.8 { return true }
        return score >= 0.4 && !Set(locked.sourceIDs).isDisjoint(with: fresh.sourceIDs)
    }

    static func bestMatch(for item: TaskItem, in candidates: [TaskItem]) -> Int? {
        var best: (index: Int, score: Double)?
        for (index, candidate) in candidates.enumerated() {
            var score = similarity(candidate.task, item.task)
            if !Set(candidate.sourceIDs).isDisjoint(with: item.sourceIDs) { score += 0.3 }
            if score >= 0.5, score > (best?.score ?? 0) { best = (index, score) }
        }
        return best?.index
    }

    /// Jaccard similarity of meaningful words (0...1).
    public static func similarity(_ a: String, _ b: String) -> Double {
        let left = HybridRanker.terms(a), right = HybridRanker.terms(b)
        guard !left.isEmpty || !right.isEmpty else { return a == b ? 1 : 0 }
        return Double(left.intersection(right).count) / Double(left.union(right).count)
    }
}
