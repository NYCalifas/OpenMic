import Foundation
import Testing
@testable import OpenMicCore

@Suite("Settings")
struct SettingsTests {
    @Test(arguments: [
        (ProcessingMode.live, false, false, true),
        (.live, false, true, false),
        (.batterySaver, false, false, false),
        (.batterySaver, true, false, true),
        (.batterySaver, true, true, false),
    ])
    func processingRules(mode: ProcessingMode, charging: Bool, hot: Bool, expected: Bool) {
        #expect(mode.mayProcess(isCharging: charging, thermalIsSerious: hot) == expected)
    }

    @Test func consentVersioning() {
        #expect(Consent.needsConsent(storedVersion: 0))
        #expect(!Consent.needsConsent(storedVersion: Consent.currentVersion))
    }

    @Test func conversationGap() {
        let s = ConversationSegmenter(gap: 120)
        #expect(!s.continues(lastEnd: nil, clipStart: 0))
        #expect(s.continues(lastEnd: 100, clipStart: 219))
        #expect(!s.continues(lastEnd: 100, clipStart: 220))
    }
}

@Suite("Onboarding")
struct OnboardingTests {
    @Test func consentBlocksUntilAcknowledged() {
        var flow = OnboardingFlow()
        do { let moved = flow.advance(); #expect(moved) }          // welcome → privacy
        do { let moved = flow.advance(); #expect(moved) }          // privacy → consent
        #expect(flow.step == .consent)
        do { let moved = flow.advance(); #expect(!moved) }
        flow.answers.acknowledgedRecordingLaws = true
        flow.answers.acknowledgedNoSecretRecording = true
        #expect(!flow.canContinue)
        flow.answers.isAdult = true
        do { let moved = flow.advance(); #expect(moved) }
        #expect(flow.step == .microphone)
        do { let moved = flow.advance(); #expect(!moved) }
        flow.answers.microphoneGranted = true
        do { let moved = flow.advance(); #expect(moved) }
    }

    @Test func optionalStepsNeverBlock() {
        var flow = OnboardingFlow(includesLocation: false)
        #expect(!flow.steps.contains(.location))
        flow.answers = {
            var a = OnboardingFlow.Answers()
            a.acknowledgedRecordingLaws = true; a.acknowledgedNoSecretRecording = true; a.isAdult = true
            a.microphoneGranted = true; a.speechGranted = true
            return a
        }()
        while flow.advance() {}
        #expect(flow.step == .done)
        #expect(flow.progress == 1)
        flow.back()
        #expect(flow.step == .done)
    }

    @Test func speechCanBeSkipped() {
        var flow = OnboardingFlow()
        flow.answers.acknowledgedRecordingLaws = true
        flow.answers.acknowledgedNoSecretRecording = true
        flow.answers.isAdult = true
        flow.answers.microphoneGranted = true
        while flow.step != .speech { flow.advance() }
        #expect(!flow.canContinue)
        flow.answers.speechSkipped = true
        #expect(flow.canContinue)
    }

    /// Cloud summaries are hidden until Apple approves Private Cloud Compute (2026-12-08).
    @Test func cloudChoiceIsHiddenByDefault() {
        #expect(!OnboardingFlow().steps.contains(.intelligence))
        #expect(OnboardingFlow(includesIntelligence: true).steps.contains(.intelligence))
    }

    @Test func backGoesToPreviousStep() {
        var flow = OnboardingFlow()
        flow.advance(); flow.advance()
        flow.back()
        #expect(flow.step == .privacy)
        flow.back(); flow.back()
        #expect(flow.step == .welcome)
    }
}

@Suite("Battery report")
struct BatteryReportTests {
    let t0 = Date(timeIntervalSince1970: 0)
    func at(_ hours: Double, _ level: Double, charging: Bool = false) -> BatteryReport.Sample {
        .init(time: t0.addingTimeInterval(hours * 3600), level: level, isCharging: charging)
    }

    @Test func extrapolatesPer12Hours() throws {
        let report = BatteryReport(samples: [at(0, 1.0), at(3, 0.95), at(6, 0.90)])
        #expect(report.hoursOnBattery == 6)
        #expect(abs(try #require(report.percentUsed) - 10) < 1e-9)
        #expect(abs(try #require(report.per12Hours) - 20) < 1e-9)
        #expect(report.meetsBatteryGoal == true)
    }

    @Test func excludesChargingAndUnknown() {
        let report = BatteryReport(samples: [at(0, 0.5), at(1, 0.45), at(2, 0.80, charging: true),
                                             at(3, 0.95, charging: true), at(4, -1), at(5, 0.90)])
        #expect(report.hoursOnBattery == 1)
        #expect(report.meetsBatteryGoal == false)  // 5 %/h → 60 %/12 h
    }

    @Test func tooShortHasNoProjection() {
        let report = BatteryReport(samples: [at(0, 1), at(0.25, 0.99)])
        #expect(report.per12Hours == nil)
        #expect(report.meetsBatteryGoal == nil)
        #expect(BatteryReport(samples: []).percentUsed == nil)
    }

    @Test func uptimeTracking() {
        var tracker = UptimeTracker(startedAt: t0, isListening: true)
        tracker.setListening(false, at: t0.addingTimeInterval(60))
        tracker.setListening(true, at: t0.addingTimeInterval(90))
        #expect(abs(tracker.uptime(at: t0.addingTimeInterval(120)) - 0.75) < 1e-9)
        let restored = UptimeTracker.restored(startedAt: t0, lastUptime: 0.5, lastSampleAt: t0.addingTimeInterval(100))
        #expect(restored.listenedSeconds == 50)
    }

    @Test func csvEscaping() {
        #expect(CSV.row(["a", "b,c", "say \"hi\"", "x\ny"]) == "a,\"b,c\",\"say \"\"hi\"\"\",\"x\ny\"")
    }
}

@Suite("Apple Intelligence errors")
struct AppleIntelligenceErrorTests {
    @Test func specificReasonsDontPromiseAutomaticRetry() {
        for error in [OpenMicError.appleIntelligenceOff, .summaryLanguageUnsupported, .summaryBlocked, .appleIntelligenceUnsupportedDevice] {
            #expect(error.errorDescription?.isEmpty == false)
            #expect(error.recoverySuggestion?.contains("try again automatically") == false)
        }
        #expect(OpenMicError.appleIntelligenceDownloading.isTransient)
        #expect(OpenMicError.appleIntelligenceOff.recoverySuggestion?.contains("Apple Intelligence & Siri") == true)
    }
}
