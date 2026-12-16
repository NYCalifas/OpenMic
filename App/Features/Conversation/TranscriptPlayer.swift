import AVFoundation
import Foundation
import Observation
import OpenMicCore

/// Plays the audio behind transcript lines (Harvey 2026-12-08: tap a sentence › Play,
/// then keep listening from there). Starts a moment before the line, follows along line
/// by line, and stops at the end of the paragraph unless "Keep Playing" is on.
/// Listening pauses while it plays, so OpenMic doesn't record itself.
@MainActor
@Observable
final class TranscriptPlayer {
    struct Line: Equatable {
        let id: UUID
        let speaker: String
        let startedAt: Date
        let pieces: [PlaybackPlan.Piece]
    }

    static let rates: [Float] = [1, 1.5, 2]

    private(set) var isActive = false
    private(set) var isPlaying = false
    private(set) var current: Line?
    /// 0…1 through the lines being played.
    private(set) var progress: Double = 0
    private(set) var elapsed: TimeInterval = 0
    var rate: Float = 1 { didSet { player?.rate = rate } }
    var keepPlaying = false

    private var lines: [Line] = []
    private var stopAfter = 0
    private var index = 0
    private var pieceIndex = 0
    private var player: AVAudioPlayer?
    private var ticker: Task<Void, Never>?
    private var total: TimeInterval = 1
    private var playedBefore: TimeInterval = 0
    private var resumeListening: (() -> Void)?
    /// True when playback set up the audio session itself (OpenMic wasn't listening).
    private var ownsSession = false
    private var resolve: (String) -> URL? = { _ in nil }
    /// Bumped for every piece, so a cut finished after Stop or a newer tap is dropped.
    private var generation = 0
    /// The temporary file being played (removed when the next piece starts or on Stop).
    private var excerptURL: URL?

    /// - Parameters:
    ///   - lines: the tapped line and everything after it, in order.
    ///   - paragraphEnd: how many of `lines` belong to the tapped paragraph (where it stops).
    ///   - pause / resume: hand the mic over while playing.
    func play(_ lines: [Line], paragraphEnd: Int, audioURL: @escaping (String) -> URL?,
              pauseListening: () -> Void, resumeListening: @escaping () -> Void) {
        stop()
        resolve = audioURL
        let playable = lines.filter { !$0.pieces.isEmpty }
        guard !playable.isEmpty else { return }
        pauseListening()
        self.resumeListening = resumeListening
        self.lines = playable
        stopAfter = min(max(paragraphEnd, 1), playable.count)
        index = 0
        pieceIndex = 0
        playedBefore = 0
        total = max(0.1, playable.prefix(stopAfter).flatMap(\.pieces).reduce(0) { $0 + ($1.to - $1.from) })
        // While listening, the session is already playAndRecord, which plays too. Switching
        // it to .playback and deactivating it afterwards meant iOS refused to restart the
        // mic if the user had left the app by the time playback ended.
        let session = AVAudioSession.sharedInstance()
        ownsSession = session.category != .playAndRecord
        if ownsSession {
            try? session.setCategory(.playback, mode: .spokenAudio)
            try? session.setActive(true)
        }
        isActive = true
        startPiece()
    }

    func togglePause() {
        guard let player else { return }
        if player.isPlaying { player.pause(); isPlaying = false } else { player.play(); isPlaying = true }
    }

    func stop() {
        ticker?.cancel()
        ticker = nil
        player?.stop()
        player = nil
        generation += 1
        removeExcerpt()
        guard isActive else { return }
        isActive = false
        isPlaying = false
        current = nil
        progress = 0
        elapsed = 0
        if ownsSession {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            ownsSession = false
        }
        resumeListening?()
        resumeListening = nil
    }

    // MARK: Private

    private func startPiece() {
        guard index < lines.count, index < (keepPlaying ? lines.count : stopAfter) else { return stop() }
        let line = lines[index]
        guard pieceIndex < line.pieces.count else {
            index += 1
            pieceIndex = 0
            return startPiece()
        }
        let piece = line.pieces[pieceIndex]
        current = line
        generation += 1
        let token = generation
        guard let url = resolve(piece.fileName) else { return skipPiece() }    // this clip is gone
        // Cut the piece out of its clip first, off the main thread. Jumping inside the ADTS AAC
        // clips with AVAudioPlayer was unreliable: a start past the file's real end played the
        // clip from 0:00, and `duration` read 47–112 s for a 60 s clip (Javier 2026-12-16:
        // a quarter second of the wrong sound). AVAudioFile decodes the clip exactly.
        Task { [weak self] in
            let excerpt = await Task.detached(priority: .userInitiated) {
                ClipExcerpt.write(from: url, start: piece.from, end: piece.to)
            }.value
            guard let self, self.isActive, self.generation == token else {
                if let excerpt { try? FileManager.default.removeItem(at: excerpt.url) }
                return
            }
            self.play(excerpt, of: piece, lineStart: line.startedAt)
        }
    }

    private func skipPiece() {
        pieceIndex += 1
        startPiece()
    }

    /// Less of the line itself than this (after the lead-in) isn't worth playing: it is the
    /// end of the clip before, not the line (a clip whose file ends before the line does).
    static let minimumLineAudio: TimeInterval = 0.3

    private func play(_ excerpt: ClipExcerpt?, of piece: PlaybackPlan.Piece, lineStart: Date) {
        removeExcerpt()
        guard let excerpt else { return skipPiece() }
        let leadIn = max(0, lineStart.timeIntervalSince(piece.startsAt))
        let wanted = piece.to - piece.from - leadIn                  // a very short line asks for less
        guard excerpt.duration - leadIn >= min(Self.minimumLineAudio, wanted * 0.5),
              let audio = try? AVAudioPlayer(contentsOf: excerpt.url) else {
            try? FileManager.default.removeItem(at: excerpt.url)
            return skipPiece()
        }
        excerptURL = excerpt.url
        audio.enableRate = true
        audio.rate = rate
        audio.prepareToPlay()
        audio.play()
        player = audio
        isPlaying = true
        let length = excerpt.duration
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                guard let self, let player = self.player else { return }
                let position = min(player.currentTime, length)
                self.elapsed = self.playedBefore + position
                self.progress = min(1, self.elapsed / self.total)
                if position >= length - 0.01 || (!player.isPlaying && self.isPlaying) {
                    self.playedBefore += piece.to - piece.from
                    self.pieceIndex += 1
                    self.startPiece()
                    return
                }
            }
        }
    }

    private func removeExcerpt() {
        if let excerptURL { try? FileManager.default.removeItem(at: excerptURL) }
        excerptURL = nil
    }

}

/// A piece of a clip, decoded and saved as a short PCM file to play from its start.
struct ClipExcerpt: Sendable {
    let url: URL
    /// Seconds of audio actually in it (less than asked when the clip ends sooner).
    let duration: TimeInterval

    /// Decodes the clip from the start (ADTS AAC has no index, the same way
    /// `FileAudioStore.loadSamples` reads it) and keeps `start…end` seconds.
    /// Nil when the clip can't be read or holds nothing in that range (past its real end).
    static func write(from source: URL, start: TimeInterval, end: TimeInterval) -> ClipExcerpt? {
        guard let file = try? AVAudioFile(forReading: source, commonFormat: .pcmFormatFloat32, interleaved: false)
        else { return nil }
        let format = file.processingFormat
        let rate = format.sampleRate
        let first = AVAudioFramePosition(max(0, start) * rate)
        let last = AVAudioFramePosition(max(start, end) * rate)
        guard last > first,
              let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(last - first)),
              let chunk = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_384)
        else { return nil }
        var position: AVAudioFramePosition = 0
        while position < last {
            do { try file.read(into: chunk) } catch { break }      // cut-off clip: keep what was read
            let count = AVAudioFramePosition(chunk.frameLength)
            guard count > 0 else { break }
            let from = max(first, position), to = min(last, position + count)
            if to > from {
                let space = AVAudioFramePosition(out.frameCapacity) - AVAudioFramePosition(out.frameLength)
                let take = min(to - from, space)
                for channel in 0..<Int(format.channelCount) {
                    guard let src = chunk.floatChannelData?[channel], let dst = out.floatChannelData?[channel] else { continue }
                    (dst + Int(out.frameLength)).update(from: src + Int(from - position), count: Int(take))
                }
                out.frameLength += AVAudioFrameCount(take)
            }
            position += count
        }
        guard out.frameLength > 0 else { return nil }
        let url = FileManager.default.temporaryDirectory.appending(path: "play-\(UUID().uuidString).caf")
        do {
            let target = try AVAudioFile(forWriting: url, settings: format.settings,
                                         commonFormat: .pcmFormatFloat32, interleaved: false)
            try target.write(from: out)
        } catch {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return ClipExcerpt(url: url, duration: Double(out.frameLength) / rate)
    }
}
