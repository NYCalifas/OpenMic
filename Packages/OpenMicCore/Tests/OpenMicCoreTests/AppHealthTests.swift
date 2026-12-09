import Foundation
import Testing
@testable import OpenMicCore

@Suite("App health (MetricKit)")
struct AppHealthTests {
    private let day1 = Date(timeIntervalSince1970: 1_796_000_000)
    private var day2: Date { day1.addingTimeInterval(86_400) }

    @Test func stoppedByIOSCountsOnlySystemReasons() {
        let day = DailyHealth(start: day1, end: day2,
                              foregroundExits: [.normal: 4, .watchdog: 1],
                              backgroundExits: [.memoryPressure: 2, .cpuLimit: 1, .abnormal: 3, .memoryLimit: 0])
        #expect(day.stoppedByIOS == 4)
        #expect(day.backgroundExits[.memoryLimit] == nil)   // zero counts dropped
    }

    @Test func resentDaysReplaceAndSortNewestFirst() {
        var log = HealthLog()
        log.add(days: [DailyHealth(start: day1, end: day2, backgroundExits: [.cpuLimit: 1])])
        log.add(days: [DailyHealth(start: day2, end: day2.addingTimeInterval(86_400)),
                       DailyHealth(start: day1, end: day2, backgroundExits: [.cpuLimit: 2])])
        #expect(log.days.count == 2)
        #expect(log.days.first?.start == day2)
        #expect(log.totalBackgroundExits[.cpuLimit] == 2)
    }

    @Test func eventsDeduplicateAndCap() {
        var log = HealthLog()
        let hang = HealthEvent(kind: .hang, date: day1, detail: "Hang 2.5 s")
        log.add(events: [hang, hang])
        log.add(events: [hang])
        #expect(log.events.count == 1)
        let many = (0..<(HealthLog.maxEvents + 10)).map {
            HealthEvent(kind: .cpuException, date: day1.addingTimeInterval(Double($0)), detail: "\($0)")
        }
        log.add(events: many)
        #expect(log.events.count == HealthLog.maxEvents)
        #expect(log.events.first?.detail == "\(HealthLog.maxEvents + 9)")   // newest kept
    }

    @Test func daysAreCapped() {
        var log = HealthLog()
        log.add(days: (0..<(HealthLog.maxDays + 5)).map {
            DailyHealth(start: day1.addingTimeInterval(Double($0) * 86_400), end: day2)
        })
        #expect(log.days.count == HealthLog.maxDays)
    }

    @Test func headline() {
        #expect(HealthLog().headline == "No reports yet")
        let log = HealthLog(days: [DailyHealth(start: day1, end: day2, backgroundExits: [.memoryLimit: 2])],
                            events: [HealthEvent(kind: .crash, date: day1, detail: "x"),
                                     HealthEvent(kind: .hang, date: day1, detail: "y")])
        #expect(log.headline == "iOS stopped OpenMic 2× · 1 crash · 1 hang")
        let clean = HealthLog(days: [DailyHealth(start: day1, end: day2, backgroundExits: [.normal: 1])])
        #expect(clean.headline == "iOS didn't stop OpenMic")
    }

    @Test func roundTripsThroughJSON() throws {
        let log = HealthLog(days: [DailyHealth(start: day1, end: day2, foregroundExits: [.watchdog: 1],
                                               backgroundExits: [.cpuLimit: 3], cpuSeconds: 812.5, peakMemoryMB: 410,
                                               backgroundAudioSeconds: 30_000, appVersion: "0.2.0 (1)",
                                               osVersion: "iPhone OS 27.2.1", deviceType: "iPhone16,1")],
                            events: [HealthEvent(kind: .hang, date: day1, detail: "Hang 3 s")])
        let data = try JSONEncoder().encode(log)
        #expect(try JSONDecoder().decode(HealthLog.self, from: data) == log)
    }

    @Test func csvHasOneRowPerReasonAndEvent() {
        let log = HealthLog(days: [DailyHealth(start: day1, end: day2,
                                               backgroundExits: [.cpuLimit: 1, .memoryPressure: 2], cpuSeconds: 10)],
                            events: [HealthEvent(kind: .crash, date: day1, detail: "EXC \"BAD\"")])
        let lines = log.csv().split(separator: "\n")
        #expect(lines.count == 1 + 1 + 2 + 1)     // header, day, 2 reasons, 1 event
        #expect(lines.last?.contains("'BAD'") == true)
        #expect(lines.allSatisfy { $0.split(separator: ",", omittingEmptySubsequences: false).count >= 15 })
    }
}
