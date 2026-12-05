import AVFoundation
import os

/// A finished slice of speech written to disk (16 kHz mono AAC).
struct CapturedSegment: Sendable {
    let fileURL: URL
    let startedAt: Date
    let endedAt: Date
}

/// All-day microphone capture.
///
/// Pipeline (runs on the AVAudioEngine tap thread, never the main thread):
///   mic → convert to 16 kHz mono Float32 → VAD gate → write AAC only while speech
///
/// Silence is never written, which is the single biggest saving for battery,
/// storage and transcription time.
///
/// iOS rules this class respects:
/// - Capture must START while the app is in the foreground (or from an
///   `AudioRecordingIntent` with a Live Activity). It then continues in the background
///   via the `audio` background mode, and the orange mic indicator stays visible.
/// - Phone calls, Siri and other recording apps take the mic. We stop cleanly,
///   then resume on `.shouldResume`; if iOS won't let us resume from the background,
///   the coordinator posts a "Tap to resume" notification.
final class AudioCaptureEngine: @unchecked Sendable {
    enum State: Equatable { case idle, listening, capturingSpeech, interrupted, failed(String) }

    // Callbacks are delivered on the main actor.
    var onStateChange: (@MainActor (State) -> Void)?
    var onLevel: (@MainActor (Float) -> Void)?
    var onSegment: (@MainActor (CapturedSegment) -> Void)?

    /// Longest single file. Long monologues are split so transcription stays bounded.
    var maxSegmentDuration: TimeInterval = 300

    private let log = Logger(subsystem: "app.openmic", category: "capture")
    private let engine = AVAudioEngine()
    private let lock = NSLock()

    private let targetFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                             sampleRate: 16_000, channels: 1, interleaved: false)!
    private var converter: AVAudioConverter?
    private var vad = VoiceActivityDetector()

    // Keep ~0.5 s of audio before the VAD fires so first words aren't clipped.
    private var preRoll: [AVAudioPCMBuffer] = []
    private let preRollMax: TimeInterval = 0.5

    private var file: AVAudioFile?
    private var fileStartedAt: Date?
    private var lastLevelSent = Date.distantPast
    private var observers: [NSObjectProtocol] = []
    private(set) var isRunning = false

    init() {
        observeSession()
    }

    deinit { observers.forEach { NotificationCenter.default.removeObserver($0) } }

    func setSensitivity(_ value: Double) {
        lock.withLock { vad.thresholdDB = Float(18 - value * 12) } // 0 → 18 dB, 1 → 6 dB
    }

    // MARK: Start / stop

    func start() throws {
        guard !isRunning else { return }
        try configureSession()

        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0 else { throw CaptureError.noInput }
        converter = AVAudioConverter(from: inputFormat, to: targetFormat)

        input.installTap(onBus: 0, bufferSize: 4096, format: inputFormat) { [weak self] buffer, _ in
            self?.handle(buffer)
        }
        engine.prepare()
        try engine.start()
        isRunning = true
        emit(.listening)
        log.info("Capture started at \(inputFormat.sampleRate) Hz")
    }

    func stop() {
        guard isRunning else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        isRunning = false
        lock.withLock { closeFile() }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        emit(.idle)
    }

    private func configureSession() throws {
        let session = AVAudioSession.sharedInstance()
        // playAndRecord + mixWithOthers: we never silence the user's music or podcasts.
        try session.setCategory(.playAndRecord,
                                mode: .default,
                                options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothA2DP])
        try session.setPreferredSampleRate(16_000)        // a hint; hardware may ignore it
        try session.setPreferredIOBufferDuration(0.1)     // larger buffers = fewer wake-ups
        try session.setActive(true)
    }

    // MARK: Audio thread

    private func handle(_ buffer: AVAudioPCMBuffer) {
        guard let converted = convert(buffer) else { return }

        lock.lock()
        defer { lock.unlock() }

        let event = vad.process(converted)
        let level = vad.normalizedLevel

        switch event {
        case .speechStarted:
            openFile()
            preRoll.forEach { try? file?.write(from: $0) }
            preRoll.removeAll()
            try? file?.write(from: converted)
            emit(.capturingSpeech)
        case .speechContinuing:
            try? file?.write(from: converted)
            if let start = fileStartedAt, Date.now.timeIntervalSince(start) > maxSegmentDuration {
                closeFile(); openFile()   // roll over long segments
            }
        case .speechEnded:
            try? file?.write(from: converted)
            closeFile()
            emit(.listening)
        case .silence:
            pushPreRoll(converted)
        }

        if Date.now.timeIntervalSince(lastLevelSent) > 0.1 {   // ~10 Hz UI updates max
            lastLevelSent = .now
            let callback = onLevel
            Task { @MainActor in callback?(level) }
        }
    }

    private func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let converter else { return nil }
        let ratio = targetFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return nil }

        var consumed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if consumed { status.pointee = .noDataNow; return nil }
            consumed = true
            status.pointee = .haveData
            return buffer
        }
        return error == nil ? out : nil
    }

    private func pushPreRoll(_ buffer: AVAudioPCMBuffer) {
        preRoll.append(buffer)
        var total = preRoll.reduce(0.0) { $0 + Double($1.frameLength) / targetFormat.sampleRate }
        while total > preRollMax, !preRoll.isEmpty {
            total -= Double(preRoll.removeFirst().frameLength) / targetFormat.sampleRate
        }
    }

    // MARK: Files (call with lock held)

    private func openFile() {
        let url = Storage.audioDirectory.appending(path: "\(UUID().uuidString).m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 24_000          // ≈ 11 MB per hour of *speech*
        ]
        do {
            file = try AVAudioFile(forWriting: url, settings: settings,
                                   commonFormat: .pcmFormatFloat32, interleaved: false)
            try? FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                ofItemAtPath: url.path())
            fileStartedAt = .now
        } catch {
            log.error("Could not open audio file: \(error.localizedDescription)")
            file = nil
        }
    }

    private func closeFile() {
        guard let file, let start = fileStartedAt else { return }
        let url = file.url
        self.file = nil          // AVAudioFile finalises on deinit
        fileStartedAt = nil
        let segment = CapturedSegment(fileURL: url, startedAt: start, endedAt: .now)
        let callback = onSegment
        Task { @MainActor in callback?(segment) }
    }

    private func emit(_ state: State) {
        let callback = onStateChange
        Task { @MainActor in callback?(state) }
    }

    // MARK: Interruptions & route changes

    private func observeSession() {
        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()

        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification,
                                            object: session, queue: nil) { [weak self] note in
            guard let self,
                  let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            switch type {
            case .began:
                self.lock.withLock { self.closeFile() }
                self.emit(.interrupted)
            case .ended:
                let optionsRaw = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                if AVAudioSession.InterruptionOptions(rawValue: optionsRaw).contains(.shouldResume) {
                    self.restart()
                }
            @unknown default: break
            }
        })

        // New headset / AirPods change the input format: rebuild the tap.
        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification,
                                            object: session, queue: nil) { [weak self] _ in
            guard let self, self.isRunning else { return }
            self.restart()
        })

        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification,
                                            object: session, queue: nil) { [weak self] _ in
            self?.restart()
        })
    }

    func restart() {
        stop()
        do { try start() } catch {
            log.error("Restart failed: \(error.localizedDescription)")
            emit(.interrupted)   // coordinator asks the user to tap to resume
        }
    }
}

enum CaptureError: LocalizedError {
    case noInput
    var errorDescription: String? { "No microphone input is available." }
}
