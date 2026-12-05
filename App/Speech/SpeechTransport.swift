import Foundation

// MARK: - Tokens

enum SpeechService: String, Codable, Sendable {
    case elevenLabs
    case gemini
}

/// A short-lived credential for one speech session. It stays in memory and is never written
/// to disk or to the App Group.
struct SpeechToken: Sendable, Equatable {
    let value: String
    let expiresAt: Date?
}

/// Fetches a fresh token for each connection. Provider API keys live only on the server.
protocol SpeechTokenProvider: Sendable {
    func token(for service: SpeechService) async throws -> SpeechToken
}

/// For tests and local development. Its tokens are not valid at any real service.
struct MockSpeechTokenProvider: SpeechTokenProvider {
    var delay: Duration = .zero
    var error: (any Error & Sendable)?

    func token(for service: SpeechService) async throws -> SpeechToken {
        if delay > .zero { try await Task.sleep(for: delay) }
        if let error { throw error }
        return SpeechToken(value: "mock-\(service.rawValue)-token", expiresAt: nil)
    }
}

// MARK: - Sockets

/// The small part of a WebSocket the providers need, so tests can replay recorded sessions.
protocol SpeechSocket: Sendable {
    func send(_ text: String) async throws
    /// The next message as text. Throws when the socket closes or the task is cancelled.
    func receive() async throws -> String
    func close()
}

protocol SpeechSocketFactory: Sendable {
    func makeSocket(url: URL) -> any SpeechSocket
}

struct URLSessionSpeechSocketFactory: SpeechSocketFactory {
    func makeSocket(url: URL) -> any SpeechSocket {
        URLSessionSpeechSocket(url: url)
    }
}

final class URLSessionSpeechSocket: SpeechSocket, @unchecked Sendable {
    private let session: URLSession
    private let task: URLSessionWebSocketTask

    init(url: URL) {
        // Ephemeral, because the URL carries a token that must not reach any on-disk cache.
        let configuration = URLSessionConfiguration.ephemeral
        configuration.waitsForConnectivity = false
        session = URLSession(configuration: configuration)
        task = session.webSocketTask(with: url)
        task.resume()
    }

    func send(_ text: String) async throws {
        try await task.send(.string(text))
    }

    func receive() async throws -> String {
        let task = self.task
        // Gemini sends JSON in binary frames, so both frame types are decoded.
        let message: URLSessionWebSocketTask.Message
        do {
            message = try await withTaskCancellationHandler {
                try await task.receive()
            } onCancel: {
                task.cancel(with: .goingAway, reason: nil)
            }
        } catch {
            let code = (error as NSError).code
            if code != NSURLErrorCancelled {
                let reason = task.closeReason.map { String(decoding: $0, as: UTF8.self) } ?? ""
                SpeechDiagnostics.record("socket closed code=\(task.closeCode.rawValue) error=\(code) reason=\(reason)")
            }
            throw error
        }
        switch message {
        case .string(let text):
            return text
        case .data(let data):
            return String(decoding: data, as: UTF8.self)
        @unknown default:
            throw URLError(.cannotDecodeContentData)
        }
    }

    func close() {
        task.cancel(with: .normalClosure, reason: nil)
        session.finishTasksAndInvalidate()
    }
}

// MARK: - Audio framing

/// Regroups incoming PCM into fixed 100 ms frames and tracks how far the sent audio reaches.
struct PCMFramer {
    static let frameBytes = 3200

    private var pending = Data()
    private(set) var sentEnd: TimeInterval = 0

    mutating func append(_ chunk: PCMAudioChunk) -> [Data] {
        pending.append(chunk.data)
        var frames: [Data] = []
        while pending.count >= Self.frameBytes {
            frames.append(Data(pending.prefix(Self.frameBytes)))
            pending.removeFirst(Self.frameBytes)
        }
        let unsent = Double(pending.count) / Double(PCMAudioFormat.bytesPerSample) / PCMAudioFormat.sampleRate
        sentEnd = chunk.endTime - unsent
        return frames
    }

    /// The last partial frame, sent at the end of speech.
    mutating func flush() -> Data? {
        guard !pending.isEmpty else { return nil }
        let frame = pending
        sentEnd += Double(pending.count) / Double(PCMAudioFormat.bytesPerSample) / PCMAudioFormat.sampleRate
        pending = Data()
        return frame
    }
}

// MARK: - Shared stream state

/// State shared by a provider's sending and receiving tasks.
final class SpeechStreamProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var sentEnd: TimeInterval = 0
    private var audioEnded = false
    private var turnCompleted: Date?
    private var finalAfterEnd = false
    private var unfinalizedPartial = false
    private var lastMessage = Date()

    var audioEnd: TimeInterval { locked { sentEnd } }
    var hasEnded: Bool { locked { audioEnded } }
    var receivedFinalAfterEnd: Bool { locked { finalAfterEnd } }
    var hasUnfinalizedPartial: Bool { locked { unfinalizedPartial } }
    var turnCompletedAt: Date? { locked { turnCompleted } }
    var lastMessageAt: Date { locked { lastMessage } }

    func recordSent(through time: TimeInterval) { locked { sentEnd = max(sentEnd, time) } }
    func markAudioEnded() { locked { audioEnded = true } }
    func touch() { locked { lastMessage = Date() } }
    func recordPartial() { locked { unfinalizedPartial = true } }

    func recordFinal() {
        locked {
            unfinalizedPartial = false
            if audioEnded { finalAfterEnd = true }
        }
    }

    func recordTurnComplete() {
        locked {
            if audioEnded, turnCompleted == nil { turnCompleted = Date() }
        }
    }

    private func locked<Value>(_ body: () -> Value) -> Value {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

/// Turns any transport error into the provider's error, and keeps cancellation as cancellation.
func mapSpeechError(_ error: Error, to providerError: SpeechProviderError) -> Error {
    if error is CancellationError || Task.isCancelled { return CancellationError() }
    if error is SpeechProviderError { return error }
    return providerError
}

func parseSpeechJSON(_ text: String) -> [String: Any]? {
    guard let data = text.data(using: .utf8) else { return nil }
    return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
}

func encodeSpeechJSON(_ object: [String: Any]) throws -> String {
    let data = try JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])
    return String(decoding: data, as: UTF8.self)
}
