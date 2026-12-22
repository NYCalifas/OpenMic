import AVFoundation
import OpenMicCore
import os

/// All-day microphone capture.
///
///   mic → 16 kHz mono Float32 → EnergyVAD gate → AAC file only while speech
///
/// Silence is never written: the biggest saving for battery, storage and
/// transcription time.
///
/// This type only reports what happened (`CaptureEvent`). Deciding whether to
/// restart after a call, a route change or a media-services reset is the job of
/// `ListeningSupervisor` (OpenMicCore), which is unit tested.
///
/// iOS rules respected:
/// - Capture must START in the foreground (or from an `AudioRecordingIntent` with a
///   Live Activity, Phase 2). It continues in the background via the `audio` mode.
/// - The orange microphone indicator is always visible while listening.
@MainActor
final class AudioCaptureEngine: AudioCapturing {
    var onEvent: (@MainActor (CaptureEvent) -> Void)?
    private(set) var isRunning = false

    private let log = Logger(subsystem: "app.openmic", category: "capture")
    private var engine = AVAudioEngine()
    private let processor: CaptureProcessor
    private var observers: [NSObjectProtocol] = []
    private var micChoice: MicChoice = .iPhone

    init(store: AudioStoring) {
        processor = CaptureProcessor(store: store)
        processor.deliver = { [weak self] event in
            Task { @MainActor in self?.onEvent?(event) }
        }
        observeSession()
    }

    func setSensitivity(_ value: Double) { processor.setSensitivity(value) }

    func start() throws {
        guard !isRunning else { return }
        do {
            try configureSession()
        } catch {
            throw Self.mapped(error)
        }
        try startEngine()
    }

    /// Says why iOS refused the mic. "Another app" only when that's what iOS reports:
    /// a refused restart in the background used to show the same banner.
    static func mapped(_ error: Error) -> OpenMicError {
        if let known = error as? OpenMicError { return known }
        switch AVAudioSession.ErrorCode(rawValue: (error as NSError).code) {
        case .cannotStartRecording: return .micBlockedInBackground
        case .insufficientPriority, .cannotInterruptOthers, .siriIsRecording: return .microphoneUnavailable
        default: return .audioEngineFailed(error.localizedDescription)
        }
    }

    func setMicChoice(_ choice: MicChoice) {
        guard choice != micChoice else { return }
        micChoice = choice
        guard isRunning else { return }
        // Switch live: keep the session active (it can't be re-activated from the
        // background), rebuild the tap for the new input's format.
        halt()
        do {
            try configureSession()
            try startEngine()
        } catch {
            log.error("Mic switch failed: \(error.localizedDescription)")
            onEvent?(.routeChanged)          // supervisor restarts capture
        }
    }

    var activeMic: MicChoice {
        let bluetooth: Set<AVAudioSession.Port> = [.bluetoothHFP, .bluetoothLE]
        return AVAudioSession.sharedInstance().currentRoute.inputs.contains { bluetooth.contains($0.portType) } ? .airPods : .iPhone
    }

    private func startEngine() throws {
        var input = engine.inputNode
        var inputFormat = input.outputFormat(forBus: 0)
        if inputFormat.sampleRate == 0 {
            // An engine whose input was first read while the session couldn't record
            // (e.g. during playback) can keep a 0 Hz format. A fresh engine reads it again.
            engine = AVAudioEngine()
            input = engine.inputNode
            inputFormat = input.outputFormat(forBus: 0)
        }
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else { throw OpenMicError.microphoneUnavailable }
        try processor.configure(inputFormat: inputFormat)

        // A second tap on the same bus is a fatal AVAudioEngine assertion. After an
        // interruption the old tap can still be installed, so always clear it first.
        if engine.isRunning { engine.stop() }
        input.removeTap(onBus: 0)
        // format nil: the tap takes the input's format at this moment. Passing the format read
        // above crashed build 202612171307 (SIGABRT in installTap, background restart) when the
        // mic changed in between: AVAudioEngine raises an NSException on a format mismatch, which
        // Swift can't catch. The processor follows each buffer's own format, and anything Apple
        // still raises becomes a Swift error so the supervisor retries instead of the app closing.
        let tap = Self.tapBlock(for: processor)
        if let exception = OMCatchObjCException({
            input.installTap(onBus: 0, bufferSize: 4096, format: nil, block: tap)
        }) {
            log.error("installTap raised \(exception.name.rawValue): \(exception.reason ?? "")")
            _ = OMCatchObjCException { input.removeTap(onBus: 0) }
            throw OpenMicError.audioEngineFailed(exception.reason ?? exception.name.rawValue)
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw Self.mapped(error)
        }
        isRunning = true
        log.info("Capture started at \(inputFormat.sampleRate) Hz")
    }

    /// The user paused: stop and give the audio session back to other apps.
    func stop() {
        guard isRunning else { return }
        halt()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// Stops capture but keeps the audio session active. iOS refuses to re-activate a
    /// recording session from the background, so every stop that will be followed by a
    /// restart (route change, playback, dictation, media reset) must use this, not `stop()`.
    func pause() {
        guard isRunning else { return }
        halt()
    }

    func rebuild() {
        halt()
        engine = AVAudioEngine()
    }

    private func halt() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        isRunning = false
        processor.flush()
    }

    /// The tap runs on a real-time audio thread. Building the block in a nonisolated
    /// context keeps it from inheriting main-actor isolation, which Swift 6 checks at
    /// runtime (`dispatch_assert_queue` crash).
    private nonisolated static func tapBlock(for processor: CaptureProcessor) -> AVAudioNodeTapBlock {
        { @Sendable buffer, _ in processor.handle(buffer) }
    }

    private func configureSession() throws {
        let session = AVAudioSession.sharedInstance()
        // playAndRecord + mixWithOthers: never silence the user's music or podcasts.
        // iPhone: built-in mic, AirPods only for sound out (A2DP keeps music quality).
        // AirPods: their mic (HFP), in full bandwidth where supported (iOS 26+, H2 AirPods).
        let options: AVAudioSession.CategoryOptions = micChoice == .airPods
            ? [.mixWithOthers, .defaultToSpeaker, .allowBluetoothHFP, .bluetoothHighQualityRecording]
            : [.mixWithOthers, .defaultToSpeaker, .allowBluetoothA2DP]
        try session.setCategory(.playAndRecord, mode: .default, options: options)
        try session.setPreferredSampleRate(AudioFormat.sampleRate)  // a hint; hardware may ignore it
        try session.setPreferredIOBufferDuration(0.1)               // larger buffers = fewer wake-ups
        try session.setActive(true)
        let wanted: Set<AVAudioSession.Port> = micChoice == .airPods ? [.bluetoothHFP, .bluetoothLE] : [.builtInMic]
        let preferred = session.availableInputs?.first { wanted.contains($0.portType) }
        try? session.setPreferredInput(preferred)   // nil = system default (AirPods gone → iPhone)
    }

    // MARK: Session notifications → events

    private func observeSession() {
        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()

        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification,
                                            object: session, queue: .main) { [weak self] note in
            let typeRaw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let optionsRaw = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let reasonRaw = note.userInfo?[AVAudioSessionInterruptionReasonKey] as? UInt
            MainActor.assumeIsolated {
                guard let self, let typeRaw, let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else { return }
                switch type {
                case .began:
                    // iOS has stopped the engine; release the tap too so the
                    // automatic restart can install a fresh one.
                    self.engine.inputNode.removeTap(onBus: 0)
                    self.engine.stop()
                    self.processor.flush()
                    self.isRunning = false
                    if reasonRaw.flatMap(AVAudioSession.InterruptionReason.init(rawValue:)) == .builtInMicMuted {
                        self.onEvent?(.micMuted)
                    }
                    self.onEvent?(.interruptionBegan)
                case .ended:
                    let resume = AVAudioSession.InterruptionOptions(rawValue: optionsRaw).contains(.shouldResume)
                    self.onEvent?(.interruptionEnded(shouldResume: resume))
                @unknown default:
                    break
                }
            }
        })

        // New headset / AirPods change the input format: the tap must be rebuilt.
        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification,
                                            object: session, queue: .main) { [weak self] note in
            let reasonRaw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            MainActor.assumeIsolated {
                guard let self, self.isRunning else { return }
                let reason = reasonRaw.flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
                guard reason == .newDeviceAvailable || reason == .oldDeviceUnavailable else { return }
                self.halt()        // keep the session: a restart from the background needs it
                if reason == .oldDeviceUnavailable { self.onEvent?(.headsetDisconnected) }
                self.onEvent?(.routeChanged)
            }
        })

        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification,
                                            object: session, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.engine.inputNode.removeTap(onBus: 0)
                self.isRunning = false
                self.processor.flush()
                self.onEvent?(.mediaServicesReset)
            }
        })
    }

    isolated deinit {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
    }
}

/// Audio-thread half of capture: conversion, VAD and file writing.
/// Never touches the main actor directly; all state is guarded by `lock`.
private final class CaptureProcessor: @unchecked Sendable {
    var deliver: (@Sendable (CaptureEvent) -> Void)?
    /// Longest single file. Long monologues are split so transcription stays bounded.
    /// Clips close (and become safe to process) at least every 60 s of speech.
    let maxSegmentDuration: TimeInterval = 60
    /// Audio kept before the VAD fires so first words aren't clipped.
    let preRollMax: TimeInterval = 0.5

    private let store: AudioStoring
    private let lock = NSLock()
    private let log = Logger(subsystem: "app.openmic", category: "capture")
    private let targetFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: AudioFormat.sampleRate,
                                             channels: 1, interleaved: false)!
    private var converter: AVAudioConverter?
    private var vad = EnergyVAD()
    private var preRoll: [AVAudioPCMBuffer] = []
    private var file: AVAudioFile?
    private var fileName: String?
    private var fileStartedAt: Date?
    private var lastLevelSent = Date.distantPast

    init(store: AudioStoring) { self.store = store }

    func setSensitivity(_ value: Double) { lock.withLock { vad.setSensitivity(value) } }

    func configure(inputFormat: AVAudioFormat) throws {
        guard let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            throw OpenMicError.audioEngineFailed("No converter from \(inputFormat)")
        }
        lock.withLock { self.converter = converter }
    }

    func handle(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        defer { lock.unlock() }
        guard let converted = convert(buffer), let channel = converted.floatChannelData?[0] else { return }

        let event = vad.process(UnsafeBufferPointer(start: channel, count: Int(converted.frameLength)),
                                sampleRate: AudioFormat.sampleRate)
        switch event {
        case .speechStarted:
            // The file starts with the pre-roll and this buffer, so its first sample was heard
            // that long ago. Without this, every line was placed up to ~0.6 s late and lines at
            // the end of a clip fell outside it (no tap-to-play, no speaker; Javier 2026-12-15).
            let heldBack = preRoll.reduce(0.0) { $0 + Double($1.frameLength) } + Double(converted.frameLength)
            openFile(startedAt: Date.now.addingTimeInterval(-heldBack / targetFormat.sampleRate))
            preRoll.forEach { try? file?.write(from: $0) }
            preRoll.removeAll()
            try? file?.write(from: converted)
            deliver?(.speechStarted)
        case .speechContinuing:
            try? file?.write(from: converted)
            if let start = fileStartedAt, Date.now.timeIntervalSince(start) > maxSegmentDuration {
                closeFile()
                openFile()   // roll over long segments
            }
        case .speechEnded:
            try? file?.write(from: converted)
            closeFile()
            deliver?(.speechEnded)
        case .silence:
            pushPreRoll(converted)
        }

        if Date.now.timeIntervalSince(lastLevelSent) > 0.1 {   // ≤ 10 Hz UI updates
            lastLevelSent = .now
            deliver?(.level(vad.normalizedLevel))
        }
    }

    /// Closes any open file (interruption, stop). Safe to call from any thread.
    func flush() {
        lock.withLock {
            closeFile()
            preRoll.removeAll()
            vad = EnergyVAD(thresholdDB: vad.thresholdDB, hangover: vad.hangover, attack: vad.attack)
        }
    }

    // MARK: Lock held below

    private func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        // The tap follows the mic's live format, so a route change can bring buffers in a
        // new format before the engine is rebuilt: follow it instead of failing every buffer.
        if converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: targetFormat)
        }
        guard let converter else { return nil }
        let ratio = targetFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return nil }
        nonisolated(unsafe) var consumed = false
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

    private func openFile(startedAt: Date = .now) {
        // ADTS AAC (.aac): a plain stream of self-contained frames, so a file cut off
        // when iOS closes the app is still readable up to its last frame. (.m4a needs
        // an index written at close and is unreadable without it.) Same size as .m4a.
        let name = "\(UUID().uuidString).aac"
        let url = store.url(for: name)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: AudioFormat.sampleRate,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: AudioFormat.aacBitRate
        ]
        do {
            file = try AVAudioFile(forWriting: url, settings: settings,
                                   commonFormat: .pcmFormatFloat32, interleaved: false)
            try? FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: url.path(percentEncoded: false))
            fileName = name
            fileStartedAt = startedAt
        } catch {
            log.error("Could not open audio file: \(error.localizedDescription)")
            file = nil
        }
    }

    private func closeFile() {
        guard file != nil, let name = fileName, let start = fileStartedAt else { return }
        file = nil          // AVAudioFile finalises on release
        fileName = nil
        fileStartedAt = nil
        deliver?(.segment(CapturedSegment(fileName: name, startedAt: start, endedAt: .now)))
    }
}
