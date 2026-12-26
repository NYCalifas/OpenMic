import AVFoundation
import Foundation
import Testing
@testable import OpenMic

/// Javier 2026-12-12: every line said "Unknown" and "the audio was already deleted", while
/// Play still worked. The real store lives in "Application Support" (a space), and
/// `fileExists(atPath: url.path())` got a percent-encoded path ("Application%20Support"),
/// so every clip was skipped and speakers were never separated.
@Suite("FileAudioStore")
struct FileAudioStoreTests {
    @Test func readsWholeAACClip() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "Application Support \(UUID().uuidString)/Audio")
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

        // Launch lists names only; a clip's length is read one file at a time.
        #expect(store.storedFileNames() == [name])
        let info = try #require(store.clipInfo(name))
        #expect(abs(info.duration - seconds) < 0.5)
        #expect(store.clipInfo("missing.aac") == nil)
    }
}
