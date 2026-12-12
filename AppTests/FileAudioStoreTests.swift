import AVFoundation
import Foundation
import Testing
@testable import OpenMic

/// Javier 2026-12-12: every line said "Unknown". Clips are ADTS AAC with no index, and
/// reading one buffer sized by `AVAudioFile.length` came back empty, so speakers were
/// never separated. This writes a clip the way capture does and reads it back.
@Suite("FileAudioStore")
struct FileAudioStoreTests {
    @Test func readsWholeAACClip() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "audio-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = FileAudioStore(directory: directory)
        let name = "clip.aac"
        let seconds = 3.0
        let rate = AudioFormat.sampleRate
        do {
            let file = try AVAudioFile(forWriting: store.url(for: name), settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: rate,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: AudioFormat.aacBitRate
            ], commonFormat: .pcmFormatFloat32, interleaved: false)
            let frames = AVAudioFrameCount(rate * seconds)
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames))
            buffer.frameLength = frames
            let channel = try #require(buffer.floatChannelData?[0])
            for i in 0..<Int(frames) { channel[i] = 0.3 * sin(Float(i) * 2 * .pi * 220 / Float(rate)) }
            try file.write(from: buffer)
        }   // released = finalized, like capture's closeFile()

        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let (samples, offsets) = try store.loadSamples(of: [
            AudioClipRef(fileName: name, startedAt: start, endedAt: start.addingTimeInterval(seconds))
        ])
        #expect(offsets[name] == 0)
        #expect(Double(samples.count) > rate * (seconds - 0.5))   // the whole clip, not nothing
    }
}
