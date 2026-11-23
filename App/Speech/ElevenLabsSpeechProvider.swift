import Foundation

/// ElevenLabs Scribe v3 Live over WebSocket, using manual commit.
struct ElevenLabsSpeechProvider: SpeechProvider {
    let name = "ElevenLabs Scribe v3 Live"
    let tokens: any SpeechTokenProvider
    let sockets: any SpeechSocketFactory
    /// How long to wait for the final text after the commit before failing over.
    var finalTimeout: Duration = .seconds(3)

    static func url(token: String) -> URL? {
        guard var components = URLComponents(string: "wss://api.elevenlabs.io/v1/speech-to-text/realtime") else {
            return nil
        }
        components.queryItems = [
            URLQueryItem(name: "model_id", value: "scribe_v3_live"),
            URLQueryItem(name: "audio_format", value: "pcm_16000"),
            URLQueryItem(name: "language_code", value: "hye"),
            URLQueryItem(name: "commit_strategy", value: "manual"),
            URLQueryItem(name: "token", value: token)
        ]
        let query = components.percentEncodedQuery
        components.percentEncodedQuery = query?.replacingOccurrences(of: "+", with: "%2B")
        return components.url
    }

    static func audioMessage(_ audio: Data, commit: Bool) throws -> String {
        try encodeSpeechJSON([
            "message_type": "input_audio_chunk",
            "audio_base_64": audio.base64EncodedString(),
            "commit": commit,
            "sample_rate": 16_000
        ])
    }

    func stream(
        audio: AsyncStream<PCMAudioChunk>,
        configuration: SpeechConfiguration
    ) -> AsyncThrowingStream<SpeechEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await run(audio: audio, output: continuation)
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
        output: AsyncThrowingStream<SpeechEvent, Error>.Continuation
    ) async throws {
        let connectError = SpeechProviderError.connectionFailed(provider: name)
        let socket: any SpeechSocket
        do {
            let token = try await tokens.token(for: .elevenLabs)
            guard let url = Self.url(token: token.value) else { throw connectError }
            socket = sockets.makeSocket(url: url)
        } catch {
            throw mapSpeechError(error, to: connectError)
        }
        defer { socket.close() }

        do {
            try await waitForSessionStart(socket)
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
                // The sender returns once the final text has arrived. The receiver never returns.
                try await group.next()
                group.cancelAll()
            }
        } catch {
            throw mapSpeechError(error, to: streamError)
        }
    }

    private func waitForSessionStart(_ socket: any SpeechSocket) async throws {
        while true {
            let event = parseSpeechJSON(try await socket.receive()) ?? [:]
            let kind = event["message_type"] as? String ?? ""
            if kind == "session_started" { return }
            if kind.contains("error") { throw SpeechProviderError.connectionFailed(provider: name) }
        }
    }

    private func sendAudio(
        _ audio: AsyncStream<PCMAudioChunk>,
        socket: any SpeechSocket,
        progress: SpeechStreamProgress
    ) async throws {
        var framer = PCMFramer()
        var sentAudio = false
        for await chunk in audio {
            try Task.checkCancellation()
            for frame in framer.append(chunk) {
                try await socket.send(Self.audioMessage(frame, commit: false))
                sentAudio = true
            }
            progress.recordSent(through: framer.sentEnd)
        }
        try Task.checkCancellation()
        if let last = framer.flush() {
            try await socket.send(Self.audioMessage(last, commit: false))
            sentAudio = true
            progress.recordSent(through: framer.sentEnd)
        }
        guard sentAudio else { return }

        // Marked before sending, so a very fast reply still counts as the answer to this commit.
        progress.markAudioEnded()
        try await socket.send(Self.audioMessage(Data(), commit: true))

        let deadline = ContinuousClock.now.advanced(by: finalTimeout)
        while !progress.receivedFinalAfterEnd {
            guard ContinuousClock.now < deadline else {
                throw SpeechProviderError.streamFailed(provider: name)
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func receiveEvents(
        _ socket: any SpeechSocket,
        progress: SpeechStreamProgress,
        output: AsyncThrowingStream<SpeechEvent, Error>.Continuation
    ) async throws {
        while true {
            let event = parseSpeechJSON(try await socket.receive()) ?? [:]
            let kind = event["message_type"] as? String ?? ""
            progress.touch()
            if kind == "partial_transcript" {
                let text = (event["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    progress.recordPartial()
                    output.yield(.partial(text))
                }
            } else if kind == "committed_transcript" {
                let text = (event["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                // Yielded before it is recorded, so the stream cannot end ahead of this text.
                if !text.isEmpty { output.yield(.final(text, audioEnd: progress.audioEnd)) }
                progress.recordFinal()
            } else if kind.contains("error") {
                throw SpeechProviderError.streamFailed(provider: name)
            }
        }
    }
}
