import Foundation

/// Every user-facing failure, with a plain-language message and a next step.
/// Services throw these; the UI shows them in a banner with a recovery action.
public enum OpenMicError: Error, Equatable, Sendable {
    case microphonePermissionDenied
    case speechPermissionDenied
    case microphoneUnavailable
    /// iOS refused to restart the mic because OpenMic was in the background
    /// (AVAudioSession `cannotStartRecording`). Not another app.
    case micBlockedInBackground
    case audioEngineFailed(String)
    case speechModelUnavailable(locale: String)
    case transcriptionFailed(String)
    case diarizationUnavailable
    /// Voice setup didn't pick up enough of the user's speech.
    case voiceNotHeard
    case intelligenceUnavailable(String)
    case intelligenceContextTooLong
    /// Apple Intelligence is turned off on this iPhone.
    case appleIntelligenceOff
    /// Apple Intelligence (or its model) is still downloading.
    case appleIntelligenceDownloading
    /// This iPhone can't run Apple Intelligence.
    case appleIntelligenceUnsupportedDevice
    /// The iPhone's language or region isn't supported by Apple Intelligence.
    case summaryLanguageUnsupported
    /// Apple's safety filter declined to summarize this conversation.
    case summaryBlocked
    /// A summary request took longer than OpenMic allows (long conversations). Retried later.
    case summaryTimedOut
    /// iOS limited Apple Intelligence for a moment (background limit, or another request running).
    case summaryBusy
    case storageFull
    case persistenceFailed(String)

    public enum Recovery: Sendable, Equatable { case openSettings, retry, freeUpSpace, none }

    public var recovery: Recovery {
        switch self {
        case .microphonePermissionDenied, .speechPermissionDenied: .openSettings
        case .storageFull: .freeUpSpace
        case .diarizationUnavailable, .intelligenceContextTooLong: .none
        case .voiceNotHeard: .none
        case .appleIntelligenceOff, .appleIntelligenceDownloading, .appleIntelligenceUnsupportedDevice,
             .summaryLanguageUnsupported, .summaryBlocked: .none
        default: .retry
        }
    }

    /// Whether the pipeline should retry automatically (vs. needing the user).
    public var isTransient: Bool {
        switch self {
        case .microphoneUnavailable, .micBlockedInBackground, .audioEngineFailed, .transcriptionFailed,
             .intelligenceUnavailable, .persistenceFailed, .speechModelUnavailable, .appleIntelligenceDownloading,
             .summaryTimedOut, .summaryBusy: true
        default: false
        }
    }
}

extension OpenMicError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .microphonePermissionDenied: "OpenMic can't use the microphone."
        case .speechPermissionDenied: "Speech recognition is turned off for OpenMic."
        case .microphoneUnavailable: "Another app is using the microphone."
        case .micBlockedInBackground: "iOS stopped the microphone while OpenMic was in the background."
        case .audioEngineFailed: "Listening stopped unexpectedly."
        case .speechModelUnavailable(let locale): "The speech model for \(locale) isn't downloaded yet."
        case .transcriptionFailed: "A conversation couldn't be transcribed."
        case .diarizationUnavailable: "Speaker labels aren't available for this conversation."
        case .voiceNotHeard: "OpenMic couldn't hear your voice clearly."
        case .intelligenceUnavailable: "Summaries are unavailable right now."
        case .intelligenceContextTooLong: "This conversation is too long to summarize in one pass."
        case .appleIntelligenceOff: "Summaries need Apple Intelligence, which is off."
        case .appleIntelligenceDownloading: "Apple Intelligence is still downloading."
        case .appleIntelligenceUnsupportedDevice: "This iPhone doesn't support Apple Intelligence."
        case .summaryLanguageUnsupported: "Apple Intelligence doesn't support this iPhone's language yet."
        case .summaryBlocked: "A conversation couldn't be summarized."
        case .summaryTimedOut: "A long conversation is waiting for a summary."
        case .summaryBusy: "Apple Intelligence is busy right now."
        case .storageFull: "Your iPhone is almost out of storage."
        case .persistenceFailed: "OpenMic couldn't save your data."
        }
    }

    public var recoverySuggestion: String? {
        switch self {
        case .appleIntelligenceOff:
            return "Turn it on in Settings › Apple Intelligence & Siri. OpenMic summarizes waiting conversations once it's on."
        case .appleIntelligenceDownloading:
            return "Keep your iPhone on Wi-Fi and charging. Summaries appear when the download finishes."
        case .appleIntelligenceUnsupportedDevice:
            return "Transcripts and Ask still work. Summaries need an iPhone 15 Pro or newer."
        case .summaryLanguageUnsupported:
            return "Set Settings › Apple Intelligence & Siri › Language to a supported language, such as English."
        case .micBlockedInBackground:
            return "Open OpenMic to resume now. It also keeps trying by itself."
        case .summaryBlocked:
            return "Apple's safety filter declined it. The transcript is saved and searchable."
        default:
            break
        }
        switch recovery {
        case .openSettings: return "Turn it on in Settings > OpenMic."
        case .retry: return "OpenMic will try again automatically."
        case .freeUpSpace: return "Free up space, then OpenMic will continue."
        case .none: return nil
        }
    }

    /// Detail for logs only (never shown, may contain system error text).
    public var debugDetail: String? {
        switch self {
        case .audioEngineFailed(let s), .transcriptionFailed(let s), .intelligenceUnavailable(let s),
             .persistenceFailed(let s): s
        default: nil
        }
    }
}
