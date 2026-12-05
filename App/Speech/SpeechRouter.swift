import Foundation

enum SpeechRouterEvent: Sendable, Equatable {
    case ready(provider: String)
    case transcript(committed: String, partial: String)
    case failedOver(from: String, to: String)
    /// The last provider returned text in the wrong alphabet, so it was not inserted.
    case rejectedFinal
    /// The final text only. A partial that never became final is not included.
    case finished(String)
}

/// Runs a primary provider and fails over to a fallback without losing speech.
///
/// Audio since the last final result is buffered. On failure, the fallback receives that
/// buffer first and then continues with live audio, and text already committed is kept.
struct SpeechRouter: Sendable {
    let primary: any SpeechProvider
    let fallback: (any SpeechProvider)?
    var connectTimeout: Duration = .seconds(3)
    /// Manual commit can make a whole dictation one utterance, so the buffer must cover the
    /// longest dictation. About 19 MB at this limit.
    var maxReplaySeconds: TimeInterval = GeminiSpeechProvider.maxSessionSeconds
    var finalFilter: @Sendable (String) -> FinalTranscriptDecision = FinalTranscriptFilter.process

    init(primary: any SpeechProvider, fallback: (any SpeechProvider)? = nil) {
        self.primary = primary
        self.fallback = fallback
    }

    func stream(
        audio: AsyncStream<PCMAudioChunk>,
        configuration: SpeechConfiguration = .easternArmenian
    ) -> AsyncThrowingStream<SpeechRouterEvent, Error> {
        AsyncThrowingStream { continuation in
            let providers: [any SpeechProvider] = [primary] + (fallback.map { [$0] } ?? [])
            let session = RouterSession(maxReplaySeconds: maxReplaySeconds)

            let pump = Task {
                for await chunk in audio { await session.ingest(chunk) }
                await session.endInput()
            }

            let worker = Task {
                var lastError: Error?
                for (index, provider) in providers.enumerated() {
                    do {
                        try await runAttempt(
                            provider,
                            canFailOver: index + 1 < providers.count,
                            session: session,
                            configuration: configuration,
                            output: continuation
                        )
                        continuation.yield(.finished(await session.committedText))
                        continuation.finish()
                        return
                    } catch is CancellationError {
                        continuation.finish(throwing: CancellationError())
                        return
                    } catch {
                        lastError = error
                        await session.detachProvider()
                        if index + 1 < providers.count {
                            continuation.yield(.failedOver(from: provider.name, to: providers[index + 1].name))
                        }
                    }
                }
                continuation.finish(throwing: lastError ?? CancellationError())
            }

            continuation.onTermination = { _ in
                worker.cancel()
                pump.cancel()
            }
        }
    }

    private func runAttempt(
        _ provider: any SpeechProvider,
        canFailOver: Bool,
        session: RouterSession,
        configuration: SpeechConfiguration,
        output: AsyncThrowingStream<SpeechRouterEvent, Error>.Continuation
    ) async throws {
        let providerAudio = await session.attachProvider()
        let events = provider.stream(audio: providerAudio, configuration: configuration)
        let gate = ConnectionGate()
        let finalFilter = self.finalFilter

        let consumer = Task<Void, Error> {
            for try await event in events {
                try Task.checkCancellation()
                switch event {
                case .ready:
                    await gate.markReady()
                    output.yield(.ready(provider: provider.name))
                case .partial(let text):
                    await gate.markReady()
                    let committed = await session.setPartial(text)
                    output.yield(.transcript(committed: committed, partial: text))
                case .final(let text, let audioEnd):
                    await gate.markReady()
                    switch finalFilter(text) {
                    case .accept(let cleaned):
                        let committed = await session.commit(cleaned, audioEnd: audioEnd)
                        output.yield(.transcript(committed: committed, partial: ""))
                    case .wrongAlphabet:
                        // The fallback gets this utterance's audio and may transcribe it correctly.
                        if canFailOver { throw SpeechProviderError.wrongAlphabet(provider: provider.name) }
                        let committed = await session.commit("", audioEnd: audioEnd)
                        output.yield(.rejectedFinal)
                        output.yield(.transcript(committed: committed, partial: ""))
                    }
                }
            }
        }

        let timeout = connectTimeout
        let watchdog = Task {
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled else { return }
            if await gate.expireIfNotReady() { consumer.cancel() }
        }
        defer { watchdog.cancel() }

        do {
            try await withTaskCancellationHandler {
                try await consumer.value
            } onCancel: {
                consumer.cancel()
            }
        } catch is CancellationError {
            if await gate.didTimeOut { throw SpeechProviderError.connectTimedOut(provider: provider.name) }
            throw CancellationError()
        }

        if await gate.didTimeOut { throw SpeechProviderError.connectTimedOut(provider: provider.name) }
        try Task.checkCancellation()
        if await !gate.isReady, await !session.inputEnded {
            throw SpeechProviderError.endedBeforeReady(provider: provider.name)
        }
        // Words the user saw in the preview must not vanish because the provider ended without
        // making them final. The fallback gets that audio again.
        if canFailOver, await session.hasUnfinalizedPartial {
            throw SpeechProviderError.streamFailed(provider: provider.name)
        }
    }
}

private actor ConnectionGate {
    private(set) var isReady = false
    private(set) var didTimeOut = false

    func markReady() { isReady = true }

    func expireIfNotReady() -> Bool {
        guard !isReady else { return false }
        didTimeOut = true
        return true
    }
}

/// Holds the replay buffer and the transcript across provider attempts.
private actor RouterSession {
    private let maxReplaySeconds: TimeInterval
    private var replay: [PCMAudioChunk] = []
    private var output: AsyncStream<PCMAudioChunk>.Continuation?
    private var committed = ""
    private var partial = ""
    private(set) var inputEnded = false

    init(maxReplaySeconds: TimeInterval) {
        self.maxReplaySeconds = maxReplaySeconds
    }

    func ingest(_ chunk: PCMAudioChunk) {
        replay.append(chunk)
        while let first = replay.first, chunk.endTime - first.startTime > maxReplaySeconds {
            replay.removeFirst()
        }
        output?.yield(chunk)
    }

    func endInput() {
        inputEnded = true
        output?.finish()
        output = nil
    }

    func attachProvider() -> AsyncStream<PCMAudioChunk> {
        output?.finish()
        let (stream, continuation) = AsyncStream.makeStream(of: PCMAudioChunk.self)
        replay.forEach { continuation.yield($0) }
        if inputEnded {
            continuation.finish()
            output = nil
        } else {
            output = continuation
        }
        return stream
    }

    func detachProvider() {
        output?.finish()
        output = nil
        partial = ""
    }

    var hasUnfinalizedPartial: Bool { !partial.isEmpty }

    func setPartial(_ text: String) -> String {
        partial = text
        return committed
    }

    func commit(_ text: String, audioEnd: TimeInterval) -> String {
        append(text)
        partial = ""
        // Speech after this utterance may already be buffered, so keep it for failover.
        replay = replay.compactMap { $0.trimmed(before: audioEnd) }
        return committed
    }

    var committedText: String { committed }

    private func append(_ text: String) {
        guard !text.isEmpty else { return }
        committed = committed.isEmpty ? text : committed + " " + text
    }
}
