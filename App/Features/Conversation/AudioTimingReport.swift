import AVFoundation
import Foundation
import OpenMicCore

/// A plain-text report of where a conversation's lines sit against its saved audio clips,
/// to find out why a line won't play (Javier 2026-12-16). More › Copy Audio Timing puts it
/// on the clipboard. It holds times, speakers and the first few words of each line, never audio.
enum AudioTimingReport {
    struct Clip: Sendable { let fileName: String; let startedAt: Date; let endedAt: Date; let url: URL? }
    struct Line: Sendable { let startedAt: Date; let endedAt: Date; let speaker: String; let words: String }

    /// Decodes each clip to measure its real length, so run it off the main thread.
    static func make(title: String, build: String, retention: String, engine: String,
                     clips: [Clip], lines: [Line]) -> String {
        let time = Date.FormatStyle().hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits)
            .secondFraction(.fractional(2))
        func t(_ date: Date) -> String { date.formatted(time) }
        func s(_ value: TimeInterval) -> String { String(format: "%.2f", value) }
        let sorted = clips.sorted { $0.startedAt < $1.startedAt }
        var out = "OpenMic audio timing\nBuild \(build) · Delete audio after: \(retention) · Engine: \(engine)\n"
        out += "Conversation: \(title)\n\nClips (\(sorted.count)): start – end · saved length · file length\n"
        for clip in sorted {
            let saved = clip.endedAt.timeIntervalSince(clip.startedAt)
            let file = clip.url.flatMap(decodedLength).map(s) ?? "missing"
            out += "\(t(clip.startedAt)) – \(t(clip.endedAt)) · \(s(saved)) · \(file)\n"
        }
        let planClips = sorted.map { PlaybackPlan.Clip(fileName: $0.fileName, startedAt: $0.startedAt, endedAt: $0.endedAt) }
        out += "\nLines (\(lines.count)): start – end · speaker · plays · words\n"
        for line in lines.sorted(by: { $0.startedAt < $1.startedAt }) {
            let pieces = PlaybackPlan.pieces(from: line.startedAt, to: line.endedAt, clips: planClips)
            let plays = pieces.isEmpty ? "NO AUDIO" : s(pieces.reduce(0) { $0 + $1.to - $1.from }) + " s"
            out += "\(t(line.startedAt)) – \(t(line.endedAt)) · \(line.speaker) · \(plays) · \(line.words)\n"
        }
        return out
    }

    /// Seconds of audio really in the file, read to the end (ADTS AAC has no index).
    private static func decodedLength(_ url: URL) -> TimeInterval? {
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)),
              let file = try? AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 16_384) else { return nil }
        var frames: AVAudioFramePosition = 0
        while (try? file.read(into: buffer)) != nil, buffer.frameLength > 0 { frames += AVAudioFramePosition(buffer.frameLength) }
        return Double(frames) / file.processingFormat.sampleRate
    }
}
