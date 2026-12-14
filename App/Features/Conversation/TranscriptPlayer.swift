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
        guard let url = resolve(piece.fileName), let audio = try? AVAudioPlayer(contentsOf: url) else {
            pieceIndex += 1                       // this clip is gone: skip it
            return startPiece()
        }
        audio.enableRate = true
        audio.rate = rate
        audio.currentTime = piece.from
        audio.prepareToPlay()
        audio.play()
        player = audio
        isPlaying = true
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                guard let self, let player = self.player else { return }
                let position = player.currentTime
                self.elapsed = self.playedBefore + max(0, position - piece.from)
                self.progress = min(1, self.elapsed / self.total)
                if position >= piece.to || (!player.isPlaying && self.isPlaying) {
                    self.playedBefore += piece.to - piece.from
                    self.pieceIndex += 1
                    self.startPiece()
                    return
                }
            }
        }
    }

}
