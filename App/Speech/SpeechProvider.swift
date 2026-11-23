import Foundation

/// The audio format every provider receives: 16 kHz, mono, signed 16-bit little-endian PCM.
enum PCMAudioFormat {
    static let sampleRate = 16_000.0
    static let channelCount = 1
    static let bytesPerSample = 2
}

struct PCMAudioChunk: Sendable, Equatable {
    /// Position in this dictation's audio timeline, in seconds.
    let startTime: TimeInterval
    let data: Data

    var duration: TimeInterval {
        Double(data.count) / Double(PCMAudioFormat.bytesPerSample) / PCMAudioFormat.sampleRate
    }

    var endTime: TimeInterval { startTime + duration }

    /// The part of this chunk after `time`, or nil if none remains.
    func trimmed(before time: TimeInterval) -> PCMAudioChunk? {
        guard endTime > time else { return nil }
        guard startTime < time else { return self }
        let samples = Int(((time - startTime) * PCMAudioFormat.sampleRate).rounded())
        let bytes = samples * PCMAudioFormat.bytesPerSample
        guard bytes < data.count else { return nil }
        return PCMAudioChunk(
            startTime: startTime + Double(samples) / PCMAudioFormat.sampleRate,
            data: Data(data.dropFirst(bytes))
        )
    }
}

struct SpeechConfiguration: Sendable, Equatable {
    var languageCode: String

    /// Eastern Armenian.
    static let easternArmenian = SpeechConfiguration(languageCode: "hy-AM")
}

enum SpeechEvent: Sendable, Equatable {
    /// The provider is connected and accepting audio.
    case ready
    /// Current hypothesis for the utterance in progress. Replaces the previous partial.
    case partial(String)
    /// Stable text for a finished utterance. `audioEnd` is where that utterance ends in the
    /// audio timeline, so failover replays exactly the speech that is not yet committed.
    case final(String, audioEnd: TimeInterval)
}

enum SpeechProviderError: Error, Equatable {
    case connectionFailed(provider: String)
    case connectTimedOut(provider: String)
    case streamFailed(provider: String)
    case endedBeforeReady(provider: String)
    /// A final transcript came back mostly in Latin letters when Armenian was expected.
    case wrongAlphabet(provider: String)
}

/// A real-time speech-to-text backend.
///
/// Contract:
/// - Emit `.ready` once connected. The router fails over if it does not arrive in time.
/// - Read `audio` until it ends, then emit a `.final` for any remaining text and finish.
/// - Throw to report failure. Stop work promptly when the returned stream is terminated.
protocol SpeechProvider: Sendable {
    var name: String { get }

    func stream(
        audio: AsyncStream<PCMAudioChunk>,
        configuration: SpeechConfiguration
    ) -> AsyncThrowingStream<SpeechEvent, Error>
}
