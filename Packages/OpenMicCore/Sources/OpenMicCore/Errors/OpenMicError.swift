import Foundation

/// Every user-facing failure, with a plain-language message and a next step.
/// Services throw these; the UI shows them in a banner with a recovery action.
public enum OpenMicError: Error, Equatable, Sendable {
    case microphonePermissionDenied
    case speechPermissionDenied
    case microphoneUnavailable
    case audioEngineFailed(String)
    case speechModelUnavailable(locale: String)
    case transcriptionFailed(String)
    case diarizationUnavailable
    /// Voice setup didn't pick up enough of the user's speech.
    case voiceNotHeard
    case intelligenceUnavailable(String)
    case intelligenceContextTooLong
    case storageFull
    case persistenceFailed(String)

    public enum Recovery: Sendable, Equatable { case openSettings, retry, freeUpSpace, none }

    public var recovery: Recovery {
        switch self {
        case .microphonePermissionDenied, .speechPermissionDenied: .openSettings
        case .storageFull: .freeUpSpace
        case .diarizationUnavailable, .intelligenceContextTooLong: .none
        case .voiceNotHeard: .none
        default: .retry
        }
    }

    /// Whether the pipeline should retry automatically (vs. needing the user).
    public var isTransient: Bool {
        switch self {
        case .microphoneUnavailable, .audioEngineFailed, .transcriptionFailed,
             .intelligenceUnavailable, .persistenceFailed, .speechModelUnavailable: true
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
        case .audioEngineFailed: "Listening stopped unexpectedly."
        case .speechModelUnavailable(let locale): "The speech model for \(locale) isn't downloaded yet."
        case .transcriptionFailed: "A conversation couldn't be transcribed."
        case .diarizationUnavailable: "Speaker labels aren't available for this conversation."
        case .voiceNotHeard: "OpenMic couldn't hear your voice clearly."
        case .intelligenceUnavailable: "Summaries are unavailable right now."
        case .intelligenceContextTooLong: "This conversation is too long to summarize in one pass."
        case .storageFull: "Your iPhone is almost out of storage."
        case .persistenceFailed: "OpenMic couldn't save your data."
        }
    }

    public var recoverySuggestion: String? {
        switch recovery {
        case .openSettings: "Turn it on in Settings > OpenMic."
        case .retry: "OpenMic will try again automatically."
        case .freeUpSpace: "Free up space, then OpenMic will continue."
        case .none: nil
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
