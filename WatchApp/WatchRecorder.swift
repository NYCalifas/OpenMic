import AVFoundation
import Foundation
import Observation
import OpenMicCore
import os
import WatchKit

/// The Watch backup mic (Option B). Records 16 kHz mono AAC in 60 s clips, the
/// same rhythm as iPhone, and hands each finished clip to `onClip`. Silent clips
/// are dropped on the Watch. watchOS only lets the mic start from a tap while the
/// app is open; after that it keeps recording in the background (audio
/// background mode). After a call or Siri it can't restart by itself.
@MainActor
@Observable
final class WatchRecorder: NSObject {
    enum State: Equatable {
        case idle
        case recording
        /// A call or Siri took the mic; one tap continues.
        case interrupted
    }

    private(set) var state: State = .idle
    /// Start of this recording stretch (timer on W9).
    private(set) var startedAt: Date?
    /// Recent levels, 0…1, oldest first (the waveform on W9).
    private(set) var levels: [Float] = Array(repeating: 0, count: 24)

    /// A finished clip and its file, which the receiver now owns.
    @ObservationIgnored var onClip: ((WatchClip, URL) -> Void)?

    var isRecording: Bool { state == .recording }

    @ObservationIgnored private var recorder: AVAudioRecorder?
    @ObservationIgnored private var clipID = UUID()
    @ObservationIgnored private var clipStart = Date()
    @ObservationIgnored private var clipPeak: Float = -160
    @ObservationIgnored private var meterTimer: Timer?
    @ObservationIgnored private var interruptionObserver: NSObjectProtocol?
    @ObservationIgnored private let log = Logger(subsystem: "app.openmic.watch", category: "recorder")

    /// Unsent clips live here until the iPhone confirms it has them.
    static let directory: URL = {
        let url = URL.applicationSupportDirectory.appending(path: "WatchClips", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    enum RecorderError: LocalizedError {
        case couldNotStart
        var errorDescription: String? { "The Watch mic couldn't start." }
    }

    /// Call only from a tap while the app is open (watchOS rule).
    func start() throws {
        guard state != .recording else { return }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default)
        try session.setActive(true)
        try beginClip()
        state = .recording
        startedAt = startedAt ?? .now
        startMeter()
        observeInterruptions()
        WKInterfaceDevice.current().play(.start)
    }

    func stop() {
        finishClip()
        meterTimer?.invalidate()
        meterTimer = nil
        recorder = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        state = .idle
        startedAt = nil
        levels = Array(repeating: 0, count: levels.count)
        WKInterfaceDevice.current().play(.stop)
    }

    // MARK: Clips

    private func beginClip() throws {
        clipID = UUID()
        clipStart = .now
        clipPeak = -160
        let url = Self.directory.appending(path: WatchClip.fileName(for: clipID))
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 24_000      // ≈ 11 MB per hour, same as iPhone clips
        ]
        let recorder = try AVAudioRecorder(url: url, settings: settings)
        recorder.isMeteringEnabled = true
        guard recorder.record() else { throw RecorderError.couldNotStart }
        self.recorder = recorder
    }

    /// Closes the current file and sends it on, unless it was silence.
    private func finishClip() {
        guard let recorder else { return }
        recorder.stop()
        self.recorder = nil
        let clip = WatchClip(id: clipID, startedAt: clipStart, endedAt: .now, peakPower: clipPeak)
        if WatchRecording.isWorthSending(clip) {
            onClip?(clip, recorder.url)
        } else {
            try? FileManager.default.removeItem(at: recorder.url)
        }
    }

    private func startMeter() {
        meterTimer?.invalidate()
        meterTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func tick() {
        guard let recorder, state == .recording else { return }
        recorder.updateMeters()
        clipPeak = max(clipPeak, recorder.peakPower(forChannel: 0))
        let average = recorder.averagePower(forChannel: 0)            // dBFS, -160…0
        levels.removeFirst()
        levels.append(max(0, min(1, (average + 50) / 50)))
        if Date.now.timeIntervalSince(clipStart) >= WatchRecording.clipLength {
            finishClip()
            do {
                try beginClip()
            } catch {
                log.error("Next clip failed: \(error.localizedDescription)")
                stop()
            }
        }
    }

    // MARK: Interruptions (calls, Siri)

    private func observeInterruptions() {
        guard interruptionObserver == nil else { return }
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            MainActor.assumeIsolated {
                guard raw == AVAudioSession.InterruptionType.began.rawValue else { return }
                self?.interrupted()
            }
        }
    }

    /// watchOS won't let the mic restart from the background: keep what we have and
    /// buzz so the user can tap Continue.
    private func interrupted() {
        guard state == .recording else { return }
        finishClip()
        meterTimer?.invalidate()
        meterTimer = nil
        state = .interrupted
        levels = Array(repeating: 0, count: levels.count)
        WKInterfaceDevice.current().play(.failure)
        WatchNotifications.recordingInterrupted()
    }
}
