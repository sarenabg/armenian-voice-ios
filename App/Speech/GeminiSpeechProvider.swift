import Foundation

/// Gemini 3.5 Transcribe Live over the Live API, using a client ephemeral token.
///
/// The ephemeral-token endpoint has not been tested against the real service. The model was
/// evaluated through Vertex with OAuth, which cannot ship in an app.
struct GeminiSpeechProvider: SpeechProvider {
    static let model = "gemini-3.5-transcribe-live"
    /// A Live API session is capped at 10 minutes.
    static let maxSessionSeconds: TimeInterval = 600

    let name = "Gemini 3.5 Transcribe Live"
    let tokens: any SpeechTokenProvider
    let sockets: any SpeechSocketFactory
    var settleDelay: Duration = .milliseconds(250)
    var idleTimeout: TimeInterval = 2.5
    var finishTimeout: TimeInterval = 8

    static func url(token: String) -> URL? {
        guard var components = URLComponents(
            string: "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContentConstrained"
        ) else { return nil }
        components.queryItems = [URLQueryItem(name: "access_token", value: token)]
        let query = components.percentEncodedQuery
        components.percentEncodedQuery = query?.replacingOccurrences(of: "+", with: "%2B")
        return components.url
    }

    static func setupMessage(languageCode: String) throws -> String {
        try encodeSpeechJSON([
            "setup": [
                "model": "models/\(model)",
                "generationConfig": ["responseModalities": ["TEXT"]],
                "inputAudioTranscription": [
                    "languageCodes": [languageCode],
                    "mode": "VERBATIM"
                ]
            ]
        ])
    }

    static func audioMessage(_ audio: Data) throws -> String {
        try encodeSpeechJSON([
            "realtimeInput": [
                "audio": [
                    "data": audio.base64EncodedString(),
                    "mimeType": "audio/pcm;rate=16000"
                ]
            ]
        ])
    }

    static func audioEndMessage() throws -> String {
        try encodeSpeechJSON(["realtimeInput": ["audioStreamEnd": true]])
    }

    func stream(
        audio: AsyncStream<PCMAudioChunk>,
        configuration: SpeechConfiguration
    ) -> AsyncThrowingStream<SpeechEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await run(audio: audio, configuration: configuration, output: continuation)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func run(
        audio: AsyncStream<PCMAudioChunk>,
        configuration: SpeechConfiguration,
        output: AsyncThrowingStream<SpeechEvent, Error>.Continuation
    ) async throws {
        let connectError = SpeechProviderError.connectionFailed(provider: name)
        let socket: any SpeechSocket
        do {
            let token = try await tokens.token(for: .gemini)
            guard let url = Self.url(token: token.value) else { throw connectError }
            socket = sockets.makeSocket(url: url)
        } catch {
            throw mapSpeechError(error, to: connectError)
        }
        defer { socket.close() }

        do {
            try await socket.send(Self.setupMessage(languageCode: configuration.languageCode))
            SpeechDiagnostics.mark("Gemini socket open, setup sent")
            let first = parseSpeechJSON(try await socket.receive()) ?? [:]
            SpeechDiagnostics.mark("Gemini setup answered")
            guard first["setupComplete"] != nil, first["error"] == nil else {
                let detail = (first["error"] as? [String: Any])?["message"] as? String ?? "no setupComplete"
                SpeechDiagnostics.record("Gemini setup rejected: \(detail)")
                throw connectError
            }
        } catch {
            throw mapSpeechError(error, to: connectError)
        }
        output.yield(.ready)

        let progress = SpeechStreamProgress()
        let streamError = SpeechProviderError.streamFailed(provider: name)
        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask { try await sendAudio(audio, socket: socket, progress: progress) }
                group.addTask { try await receiveEvents(socket, progress: progress, output: output) }
                // The sender returns once the turn has settled. The receiver never returns.
                try await group.next()
                group.cancelAll()
            }
        } catch {
            throw mapSpeechError(error, to: streamError)
        }
    }

    private func sendAudio(
        _ audio: AsyncStream<PCMAudioChunk>,
        socket: any SpeechSocket,
        progress: SpeechStreamProgress
    ) async throws {
        var framer = PCMFramer()
        for await chunk in audio {
            try Task.checkCancellation()
            for frame in framer.append(chunk) {
                try await socket.send(Self.audioMessage(frame))
            }
            progress.recordSent(through: framer.sentEnd)
        }
        try Task.checkCancellation()
        if let last = framer.flush() {
            try await socket.send(Self.audioMessage(last))
            progress.recordSent(through: framer.sentEnd)
        }

        progress.markAudioEnded()
        progress.touch()
        try await socket.send(Self.audioEndMessage())
        try await waitForTurnToSettle(progress)
    }

    private func waitForTurnToSettle(_ progress: SpeechStreamProgress) async throws {
        let started = Date()
        while true {
            let now = Date()
            if let completed = progress.turnCompletedAt,
               now.timeIntervalSince(completed) >= settleDelay.seconds {
                break
            }
            if now.timeIntervalSince(progress.lastMessageAt) >= idleTimeout
                || now.timeIntervalSince(started) >= finishTimeout {
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        // Preview text that never became final must surface as a failure, not vanish quietly.
        if progress.hasUnfinalizedPartial {
            throw SpeechProviderError.streamFailed(provider: name)
        }
    }

    private func receiveEvents(
        _ socket: any SpeechSocket,
        progress: SpeechStreamProgress,
        output: AsyncThrowingStream<SpeechEvent, Error>.Continuation
    ) async throws {
        while true {
            let message = parseSpeechJSON(try await socket.receive()) ?? [:]
            if message["error"] != nil {
                throw SpeechProviderError.streamFailed(provider: name)
            }
            progress.touch()
            let content = message["serverContent"] as? [String: Any] ?? [:]

            if let interim = Self.transcriptionText(content["interimInputTranscription"]) {
                progress.recordPartial()
                output.yield(.partial(interim))
            }
            if let final = Self.transcriptionText(content["inputTranscription"]) {
                output.yield(.final(final, audioEnd: progress.audioEnd))
                progress.recordFinal()
            }
            if content["turnComplete"] as? Bool == true || content["generationComplete"] as? Bool == true {
                progress.recordTurnComplete()
            }
        }
    }

    private static func transcriptionText(_ value: Any?) -> String? {
        guard let text = (value as? [String: Any])?["text"] as? String else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

private extension Duration {
    var seconds: TimeInterval {
        let parts = components
        return TimeInterval(parts.seconds) + TimeInterval(parts.attoseconds) / 1e18
    }
}
