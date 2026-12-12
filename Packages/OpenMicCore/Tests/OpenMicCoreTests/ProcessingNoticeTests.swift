import Foundation
import Testing
@testable import OpenMicCore

@Suite("Processing notice")
struct ProcessingNoticeTests {
    @Test func textMatchesTheAsk() {
        let notice = ProcessingNotice(job: .newConversations, total: 44, done: 44)
        #expect(notice.title == "Processing finished")
        #expect(notice.body == "44 of 44 conversations have completed processing.")
        #expect(ProcessingNotice(job: .newConversations, total: 1, done: 1).body
                == "1 of 1 conversation has completed processing.")
    }

    @Test func failuresAndPausesAreSaid() {
        let failed = ProcessingNotice(job: .meetingCheck, total: 31, done: 30, failed: 1)
        #expect(failed.body == "30 of 31 conversations were checked for meetings. 1 couldn’t be processed.")
        #expect(failed.summary == "30 of 31 conversations were checked for meetings · 1 couldn’t be processed")
        let paused = ProcessingNotice(job: .newConversations, total: 44, done: 18, paused: true)
        #expect(paused.title == "Processing paused")
        #expect(paused.body == "18 of 44 conversations done. The rest continue on the next charge.")
        let redo = ProcessingNotice(job: .redoAccuracy, total: 5, done: 2, paused: true)
        #expect(redo.body == "2 of 5 conversations done. Start it again in Settings to finish the rest.")
    }

    @Test func countsStayInRange() {
        let notice = ProcessingNotice(job: .retranscribe, total: 3, done: 9, failed: 4)
        #expect(notice.done == 3 && notice.failed == 0)
    }

    @Test func levelDecidesWhichRunsNotify() {
        let one = ProcessingNotice(job: .newConversations, total: 1, done: 1)
        let three = ProcessingNotice(job: .newConversations, total: 3, done: 3)
        let mine = ProcessingNotice(job: .retranscribe, total: 1, done: 1)
        #expect(one.shouldNotify(isOn: true, level: .everyRun))
        #expect(!one.shouldNotify(isOn: true, level: .threeOrMore))
        #expect(three.shouldNotify(isOn: true, level: .threeOrMore))
        #expect(!three.shouldNotify(isOn: true, level: .onlyMine))
        #expect(mine.shouldNotify(isOn: true, level: .onlyMine))
        #expect(!mine.shouldNotify(isOn: false, level: .everyRun))
        #expect(!ProcessingNotice(job: .meetingCheck, total: 0, done: 0).shouldNotify(isOn: true, level: .everyRun))
    }

    @Test func everyJobExplainsItselfAndItsSetting() {
        for job in ProcessingNotice.Job.allCases {
            #expect(!job.definition.isEmpty)
            #expect(job.settingPath.hasPrefix("Settings › "))
        }
        #expect(ProcessingNoticeLevel.stored(nil) == .threeOrMore)
        #expect(ProcessingNoticeLevel.stored("everyRun") == .everyRun)
    }
}
