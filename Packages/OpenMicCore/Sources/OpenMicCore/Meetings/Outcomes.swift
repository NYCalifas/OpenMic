import Foundation

/// The Outcomes card (decisions, action items, follow-ups), Harvey 2026-12-12:
/// always on meetings; on everyday chats only when there's a clear commitment.
public enum OutcomesCard {
    public static func shows(kind: ConversationKind?, tasks: [TaskItem], decisions: Int, followUps: Int) -> Bool {
        let open = tasks.filter { !$0.isDeleted }
        switch kind {
        case .meeting: return decisions + followUps + open.count > 0
        case .everyday: return open.contains(where: isClearCommitment)
        case nil: return false
        }
    }

    /// A named owner or a date, and not phrased like an idea.
    public static func isClearCommitment(_ task: TaskItem) -> Bool {
        !TaskQuality.isVague(task.task) && (!task.isUnassigned || task.dueDate != nil)
    }
}

/// How sure OpenMic is that an action item is real (Harvey 2026-12-12): sure ones go
/// straight to To-dos (with Undo); unsure ones wait in Review To-dos.
public enum TaskConfidence {
    /// Words that show a commitment, a request someone took on, or a deadline.
    static let commitmentCues = [
        "ill", "i will", "im going to", "i am going to", "im gonna", "i can do", "i can take", "let me",
        "can you", "could you", "would you", "will you", "please", "lets", "i need to", "we need to",
        "someone needs to", "somebody needs to", "need someone to", "take care of", "follow up", "on it", "will do",
        "by monday", "by tuesday", "by wednesday", "by thursday", "by friday", "by tomorrow", "by tonight",
        "by end of", "by eod", "by next", "deadline", "due",
    ]

    /// Needs a look before it joins To-dos: sounds like an idea, or no commitment words
    /// and no date in the lines it came from.
    public static func needsReview(task: String, hasDueDate: Bool, sourceText: String) -> Bool {
        if TaskQuality.isVague(task) { return true }
        if hasDueDate { return false }
        let words = " " + MeetingCueLexicon.tokens(sourceText).joined(separator: " ") + " "
        return !commitmentCues.contains { words.contains(" \($0) ") }
    }
}
