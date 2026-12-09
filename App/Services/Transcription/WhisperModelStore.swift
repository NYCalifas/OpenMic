import Foundation
import Network
import Observation
import WhisperKit

import OpenMicCore

/// Downloads, finds and deletes the Whisper model (Settings › Transcripts).
/// - One-time download (about 632 MB) from Argmax's public WhisperKit model repo, Wi-Fi only.
/// - Stored in Application Support and kept out of iCloud backups (it can be downloaded again).
/// - Only the model comes down; audio and transcripts never go up.
@MainActor
@Observable
final class WhisperModelStore {
    enum State: Equatable {
        case notDownloaded
        case downloading(Double)
        case ready(bytes: Int64)
        case failed(String)
    }

    static let shared = WhisperModelStore()

    private(set) var state: State = .notDownloaded
    private let defaults: UserDefaults
    private let base: URL
    private var task: Task<Void, Never>?

    init(defaults: UserDefaults = .standard,
         base: URL = URL.applicationSupportDirectory.appending(path: "WhisperModels", directoryHint: .isDirectory)) {
        self.defaults = defaults
        self.base = base
        refresh()
    }

    var isReady: Bool { if case .ready = state { true } else { false } }

    /// Folder holding the model's CoreML files, when downloaded.
    nonisolated static func modelFolder(defaults: UserDefaults = .standard) -> URL? {
        guard let relative = defaults.string(forKey: SettingsKey.whisperModelFolder) else { return nil }
        let url = URL.applicationSupportDirectory.appending(path: relative, directoryHint: .isDirectory)
        return FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) ? url : nil
    }

    func refresh() {
        guard task == nil else { return }
        if let folder = Self.modelFolder(defaults: defaults) {
            state = .ready(bytes: Self.size(of: folder))
        } else {
            state = .notDownloaded
        }
    }

    /// Starts the download. Refuses on cellular or Low Data Mode so it can't use the user's plan.
    func download() {
        guard task == nil else { return }
        state = .downloading(0)
        task = Task { [weak self] in
            guard let self else { return }
            defer { self.task = nil }
            guard await Self.onUnmeteredNetwork() else {
                self.state = .failed("Connect to Wi-Fi to download (about \(WhisperModelInfo.approximateMegabytes) MB).")
                return
            }
            do {
                try FileManager.default.createDirectory(at: self.base, withIntermediateDirectories: true)
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                var base = self.base
                try? base.setResourceValues(values)
                let folder = try await WhisperKit.download(
                    variant: WhisperModelInfo.variant,
                    downloadBase: self.base,
                    from: WhisperModelInfo.repo,
                    progressCallback: { progress in
                        let fraction = progress.fractionCompleted
                        Task { @MainActor in
                            if case .downloading = self.state { self.state = .downloading(fraction) }
                        }
                    })
                let root = URL.applicationSupportDirectory.path(percentEncoded: false)
                let path = folder.path(percentEncoded: false)
                let relative = path.hasPrefix(root) ? String(path.dropFirst(root.count)) : path
                self.defaults.set(relative.trimmingCharacters(in: CharacterSet(charactersIn: "/")),
                                  forKey: SettingsKey.whisperModelFolder)
                self.state = .ready(bytes: Self.size(of: folder))
            } catch is CancellationError {
                self.state = .notDownloaded
            } catch {
                self.state = .failed("Download didn't finish. Try again on Wi-Fi.")
            }
        }
    }

    func cancel() {
        task?.cancel()
    }

    /// Frees the space. New conversations go back to Apple until it's downloaded again.
    func delete() {
        task?.cancel()
        try? FileManager.default.removeItem(at: base)
        defaults.removeObject(forKey: SettingsKey.whisperModelFolder)
        state = .notDownloaded
    }

    nonisolated private static func size(of folder: URL) -> Int64 {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .isRegularFileKey]
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in walker {
            let values = try? url.resourceValues(forKeys: Set(keys))
            if values?.isRegularFile == true { total += Int64(values?.totalFileAllocatedSize ?? 0) }
        }
        return total
    }

    /// Wi-Fi or Ethernet, and not Low Data Mode.
    nonisolated private static func onUnmeteredNetwork() async -> Bool {
        await withCheckedContinuation { continuation in
            let monitor = NWPathMonitor()
            let once = OnceFlag()
            monitor.pathUpdateHandler = { path in
                guard once.claim() else { return }
                monitor.cancel()
                continuation.resume(returning: path.status == .satisfied && !path.isExpensive && !path.isConstrained)
            }
            monitor.start(queue: DispatchQueue(label: "app.openmic.whisper.network"))
        }
    }
}

/// Resumes a continuation only once from a callback that may fire repeatedly.
private final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false
    func claim() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if claimed { return false }
        claimed = true
        return true
    }
}
