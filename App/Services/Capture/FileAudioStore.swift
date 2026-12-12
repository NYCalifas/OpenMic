import AVFoundation
import Foundation
import OpenMicCore

/// Application Support/Audio: excluded from backups, protected until first unlock
/// so the app can keep writing while the phone is locked in a pocket.
struct FileAudioStore: AudioStoring {
    let directory: URL

    init(directory: URL = URL.applicationSupportDirectory.appending(path: "Audio", directoryHint: .isDirectory)) {
        self.directory = directory
        Self.prepare(directory)
    }

    func url(for fileName: String) -> URL { directory.appending(path: fileName) }

    func loadSamples(of clips: [AudioClipRef]) throws -> (samples: [Float], offsets: [String: TimeInterval]) {
        var samples: [Float] = []
        var offsets: [String: TimeInterval] = [:]
        for clip in clips.sorted(by: { $0.startedAt < $1.startedAt }) {
            let url = url(for: clip.fileName)
            guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { continue }
            let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
            offsets[clip.fileName] = Double(samples.count) / AudioFormat.sampleRate
            // Read in chunks until the end. Clips are ADTS AAC (no index), so `file.length`
            // can be 0 or an estimate; sizing one buffer from it read nothing, and every
            // conversation then looked like its audio was gone (Javier 2026-12-12).
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 16_384) else { continue }
            while true {
                do { try file.read(into: buffer) } catch {
                    if samples.count > Int(offsets[clip.fileName, default: 0] * AudioFormat.sampleRate) { break }  // cut-off clip: keep what was read
                    throw error
                }
                guard buffer.frameLength > 0, let channel = buffer.floatChannelData?[0] else { break }
                samples.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
            }
        }
        return (samples, offsets)
    }

    func storedClips() -> [(fileName: String, createdAt: Date, duration: TimeInterval)] {
        let keys: [URLResourceKey] = [.creationDateKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys)) ?? []
        return urls.compactMap { url in
            guard let file = try? AVAudioFile(forReading: url), file.length > 0 else { return nil }
            let created = (try? url.resourceValues(forKeys: Set(keys)).creationDate) ?? .now
            return (url.lastPathComponent, created, Double(file.length) / file.processingFormat.sampleRate)
        }
    }

    func delete(_ fileName: String) {
        try? FileManager.default.removeItem(at: url(for: fileName))
    }

    func deleteAll() {
        try? FileManager.default.removeItem(at: directory)
        Self.prepare(directory)
    }

    private static func prepare(_ directory: URL) {
        guard !FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)) else { return }
        try? FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var url = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }
}

enum AudioFormat {
    static let sampleRate: Double = 16_000
    /// ≈ 11 MB per hour of speech.
    static let aacBitRate = 24_000
}
