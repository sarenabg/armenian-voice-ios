import XCTest

final class KeyboardLayoutTests: XCTestCase {
    private func layout() throws -> KeyboardLayoutFile {
        try KeyboardLayoutFile.load(from: Bundle(for: Self.self))
    }

    private func characters(on page: KeyboardPage) -> [KeyAction] {
        page.rows.flatMap { $0 }.map(\.action).filter {
            if case .character = $0 { return true }
            return false
        }
    }

    func testArmenianPageHasAll38LettersPlusYev() throws {
        let page = try XCTUnwrap(layout().pages["armenian"])
        let outputs = characters(on: page).compactMap { action -> String? in
            guard case .character(let output, _, _) = action else { return nil }
            return output
        }
        let alphabet = "աբգդեզէըթժիլխծկհձղճմյնշոչպջռսվտրցւփքօֆ".map(String.init)
        XCTAssertEqual(alphabet.count, 38)
        for letter in alphabet + ["և"] {
            XCTAssertEqual(outputs.filter { $0 == letter }.count, 1, "Expected exactly one \(letter)")
        }
    }

    func testYevStaysLowercaseInEveryShiftState() throws {
        let page = try XCTUnwrap(layout().pages["armenian"])
        // Swift's uppercased() would turn և into ԵՒ, so the layout must set all three forms.
        XCTAssertTrue(characters(on: page).contains(.character(output: "\u{0587}", shifted: "\u{0587}", caps: "\u{0587}")))
    }

    func testArmenianPunctuationIsReachable() throws {
        let file = try layout()
        let outputs = Set(file.pages.values.flatMap { characters(on: $0) }.compactMap { action -> String? in
            guard case .character(let output, _, _) = action else { return nil }
            return output
        })
        for mark in ["։", "՝", "՞", "՜", "՛", "«", "»"] {
            XCTAssertTrue(outputs.contains(mark), "Missing \(mark)")
        }
    }

    func testPageLinksResolve() throws {
        let file = try layout()
        for page in file.pages.values {
            for key in page.rows.flatMap({ $0 }) {
                if case .page(let target) = key.action, target != "@letters" {
                    XCTAssertNotNil(file.pages[target], "Broken link to \(target)")
                }
            }
        }
    }
}

final class LiveTextWriterTests: XCTestCase {
    private final class FakeField: LiveTextTarget {
        var text: String
        init(_ text: String = "") { self.text = text }
        var contextBeforeCursor: String? { text.isEmpty ? nil : text }
        func insert(_ value: String) { text += value }
        func deleteBackward() { if !text.isEmpty { text.removeLast() } }
    }

    func testRevisedPartialsReplaceOnlyChangedText() {
        let field = FakeField("Նա ասաց՝")
        let writer = LiveTextWriter()
        writer.begin(contextBefore: field.text)
        writer.update(to: "Բարև ձեր", target: field)
        writer.update(to: "Բարև ձեզ", target: field)
        writer.finish(with: "Բարև ձեզ։", target: field)
        XCTAssertEqual(field.text, "Նա ասաց՝ Բարև ձեզ։ ")
    }

    func testVeryShortContextNeverDeletesText() {
        final class ShortContextField: LiveTextTarget {
            var text = "Իմ բառերը "
            var visible = 100
            var contextBeforeCursor: String? { String(text.suffix(visible)) }
            func insert(_ value: String) { text += value }
            func deleteBackward() { if !text.isEmpty { text.removeLast() } }
        }
        let field = ShortContextField()
        let writer = LiveTextWriter()
        writer.begin(contextBefore: field.text)
        writer.finish(with: "Բարև ձեզ։", target: field)
        let written = field.text

        // Only the trailing space is visible, which could be any space in the user's text.
        field.visible = 1
        XCTAssertFalse(writer.replaceFinished(with: "Ողջույն։", target: field))
        writer.discard(target: field)
        XCTAssertEqual(field.text, written)
    }

    func testUserEditDuringDictationIsNeverDeleted() {
        let field = FakeField()
        let writer = LiveTextWriter()
        writer.begin(contextBefore: nil)
        writer.update(to: "Բարև", target: field)
        field.text += " իմ բառը"
        writer.update(to: "Բարև ձեր", target: field)
        writer.update(to: "Բարև ձեզ", target: field)
        writer.finish(with: "Բարև ձեզ։", target: field)
        XCTAssertTrue(field.text.contains("իմ բառը"))
    }

    func testCancelRemovesOnlyDictatedText() {
        let field = FakeField("Նա ասաց՝")
        let writer = LiveTextWriter()
        writer.begin(contextBefore: field.text)
        writer.update(to: "Բարև ձեզ", target: field)
        writer.discard(target: field)
        XCTAssertEqual(field.text, "Նա ասաց՝")
    }

    func testCancelKeepsTextAfterUserEdit() {
        let field = FakeField()
        let writer = LiveTextWriter()
        writer.begin(contextBefore: nil)
        writer.update(to: "Բարև", target: field)
        field.text += " իմ բառը"
        writer.discard(target: field)
        XCTAssertEqual(field.text, "Բարև իմ բառը")
    }
}

final class SpeechRouterTests: XCTestCase {
    private func audio(seconds: Double) -> AsyncStream<PCMAudioChunk> {
        AsyncStream { continuation in
            let frame = Data(count: 3200)
            var position = 0.0
            while position < seconds {
                let chunk = PCMAudioChunk(startTime: position, data: frame)
                continuation.yield(chunk)
                position = chunk.endTime
            }
            continuation.finish()
        }
    }

    private func run(_ router: SpeechRouter, seconds: Double = 8) async throws -> [SpeechRouterEvent] {
        var events: [SpeechRouterEvent] = []
        for try await event in router.stream(audio: audio(seconds: seconds)) { events.append(event) }
        return events
    }

    private func mock(_ name: String, _ behavior: MockSpeechProvider.Behavior = .normal) -> MockSpeechProvider {
        MockSpeechProvider(name: name, connectDelay: .milliseconds(5), behavior: behavior)
    }

    func testPrimaryStreamsFullScript() async throws {
        let events = try await run(SpeechRouter(primary: mock("A"), fallback: mock("B")))
        XCTAssertEqual(events.last, .finished(MockSpeechProvider.easternArmenianScript))
        XCTAssertFalse(events.contains { if case .failedOver = $0 { return true } else { return false } })
    }

    func testMidStreamFailureKeepsTextAndDoesNotDuplicate() async throws {
        let events = try await run(SpeechRouter(primary: mock("A", .failsAfterWords(5)), fallback: mock("B")))
        XCTAssertTrue(events.contains(.failedOver(from: "A", to: "B")))
        XCTAssertEqual(events.last, .finished(MockSpeechProvider.easternArmenianScript))
    }

    func testConnectFailureFailsOver() async throws {
        let events = try await run(SpeechRouter(primary: mock("A", .failsOnConnect), fallback: mock("B")))
        XCTAssertTrue(events.contains(.ready(provider: "B")))
        XCTAssertEqual(events.last, .finished(MockSpeechProvider.easternArmenianScript))
    }

    func testHungConnectionTimesOutAndFailsOver() async throws {
        var router = SpeechRouter(primary: mock("A", .hangsOnConnect), fallback: mock("B"))
        router.connectTimeout = .milliseconds(100)
        let events = try await run(router)
        XCTAssertTrue(events.contains(.failedOver(from: "A", to: "B")))
        XCTAssertEqual(events.last, .finished(MockSpeechProvider.easternArmenianScript))
    }

    func testBothProvidersFailingThrows() async {
        let router = SpeechRouter(primary: mock("A", .failsOnConnect), fallback: mock("B", .failsOnConnect))
        do {
            _ = try await run(router)
            XCTFail("Expected failure")
        } catch {
            XCTAssertEqual(error as? SpeechProviderError, .connectionFailed(provider: "B"))
        }
    }
}

// MARK: - Recorded provider sessions

/// Replays a recorded server session. Messages are released at the point in the client's
/// sending where the real server produced them.
private final class ScriptedSocket: SpeechSocket, @unchecked Sendable {
    enum Trigger: Equatable {
        case onOpen
        case afterAudioMessages(Int)
        case onEndOfAudio
    }

    enum Inbound {
        case message(String)
        case disconnect
    }

    private let lock = NSLock()
    private let inbound: AsyncStream<Inbound>
    private let continuation: AsyncStream<Inbound>.Continuation
    private var pending: [(trigger: Trigger, item: Inbound)]
    private var audioCount = 0
    private var outbound: [String] = []

    init(_ script: [(Trigger, Inbound)]) {
        (inbound, continuation) = AsyncStream.makeStream(of: Inbound.self)
        pending = script.map { (trigger: $0.0, item: $0.1) }
        release { $0 == .onOpen }
    }

    var sent: [String] {
        lock.lock()
        defer { lock.unlock() }
        return outbound
    }

    func send(_ text: String) async throws {
        lock.lock()
        outbound.append(text)
        let isEnd = text.contains("\"commit\":true") || text.contains("audioStreamEnd")
        let isAudio = !isEnd && (text.contains("input_audio_chunk") || text.contains("realtimeInput"))
        if isAudio { audioCount += 1 }
        let count = audioCount
        lock.unlock()

        release { trigger in
            switch trigger {
            case .onOpen: return false
            case .afterAudioMessages(let limit): return count >= limit
            case .onEndOfAudio: return isEnd
            }
        }
    }

    func receive() async throws -> String {
        var iterator = inbound.makeAsyncIterator()
        guard let item = await iterator.next() else {
            if Task.isCancelled { throw CancellationError() }
            throw URLError(.networkConnectionLost)
        }
        switch item {
        case .message(let text): return text
        case .disconnect: throw URLError(.networkConnectionLost)
        }
    }

    func close() { continuation.finish() }

    private func release(where matches: (Trigger) -> Bool) {
        lock.lock()
        var ready: [Inbound] = []
        while let first = pending.first, matches(first.trigger) {
            ready.append(first.item)
            pending.removeFirst()
        }
        lock.unlock()
        ready.forEach { continuation.yield($0) }
    }
}

private final class ScriptedSockets: SpeechSocketFactory, @unchecked Sendable {
    private let lock = NSLock()
    private let socket: ScriptedSocket
    private var urls: [URL] = []

    init(_ socket: ScriptedSocket) { self.socket = socket }

    var openedURLs: [URL] {
        lock.lock()
        defer { lock.unlock() }
        return urls
    }

    func makeSocket(url: URL) -> any SpeechSocket {
        lock.lock()
        urls.append(url)
        lock.unlock()
        return socket
    }
}

private func pcm(seconds: Double) -> AsyncStream<PCMAudioChunk> {
    AsyncStream { continuation in
        var position = 0.0
        while position < seconds - 0.0001 {
            let chunk = PCMAudioChunk(startTime: position, data: Data(count: 1600))
            continuation.yield(chunk)
            position = chunk.endTime
        }
        continuation.finish()
    }
}

private func collect(_ stream: AsyncThrowingStream<SpeechRouterEvent, Error>) async throws -> [SpeechRouterEvent] {
    var events: [SpeechRouterEvent] = []
    for try await event in stream { events.append(event) }
    return events
}

private func json(_ text: String) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:]
}

private enum Recorded {
    static let started = #"{"message_type":"session_started","session_id":"recorded"}"#
    static func elevenPartial(_ text: String) -> String { #"{"message_type":"partial_transcript","text":"\#(text)"}"# }
    static func elevenFinal(_ text: String) -> String { #"{"message_type":"committed_transcript","text":"\#(text)"}"# }
    static let elevenError = #"{"message_type":"scribe_error","error":"recorded failure"}"#

    static let setupComplete = #"{"setupComplete":{}}"#
    static func geminiInterim(_ text: String) -> String { #"{"serverContent":{"interimInputTranscription":{"text":"\#(text)"}}}"# }
    static func geminiFinal(_ text: String) -> String { #"{"serverContent":{"inputTranscription":{"text":"\#(text)"}}}"# }
    static let geminiDone = #"{"serverContent":{"turnComplete":true}}"#
}

final class ElevenLabsProviderTests: XCTestCase {
    private func provider(_ socket: ScriptedSocket, tokens: any SpeechTokenProvider = MockSpeechTokenProvider()) -> (ElevenLabsSpeechProvider, ScriptedSockets) {
        let sockets = ScriptedSockets(socket)
        var provider = ElevenLabsSpeechProvider(tokens: tokens, sockets: sockets)
        provider.finalTimeout = .milliseconds(200)
        return (provider, sockets)
    }

    func testErrorWithoutErrorInItsNameFailsAtConnect() async {
        let socket = ScriptedSocket([(.onOpen, .message(#"{"message_type":"rate_limited","error":"recorded"}"#))])
        let (sut, _) = provider(socket)
        do {
            _ = try await events(sut)
            XCTFail("Expected a connection failure")
        } catch {
            XCTAssertTrue(error is SpeechProviderError)
        }
    }

    func testErrorWithoutErrorInItsNameFailsMidStream() async {
        let socket = ScriptedSocket([
            (.onOpen, .message(Recorded.started)),
            (.afterAudioMessages(1), .message(#"{"message_type":"quota_exceeded","error":"recorded"}"#))
        ])
        let (sut, _) = provider(socket)
        do {
            _ = try await events(sut)
            XCTFail("Expected a stream failure")
        } catch {
            XCTAssertTrue(error is SpeechProviderError)
        }
    }

    func testStoppingWithoutSpeechIsNotAFailure() async throws {
        let socket = ScriptedSocket([
            (.onOpen, .message(Recorded.started)),
            (.onEndOfAudio, .message(#"{"message_type":"commit_throttled","error":"recorded"}"#))
        ])
        let (sut, _) = provider(socket)
        let received = try await events(sut)
        XCTAssertFalse(received.contains { if case .final = $0 { return true } else { return false } })
    }

    func testThrottledCommitAfterSpeechFailsOver() async {
        let socket = ScriptedSocket([
            (.onOpen, .message(Recorded.started)),
            (.afterAudioMessages(1), .message(Recorded.elevenPartial("Բարև"))),
            (.onEndOfAudio, .message(#"{"message_type":"commit_throttled","error":"recorded"}"#))
        ])
        let (sut, _) = provider(socket)
        do {
            _ = try await events(sut)
            XCTFail("Words in the preview must not end silently")
        } catch {
            XCTAssertTrue(error is SpeechProviderError)
        }
    }

    private func events(_ provider: ElevenLabsSpeechProvider, seconds: Double = 0.5) async throws -> [SpeechEvent] {
        var events: [SpeechEvent] = []
        for try await event in provider.stream(audio: pcm(seconds: seconds), configuration: .easternArmenian) {
            events.append(event)
        }
        return events
    }

    func testURLUsesSingleUseTokenAndExactParameters() throws {
        let url = try XCTUnwrap(ElevenLabsSpeechProvider.url(token: "single+use"))
        let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQueryItems)
        let query = Dictionary(items.map { ($0.name, $0.value ?? "") }) { first, _ in first }
        XCTAssertEqual(url.host, "api.elevenlabs.io")
        XCTAssertEqual(query["model_id"], "scribe_v3_live")
        XCTAssertEqual(query["audio_format"], "pcm_16000")
        XCTAssertEqual(query["language_code"], "hye")
        XCTAssertFalse(items.contains { $0.name == "secondary_languages" || $0.name == "multilang_mode" })
        XCTAssertEqual(query["commit_strategy"], "manual")
        XCTAssertEqual(query["token"], "single%2Buse")
        XCTAssertFalse(url.absoluteString.contains("xi-api-key"))
    }

    func testRecordedSessionSends100msFramesThenCommit() async throws {
        let socket = ScriptedSocket([
            (.onOpen, .message(Recorded.started)),
            (.afterAudioMessages(2), .message(Recorded.elevenPartial("Բարև"))),
            (.onEndOfAudio, .message(Recorded.elevenFinal("Բարև ձեզ։")))
        ])
        let (provider, _) = provider(socket)
        let received = try await events(provider)

        XCTAssertEqual(received.first, .ready)
        XCTAssertTrue(received.contains(.partial("Բարև")))
        guard case .final(let text, let audioEnd)? = received.last else {
            return XCTFail("Expected a final result")
        }
        XCTAssertEqual(text, "Բարև ձեզ։")
        XCTAssertEqual(audioEnd, 0.5, accuracy: 0.0001)

        let messages = socket.sent.map(json)
        XCTAssertEqual(messages.count, 6)
        for message in messages.dropLast() {
            XCTAssertEqual(message["message_type"] as? String, "input_audio_chunk")
            XCTAssertEqual(message["commit"] as? Bool, false)
            XCTAssertEqual(message["sample_rate"] as? Int, 16_000)
            XCTAssertEqual(Data(base64Encoded: message["audio_base_64"] as? String ?? "")?.count, 3200)
        }
        XCTAssertEqual(messages.last?["commit"] as? Bool, true)
        XCTAssertEqual(messages.last?["audio_base_64"] as? String, "")
    }

    func testErrorBeforeSessionStartIsConnectionFailure() async {
        let socket = ScriptedSocket([(.onOpen, .message(Recorded.elevenError))])
        let (provider, _) = provider(socket)
        do {
            _ = try await events(provider)
            XCTFail("Expected failure")
        } catch {
            XCTAssertEqual(error as? SpeechProviderError, .connectionFailed(provider: provider.name))
        }
    }

    func testTokenFailureIsConnectionFailureAndOpensNoSocket() async {
        let socket = ScriptedSocket([])
        let (provider, sockets) = provider(socket, tokens: MockSpeechTokenProvider(error: URLError(.notConnectedToInternet)))
        do {
            _ = try await events(provider)
            XCTFail("Expected failure")
        } catch {
            XCTAssertEqual(error as? SpeechProviderError, .connectionFailed(provider: provider.name))
        }
        XCTAssertTrue(sockets.openedURLs.isEmpty)
    }

    func testMidStreamErrorIsStreamFailure() async {
        let socket = ScriptedSocket([
            (.onOpen, .message(Recorded.started)),
            (.afterAudioMessages(1), .message(Recorded.elevenError))
        ])
        let (provider, _) = provider(socket)
        do {
            _ = try await events(provider)
            XCTFail("Expected failure")
        } catch {
            XCTAssertEqual(error as? SpeechProviderError, .streamFailed(provider: provider.name))
        }
    }

    func testMissingFinalAfterCommitIsStreamFailure() async {
        let socket = ScriptedSocket([(.onOpen, .message(Recorded.started))])
        let (provider, _) = provider(socket)
        do {
            _ = try await events(provider)
            XCTFail("Expected failure")
        } catch {
            XCTAssertEqual(error as? SpeechProviderError, .streamFailed(provider: provider.name))
        }
    }
}

final class GeminiProviderTests: XCTestCase {
    private func provider(_ socket: ScriptedSocket) -> GeminiSpeechProvider {
        var provider = GeminiSpeechProvider(tokens: MockSpeechTokenProvider(), sockets: ScriptedSockets(socket))
        provider.settleDelay = .milliseconds(20)
        provider.idleTimeout = 0.2
        provider.finishTimeout = 0.5
        return provider
    }

    private func events(_ provider: GeminiSpeechProvider) async throws -> [SpeechEvent] {
        var events: [SpeechEvent] = []
        for try await event in provider.stream(audio: pcm(seconds: 0.5), configuration: .easternArmenian) {
            events.append(event)
        }
        return events
    }

    func testSetupRequestsVerbatimArmenianText() throws {
        let setup = try XCTUnwrap(json(GeminiSpeechProvider.setupMessage(languageCode: "hy-AM"))["setup"] as? [String: Any])
        XCTAssertEqual(setup["model"] as? String, "models/gemini-3.5-transcribe-live")
        XCTAssertEqual((setup["generationConfig"] as? [String: Any])?["responseModalities"] as? [String], ["TEXT"])
        let transcription = try XCTUnwrap(setup["inputAudioTranscription"] as? [String: Any])
        XCTAssertEqual(transcription["languageCodes"] as? [String], ["hy-AM"])
        XCTAssertEqual(transcription["mode"] as? String, "VERBATIM")
    }

    func testRecordedSessionAppendsFinals() async throws {
        let socket = ScriptedSocket([
            (.onOpen, .message(Recorded.setupComplete)),
            (.afterAudioMessages(2), .message(Recorded.geminiInterim("Բարև"))),
            (.afterAudioMessages(3), .message(Recorded.geminiFinal("Բարև ձեզ։"))),
            (.onEndOfAudio, .message(Recorded.geminiFinal("Ինչպե՞ս եք։"))),
            (.onEndOfAudio, .message(Recorded.geminiDone))
        ])
        let received = try await events(provider(socket))

        XCTAssertEqual(received.first, .ready)
        XCTAssertTrue(received.contains(.partial("Բարև")))
        let finals = received.compactMap { event -> String? in
            if case .final(let text, _) = event { return text }
            return nil
        }
        XCTAssertEqual(finals, ["Բարև ձեզ։", "Ինչպե՞ս եք։"])

        let messages = socket.sent.map(json)
        XCTAssertNotNil(messages.first?["setup"])
        let audio = (messages[1]["realtimeInput"] as? [String: Any])?["audio"] as? [String: Any]
        XCTAssertEqual(audio?["mimeType"] as? String, "audio/pcm;rate=16000")
        XCTAssertEqual((messages.last?["realtimeInput"] as? [String: Any])?["audioStreamEnd"] as? Bool, true)
    }

    func testPreviewThatNeverBecomesFinalIsReportedAsFailure() async {
        let socket = ScriptedSocket([
            (.onOpen, .message(Recorded.setupComplete)),
            (.afterAudioMessages(1), .message(Recorded.geminiInterim("Բարև"))),
            (.onEndOfAudio, .message(Recorded.geminiDone))
        ])
        let provider = provider(socket)
        do {
            _ = try await events(provider)
            XCTFail("Expected failure")
        } catch {
            XCTAssertEqual(error as? SpeechProviderError, .streamFailed(provider: provider.name))
        }
    }
}

final class ProviderFailoverTests: XCTestCase {
    private func router(eleven: ScriptedSocket, gemini: ScriptedSocket) -> SpeechRouter {
        var primary = ElevenLabsSpeechProvider(tokens: MockSpeechTokenProvider(), sockets: ScriptedSockets(eleven))
        primary.finalTimeout = .milliseconds(200)
        var fallback = GeminiSpeechProvider(tokens: MockSpeechTokenProvider(), sockets: ScriptedSockets(gemini))
        fallback.settleDelay = .milliseconds(20)
        fallback.idleTimeout = 0.2
        fallback.finishTimeout = 0.5
        var router = SpeechRouter(primary: primary, fallback: fallback)
        router.connectTimeout = .milliseconds(300)
        return router
    }

    private func geminiSocket(_ text: String) -> ScriptedSocket {
        ScriptedSocket([
            (.onOpen, .message(Recorded.setupComplete)),
            (.onEndOfAudio, .message(Recorded.geminiFinal(text))),
            (.onEndOfAudio, .message(Recorded.geminiDone))
        ])
    }

    private func audioBytes(sentTo socket: ScriptedSocket) -> Int {
        socket.sent.map(json).compactMap { message -> Int? in
            guard let audio = (message["realtimeInput"] as? [String: Any])?["audio"] as? [String: Any],
                  let data = audio["data"] as? String else { return nil }
            return Data(base64Encoded: data)?.count
        }.reduce(0, +)
    }

    func testMidStreamErrorReplaysWholeUtteranceWithoutPreviewText() async throws {
        let eleven = ScriptedSocket([
            (.onOpen, .message(Recorded.started)),
            (.afterAudioMessages(1), .message(Recorded.elevenPartial("Բարև"))),
            (.afterAudioMessages(3), .message(Recorded.elevenError))
        ])
        let gemini = geminiSocket("Բարև ձեզ։")
        let events = try await collect(router(eleven: eleven, gemini: gemini).stream(audio: pcm(seconds: 1)))

        XCTAssertTrue(events.contains(.failedOver(from: "ElevenLabs Scribe v3 Live", to: "Gemini 3.5 Transcribe Live")))
        XCTAssertEqual(events.last, .finished("Բարև ձեզ։"))
        XCTAssertEqual(audioBytes(sentTo: gemini), 32_000, "Gemini must receive the full second of audio")
    }

    func testHungSessionStartFailsOverWithinConnectBudget() async throws {
        let eleven = ScriptedSocket([])
        let gemini = geminiSocket("Բարև ձեզ։")
        let events = try await collect(router(eleven: eleven, gemini: gemini).stream(audio: pcm(seconds: 0.5)))
        XCTAssertTrue(events.contains(.ready(provider: "Gemini 3.5 Transcribe Live")))
        XCTAssertEqual(events.last, .finished("Բարև ձեզ։"))
    }

    func testDroppedConnectionAfterCommitFailsOverWithoutDuplicates() async throws {
        let eleven = ScriptedSocket([
            (.onOpen, .message(Recorded.started)),
            (.onEndOfAudio, .disconnect)
        ])
        let gemini = geminiSocket("Բարև ձեզ։")
        let events = try await collect(router(eleven: eleven, gemini: gemini).stream(audio: pcm(seconds: 0.5)))
        XCTAssertEqual(events.last, .finished("Բարև ձեզ։"))
    }

    func testPrimaryWrongAlphabetIsRetriedOnFallback() async throws {
        let eleven = ScriptedSocket([
            (.onOpen, .message(Recorded.started)),
            (.onEndOfAudio, .message(Recorded.elevenFinal("Barev dzez inchpes es")))
        ])
        let gemini = geminiSocket("Բարև ձեզ, ինչպե՞ս ես։")
        let events = try await collect(router(eleven: eleven, gemini: gemini).stream(audio: pcm(seconds: 0.5)))
        XCTAssertEqual(events.last, .finished("Բարև ձեզ, ինչպե՞ս ես։"))
        XCTAssertFalse(events.contains(.rejectedFinal))
    }

    func testPrimaryRussianIsRetriedInArmenianOnFallback() async throws {
        let eleven = ScriptedSocket([
            (.onOpen, .message(Recorded.started)),
            (.onEndOfAudio, .message(Recorded.elevenFinal("Хорошо, хорошо, ты говоришь.")))
        ])
        let gemini = geminiSocket("Լավ, լավ, ասում ես։")
        let events = try await collect(router(eleven: eleven, gemini: gemini).stream(audio: pcm(seconds: 0.5)))
        XCTAssertEqual(events.last, .finished("Լավ, լավ, ասում ես։"))
        XCTAssertFalse(events.contains(.rejectedFinal))
    }

    func testFallbackWrongAlphabetIsNotInserted() async throws {
        let eleven = ScriptedSocket([(.onOpen, .message(Recorded.elevenError))])
        let gemini = geminiSocket("Barev dzez inchpes es")
        let events = try await collect(router(eleven: eleven, gemini: gemini).stream(audio: pcm(seconds: 0.5)))
        XCTAssertTrue(events.contains(.rejectedFinal))
        XCTAssertEqual(events.last, .finished(""))
    }

    func testNumbersAreConvertedInFinalsButNotInPartials() async throws {
        let eleven = ScriptedSocket([
            (.onOpen, .message(Recorded.started)),
            (.afterAudioMessages(1), .message(Recorded.elevenPartial("Ունեմ քսանհինգ"))),
            (.onEndOfAudio, .message(Recorded.elevenFinal("Ունեմ քսանհինգ դրամ։")))
        ])
        let events = try await collect(router(eleven: eleven, gemini: geminiSocket("")).stream(audio: pcm(seconds: 0.5)))
        XCTAssertTrue(events.contains(.transcript(committed: "", partial: "Ունեմ քսանհինգ")))
        XCTAssertEqual(events.last, .finished("Ունեմ 25 դրամ։"))
    }

    func testUnfinishedPartialIsNeverReturnedAsFinalText() async throws {
        let primary = PartialOnlyProvider()
        let events = try await collect(SpeechRouter(primary: primary).stream(audio: pcm(seconds: 0.2)))
        XCTAssertEqual(events.last, .finished("Բարև ձեզ։"))
    }
}

private struct PartialOnlyProvider: SpeechProvider {
    let name = "Partial"

    func stream(audio: AsyncStream<PCMAudioChunk>, configuration: SpeechConfiguration) -> AsyncThrowingStream<SpeechEvent, Error> {
        AsyncThrowingStream { continuation in
            continuation.yield(.ready)
            continuation.yield(.final("Բարև ձեզ։", audioEnd: 0.1))
            continuation.yield(.partial("չհաստատված բառ"))
            continuation.finish()
        }
    }
}

final class FinalTranscriptFilterTests: XCTestCase {
    private func numbers(_ text: String) -> String { ArmenianNumberNormalizer.normalize(text) }

    func testCommonCardinals() {
        let cases = [
            ("Ունեմ երկու քույր", "Ունեմ 2 քույր"),
            ("տասը", "10"),
            ("տասնհինգ օր", "15 օր"),
            ("տասն հինգ օր", "15 օր"),
            ("քսան", "20"),
            ("քսանհինգ տարի", "25 տարի"),
            ("քսան հինգ տարի", "25 տարի"),
            ("իննսունինը", "99"),
            ("հարյուր դրամ", "100 դրամ"),
            ("հարյուր մեկ", "101"),
            ("երկու հարյուր հիսուն", "250"),
            ("հազար", "1000"),
            ("երկու հազար քսանվեց", "2026"),
            ("հազար ինը հարյուր իննսուն հինգ", "1995"),
            ("հինգ հազար երեք հարյուր", "5300"),
            ("մեկ միլիոն երկու հարյուր հազար", "1200000"),
            ("երեք միլիարդ", "3000000000"),
            ("զրո", "0")
        ]
        for (input, expected) in cases {
            XCTAssertEqual(numbers(input), expected, input)
        }
    }

    func testAmbiguousWordsStayWords() {
        for text in [
            "մեկ անգամ",
            "Ինձ համար մեկ է",
            "մեկ-մեկ գալիս է",
            "երկու երեք օր",
            "երկուսը եկան",
            "երեքից հետո",
            "հարյուրավոր մարդիկ",
            "երկու՞"
        ] {
            XCTAssertEqual(numbers(text), text)
        }
    }

    func testPunctuationAndCapitalsArePreserved() {
        XCTAssertEqual(numbers("Երկու հազար դրամ, երեք օր։"), "2000 դրամ, 3 օր։")
        XCTAssertEqual(numbers("Գինը՝ հինգ հազար։"), "Գինը՝ 5000։")
    }

    func testNumbersSeparatedByCommaAreNotMerged() {
        XCTAssertEqual(numbers("հինգ, վեց"), "5, 6")
    }

    func testLatinTranscriptIsRejected() {
        XCTAssertEqual(FinalTranscriptFilter.process("Barev dzez, vonc es"), .wrongAlphabet)
        XCTAssertEqual(FinalTranscriptFilter.process("Yes uzum em gnal tun"), .wrongAlphabet)
    }

    func testEnglishInsideArmenianPasses() {
        for text in [
            "Ես օգտագործում եմ Google Maps հավելվածը։",
            "Իմ iPhone-ը նոր է։",
            "Google Maps հիմա",
            "OK",
            "iPhone"
        ] {
            XCTAssertEqual(FinalTranscriptFilter.process(text), .accept(text))
        }
    }

    func testFilterAppliesNumbersToAcceptedText() {
        XCTAssertEqual(FinalTranscriptFilter.process(" Ունեմ երեք գիրք։ "), .accept("Ունեմ 3 գիրք։"))
    }

    func testRussianAndEnglishSentencesAreRejected() {
        for text in [
            "Хорошо",
            "Хорошо, хорошо, ты говоришь.",
            "Пришли мне отчёт завтра утром.",
            "Открой Google Maps",
            "Завтра у меня meeting в десять",
            "Ладно хорошо Լավ",
            "I will send the report tomorrow morning."
        ] {
            XCTAssertEqual(FinalTranscriptFilter.process(text), .wrongAlphabet, text)
        }
    }

    func testForeignWordsInsideArmenianStillPass() {
        for text in [
            "Ես կուղարկեմ report-ը tomorrow։",
            "Ասա Սերգեյին, որ զանգի Иван-ին։"
        ] {
            XCTAssertEqual(FinalTranscriptFilter.process(text), .accept(text))
        }
    }

    func testFilterFromBackgroundThread() async {
        let decision = await Task.detached { FinalTranscriptFilter.process("Barev dzez, vonc es") }.value
        XCTAssertEqual(decision, .wrongAlphabet)
    }
}

final class PunctuationStyleTests: XCTestCase {
    func testFullLeavesTextAlone() {
        let text = "Բարև, ընկեր՝ «ինչպե՞ս» ես։"
        XCTAssertEqual(PunctuationStyle.full.apply(to: text), text)
    }

    func testLightRemovesAllPunctuationAndCapitals() {
        XCTAssertEqual(PunctuationStyle.light.apply(to: "Բարև, ընկեր՝ «լավ» ես։"), "բարև ընկեր լավ ես")
        XCTAssertEqual(PunctuationStyle.light.apply(to: "Well, are you free — today?"), "well are you free today")
        XCTAssertEqual(PunctuationStyle.light.apply(to: "Լավ է: Գնանք:"), "լավ է գնանք")
        XCTAssertEqual(PunctuationStyle.light.apply(to: "Առաջին։ Երկրորդ! Երրորդ..."), "առաջին երկրորդ երրորդ")
    }

    func testLightRemovesArmenianQuestionMarkWithoutSplittingTheWord() {
        XCTAssertEqual(PunctuationStyle.light.apply(to: "Ինչպե՞ս ես, ընկեր։"), "ինչպես ես ընկեր")
    }

    func testLightDoesNotJoinSentencesWithoutASpace() {
        XCTAssertEqual(PunctuationStyle.light.apply(to: "Բարև։Ինչպես ես"), "բարև ինչպես ես")
    }

    func testLightKeepsNumbersHyphensAndAddresses() {
        XCTAssertEqual(PunctuationStyle.light.apply(to: "Ժամը 10:30, գինը 1,5 է։"), "ժամը 10:30 գինը 1,5 է")
        XCTAssertEqual(PunctuationStyle.light.apply(to: "Իմ iPhone-ը նոր է, մարտի 15-ին։"), "իմ iphone-ը նոր է մարտի 15-ին")
        XCTAssertEqual(PunctuationStyle.light.apply(to: "Զեղչը 20% է։"), "զեղչը 20% է")
        XCTAssertEqual(PunctuationStyle.light.apply(to: "Գրիր Name@Google.com հասցեին։"), "գրիր name@google.com հասցեին")
    }

    func testSettingsDefaultToOff() throws {
        let name = "settings-\(UUID().uuidString)"
        let store = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { store.removePersistentDomain(forName: name) }
        XCTAssertEqual(DictationSettings.load(from: store), DictationSettings())
        store.set(true, forKey: DictationSettings.aiEditingKey)
        store.set("light", forKey: DictationSettings.punctuationKey)
        XCTAssertEqual(
            DictationSettings.load(from: store),
            DictationSettings(usesAIEditing: true, punctuation: .light)
        )
    }
}

final class EditSafetyTests: XCTestCase {
    func testCleanEditPasses() {
        XCTAssertTrue(EditSafety.accepts(
            edited: "Վաղը ժամը 5-ին կգամ։",
            original: "Էէ, վաղը, ըըը, ժամը 5-ին կգամ"
        ))
        XCTAssertTrue(EditSafety.accepts(
            edited: "Ես կուղարկեմ report-ը tomorrow։",
            original: "Ես էէ կուղարկեմ report-ը tomorrow"
        ))
    }

    func testChangedNumberIsRejected() {
        XCTAssertFalse(EditSafety.accepts(edited: "Վաղը ժամը 6-ին կգամ։", original: "Վաղը ժամը 5-ին կգամ"))
    }

    func testTranslationIsRejected() {
        XCTAssertFalse(EditSafety.accepts(
            edited: "I will come tomorrow at home.",
            original: "Ես վաղը կգամ տուն շատ շուտ"
        ))
    }

    func testAnswerOrSummaryIsRejected() {
        let original = "Խնդրում եմ գրիր ինձ երբ հասնես տուն որովհետև շատ եմ անհանգստանում"
        XCTAssertFalse(EditSafety.accepts(edited: "Գրիր։", original: original))
        XCTAssertFalse(EditSafety.accepts(edited: original + " " + original, original: original))
        XCTAssertFalse(EditSafety.accepts(edited: "   ", original: original))
    }

    func testMadeUpWordsAreRejected() {
        XCTAssertFalse(EditSafety.accepts(
            edited: "Ես ուզըմ եմ գնալի խանուտ և գնէլ հաց։",
            original: "Ես ուզում եմ գնալ խանութ և գնել հաց"
        ))
    }

    func testOneFixedWordQuestionsAndSelfCorrectionsPass() {
        XCTAssertTrue(EditSafety.accepts(
            edited: "Ես ուզում եմ գնալ խանութ և գնել հաց։",
            original: "Ես ուզում եմ գնալ խանուտ և գնել հաց"
        ))
        XCTAssertTrue(EditSafety.accepts(edited: "Ե՞րբ ես գալու։", original: "երբ ես գալու"))
        XCTAssertTrue(EditSafety.accepts(edited: "Մյուս օրը կգամ։", original: "վաղը չէ մյուս օրը կգամ"))
    }

    func testRewriteMayShortenAndRephraseButNotTranslate() {
        let rambling = "էէ ուրեմն ես ուզում էի ասել որ վաղը ես գուցե կգամ բայց չգիտեմ ճիշտն ասած հավանաբար կգամ ժամը 5-ին մոտավորապես"
        XCTAssertTrue(EditSafety.accepts(edited: "Վաղը հավանաբար կգամ ժամը 5-ին։", original: rambling, punctuation: .rewrite))
        XCTAssertFalse(EditSafety.accepts(edited: "Վաղը հավանաբար կգամ ժամը 5-ին։", original: rambling, punctuation: .full))
        XCTAssertFalse(EditSafety.accepts(edited: "I will probably come tomorrow at 5.", original: rambling, punctuation: .rewrite))
        XCTAssertFalse(EditSafety.accepts(edited: rambling + " " + rambling, original: rambling, punctuation: .rewrite))
        XCTAssertFalse(EditSafety.accepts(edited: "  ", original: rambling, punctuation: .rewrite))
    }

    func testRewriteNeedsAIEditingAndKeepsPunctuation() {
        XCTAssertTrue(PunctuationStyle.rewrite.needsAIEditing)
        XCTAssertFalse(PunctuationStyle.full.needsAIEditing)
        XCTAssertEqual(PunctuationStyle.rewrite.apply(to: "Բարև, ընկեր։"), "Բարև, ընկեր։")
    }

    func testEnglishWordsInEnglishLettersAndTimesInDigitsPass() {
        let said = "Հա, որպես update, ըըը, խոսացի, էսօր պետք ա խոսամ Վլադիմիրի հետ, իրիկունը 5 անց կես։ Հետո էն մի միթինգին կմիանամ։ Դու էլ միթինգին կմիանաս։"
        let cleaned = "Հա, որպես update խոսացի, էսօր պետք ա խոսամ Վլադիմիրի հետ, իրիկունը 5:30-ին։ Հետո էն մի meeting-ին կմիանամ։ Դու էլ meeting-ին կմիանաս։"
        XCTAssertTrue(EditSafety.accepts(edited: cleaned, original: said, punctuation: .full))
        XCTAssertTrue(EditSafety.accepts(edited: cleaned, original: said, punctuation: .rewrite))
        XCTAssertTrue(EditSafety.accepts(edited: "Իրիկունը 5:30-ին meeting ունեմ։", original: "իրիկունը հինգն անց կես միթինգ ունեմ", punctuation: .full))
    }

    func testMostlyEnglishEditIsRejectedEvenWithSomeArmenian() {
        let said = "Էսօր իրիկունը պետք ա խոսամ Վլադիմիրի հետ ու հետո միանամ հանդիպմանը"
        let halfTranslated = "Էսօր I need to talk with Vladimir in the evening and then join the meeting։"
        XCTAssertFalse(EditSafety.accepts(edited: halfTranslated, original: said, punctuation: .full))
        XCTAssertFalse(EditSafety.accepts(edited: halfTranslated, original: said, punctuation: .rewrite))
    }

    func testArmenianWordsIgnoreMarksAndCase() {
        XCTAssertEqual(EditSafety.armenianWords(in: "Գիտե՞ս, թե ով է զանգել։ OK"), ["գիտես", "թե", "ով", "է", "զանգել"])
    }
}

final class LiveTextWriterReplaceTests: XCTestCase {
    private final class Field: LiveTextTarget {
        var text = ""
        var contextBeforeCursor: String? { text }
        func insert(_ value: String) { text += value }
        func deleteBackward() { if !text.isEmpty { text.removeLast() } }
    }

    func testReplacesFinishedText() {
        let field = Field()
        let writer = LiveTextWriter()
        writer.begin(contextBefore: "")
        writer.finish(with: "էէ բարև", target: field)
        XCTAssertTrue(writer.replaceFinished(with: "Բարև։", target: field))
        XCTAssertEqual(field.text, "Բարև։ ")
    }

    func testKeepsTextWhenUserTypedAfterIt() {
        let field = Field()
        let writer = LiveTextWriter()
        writer.begin(contextBefore: "")
        writer.finish(with: "էէ բարև", target: field)
        field.insert("իմ բառը")
        XCTAssertFalse(writer.replaceFinished(with: "Բարև։", target: field))
        XCTAssertEqual(field.text, "էէ բարև իմ բառը")
    }
}

final class WordSuggesterTests: XCTestCase {
    private let suggester = WordSuggester()

    func testCurrentWordIsTheLettersBeforeTheCursor() {
        XCTAssertEqual(WordSuggester.currentWord(before: "Բարև ընկ"), "ընկ")
        XCTAssertEqual(WordSuggester.currentWord(before: "Բարև "), "")
        XCTAssertEqual(WordSuggester.currentWord(before: nil), "")
    }

    func testArmenianCompletion() {
        XCTAssertTrue(suggester.suggestions(for: "շնոր").contains("շնորհակալություն"))
    }

    func testCapitalIsKept() {
        XCTAssertEqual(suggester.suggestions(for: "Շնորհա").first, "Շնորհակալություն")
    }

    func testEnglishCompletion() {
        XCTAssertFalse(suggester.suggestions(for: "tomor").isEmpty)
    }

    func testNoSuggestionsWithoutAWord() {
        XCTAssertEqual(suggester.suggestions(for: ""), [])
        XCTAssertEqual(suggester.suggestions(for: "don't"), [])
    }

    func testAtMostTwoSuggestions() {
        XCTAssertLessThanOrEqual(suggester.suggestions(for: "ա").count, 2)
    }

    func testWordListHasNoDuplicates() {
        XCTAssertEqual(Set(ArmenianWords.all).count, ArmenianWords.all.count)
    }
}

// MARK: - Token client

private final class StubURLProtocol: URLProtocol {
    struct Reply {
        let status: Int
        let body: String
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var replies: [String: [Reply]] = [:]
    nonisolated(unsafe) private static var recorded: [(path: String, body: [String: Any])] = []

    static func reset(_ newReplies: [String: [Reply]]) {
        lock.lock()
        replies = newReplies
        recorded = []
        lock.unlock()
    }

    static var requests: [(path: String, body: [String: Any])] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(buffer, count: count)
            }
            stream.close()
        }
        let path = request.url?.path ?? ""
        let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]

        Self.lock.lock()
        Self.recorded.append((path, body))
        var queue = Self.replies[path] ?? []
        let reply = queue.count > 1 ? queue.removeFirst() : queue.first
        Self.replies[path] = queue
        Self.lock.unlock()

        let resolved = reply ?? Reply(status: 500, body: #"{"error":"unexpected"}"#)
        let response = HTTPURLResponse(url: request.url!, statusCode: resolved.status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(resolved.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// Never answers the first requests, like a service that is still waking up.
private final class HangingURLProtocol: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var hangsLeft = 0
    nonisolated(unsafe) private static var count = 0

    static func reset(hangingRequests: Int) {
        lock.lock()
        hangsLeft = hangingRequests
        count = 0
        lock.unlock()
    }

    static var requestCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        Self.lock.lock()
        Self.count += 1
        let hangs = Self.hangsLeft > 0
        if hangs { Self.hangsLeft -= 1 }
        Self.lock.unlock()
        guard !hangs else { return }

        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"token":"after-hang"}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

private final class FakeAttestDevice: AppAttestDevice, @unchecked Sendable {
    var isSupported = true
    private let lock = NSLock()
    private var generated = 0

    var generatedKeys: Int {
        lock.lock()
        defer { lock.unlock() }
        return generated
    }

    func generateKey() async throws -> String {
        lock.lock()
        defer { lock.unlock() }
        generated += 1
        return "key-\(generated)"
    }

    func attestKey(_ keyID: String, clientDataHash: Data) async throws -> Data { Data("attestation".utf8) }
    func generateAssertion(_ keyID: String, clientDataHash: Data) async throws -> Data { Data("assertion".utf8) }
}

private final class MemoryKeyStore: AttestedKeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?

    func load() -> String? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func save(_ keyID: String) {
        lock.lock()
        value = keyID
        lock.unlock()
    }

    func clear() {
        lock.lock()
        value = nil
        lock.unlock()
    }
}

final class AppAttestTokenProviderTests: XCTestCase {
    private let challenge = StubURLProtocol.Reply(status: 200, body: #"{"challenge":"server-challenge"}"#)
    private let attested = StubURLProtocol.Reply(status: 200, body: #"{"ok":true}"#)
    private let token = StubURLProtocol.Reply(status: 200, body: #"{"token":"single-use","expiresAt":"2026-11-23T12:15:00.000Z"}"#)

    private func provider(device: FakeAttestDevice, keys: MemoryKeyStore) -> AppAttestTokenProvider {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return AppAttestTokenProvider(
            baseURL: URL(string: "https://token.example.test")!,
            device: device,
            keys: keys,
            session: URLSession(configuration: configuration)
        )
    }

    func testFirstRequestAttestsThenSignsWithoutSendingAnySecret() async throws {
        StubURLProtocol.reset([
            "/api/v1/challenge": [challenge],
            "/api/v1/attest": [attested],
            "/api/v1/speech-token": [token]
        ])
        let device = FakeAttestDevice()
        let keys = MemoryKeyStore()
        let result = try await provider(device: device, keys: keys).token(for: .elevenLabs)

        XCTAssertEqual(result.value, "single-use")
        XCTAssertNotNil(result.expiresAt)
        XCTAssertEqual(keys.load(), "key-1")
        XCTAssertEqual(StubURLProtocol.requests.map(\.path), [
            "/api/v1/challenge", "/api/v1/attest", "/api/v1/challenge", "/api/v1/speech-token"
        ])

        let request = try XCTUnwrap(StubURLProtocol.requests.last?.body)
        XCTAssertEqual(Set(request.keys), ["keyId", "assertion", "clientData"])
        let clientData = try XCTUnwrap(Data(base64Encoded: request["clientData"] as? String ?? ""))
        let decoded = try XCTUnwrap(JSONSerialization.jsonObject(with: clientData) as? [String: String])
        XCTAssertEqual(decoded, ["challenge": "server-challenge", "service": "elevenLabs"])
    }

    func testSavedKeyIsReusedWithoutAttestingAgain() async throws {
        StubURLProtocol.reset(["/api/v1/challenge": [challenge], "/api/v1/speech-token": [token]])
        let device = FakeAttestDevice()
        let keys = MemoryKeyStore()
        keys.save("saved-key")
        _ = try await provider(device: device, keys: keys).token(for: .gemini)
        XCTAssertEqual(device.generatedKeys, 0)
        XCTAssertFalse(StubURLProtocol.requests.contains { $0.path == "/api/v1/attest" })
    }

    func testUnknownDeviceAttestsAgainOnce() async throws {
        StubURLProtocol.reset([
            "/api/v1/challenge": [challenge],
            "/api/v1/attest": [attested],
            "/api/v1/speech-token": [StubURLProtocol.Reply(status: 401, body: #"{"error":"unknown_device"}"#), token]
        ])
        let device = FakeAttestDevice()
        let keys = MemoryKeyStore()
        keys.save("stale-key")
        let result = try await provider(device: device, keys: keys).token(for: .elevenLabs)
        XCTAssertEqual(result.value, "single-use")
        XCTAssertEqual(keys.load(), "key-1")
    }

    func testServiceLimitIsReportedAndKeepsTheKey() async {
        StubURLProtocol.reset([
            "/api/v1/challenge": [challenge],
            "/api/v1/speech-token": [StubURLProtocol.Reply(status: 429, body: #"{"error":"device_limit"}"#)]
        ])
        let keys = MemoryKeyStore()
        keys.save("saved-key")
        do {
            _ = try await provider(device: FakeAttestDevice(), keys: keys).token(for: .elevenLabs)
            XCTFail("Expected failure")
        } catch {
            XCTAssertEqual(error as? SpeechTokenError, .rejected(status: 429, code: "device_limit"))
        }
        XCTAssertEqual(keys.load(), "saved-key")
    }

    func testUnsupportedDeviceMakesNoRequests() async {
        StubURLProtocol.reset([:])
        let device = FakeAttestDevice()
        device.isSupported = false
        do {
            _ = try await provider(device: device, keys: MemoryKeyStore()).token(for: .elevenLabs)
            XCTFail("Expected failure")
        } catch {
            XCTAssertEqual(error as? SpeechTokenError, .attestationUnsupported)
        }
        XCTAssertTrue(StubURLProtocol.requests.isEmpty)
    }
}

private final class MemoryPassStore: KeyboardPassStore, @unchecked Sendable {
    private let lock = NSLock()
    private var value: KeyboardPass?

    init(_ value: KeyboardPass? = nil) {
        self.value = value
    }

    func load() -> KeyboardPass? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func save(_ pass: KeyboardPass) {
        lock.lock()
        value = pass
        lock.unlock()
    }

    func clear() {
        lock.lock()
        value = nil
        lock.unlock()
    }
}

final class AudioLevelMeterTests: XCTestCase {
    /// The RMS loudness of a sine wave.
    private func tone(amplitude: Double) -> Double {
        amplitude / 2.0.squareRoot()
    }

    private func settledLevel(amplitude: Double, frames: Int = 12) -> Float {
        var meter = AudioLevelMeter()
        var level: Float = 0
        for _ in 0..<frames { level = meter.update(rms: tone(amplitude: amplitude)) }
        return level
    }

    func testSilenceAndRoomNoiseStayCalm() {
        XCTAssertEqual(settledLevel(amplitude: 0), 0, accuracy: 0.01)
        XCTAssertLessThan(settledLevel(amplitude: 0.003), 0.05)
    }

    func testLouderVoiceRaisesTheLevel() {
        let quiet = settledLevel(amplitude: 0.02)
        let normal = settledLevel(amplitude: 0.1)
        XCTAssertGreaterThan(quiet, 0.2)
        XCTAssertGreaterThan(normal, quiet + 0.2)
        XCTAssertLessThanOrEqual(settledLevel(amplitude: 1), 1)
    }

    func testLevelFallsWhenSpeechStops() {
        var meter = AudioLevelMeter()
        for _ in 0..<8 { meter.update(rms: tone(amplitude: 0.1)) }
        let speaking = meter.level
        for _ in 0..<12 { meter.update(rms: tone(amplitude: 0)) }
        XCTAssertLessThan(meter.level, speaking * 0.1)
    }
}

private actor CountingTokenProvider: SpeechTokenProvider {
    private(set) var requests: [SpeechService] = []

    func token(for service: SpeechService) async throws -> SpeechToken {
        requests.append(service)
        return SpeechToken(value: "\(service.rawValue)-\(requests.count)", expiresAt: nil)
    }
}

final class PreparedTokenProviderTests: XCTestCase {
    func testPreparedTokenIsUsedOnlyOnce() async throws {
        let base = CountingTokenProvider()
        let tokens = PreparedTokenProvider(base: base)
        await tokens.prepare(.elevenLabs)

        let first = try await tokens.token(for: .elevenLabs)
        let second = try await tokens.token(for: .elevenLabs)

        XCTAssertEqual(first.value, "elevenLabs-1")
        XCTAssertEqual(second.value, "elevenLabs-2")
    }

    func testPreparedTokenIsNotGivenToAnotherProvider() async throws {
        let base = CountingTokenProvider()
        let tokens = PreparedTokenProvider(base: base)
        await tokens.prepare(.elevenLabs)

        let gemini = try await tokens.token(for: .gemini)
        let elevenLabs = try await tokens.token(for: .elevenLabs)
        let requests = await base.requests

        XCTAssertTrue(gemini.value.hasPrefix("gemini"))
        XCTAssertTrue(elevenLabs.value.hasPrefix("elevenLabs"))
        XCTAssertEqual(requests.filter { $0 == .elevenLabs }.count, 1)
    }
}

final class KeyboardPassTests: XCTestCase {
    private let path = "/api/v1/keyboard-speech-token"
    private let validPass = KeyboardPass(value: "device-pass", expiresAt: Date().addingTimeInterval(3600))

    private func provider(_ passes: MemoryPassStore) -> KeyboardPassTokenProvider {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return KeyboardPassTokenProvider(
            baseURL: URL(string: "https://token.example.test")!,
            passes: passes,
            session: URLSession(configuration: configuration)
        )
    }

    func testPassBecomesASingleUseToken() async throws {
        StubURLProtocol.reset([path: [StubURLProtocol.Reply(status: 200, body: #"{"token":"single-use"}"#)]])
        let result = try await provider(MemoryPassStore(validPass)).token(for: .gemini)
        XCTAssertEqual(result.value, "single-use")
        let body = try XCTUnwrap(StubURLProtocol.requests.last?.body)
        XCTAssertEqual(body["pass"] as? String, "device-pass")
        XCTAssertEqual(body["service"] as? String, "gemini")
        XCTAssertEqual(Set(body.keys), ["pass", "service"])
    }

    private func quickRetryProvider(protocolClass: AnyClass = StubURLProtocol.self) -> KeyboardPassTokenProvider {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [protocolClass]
        var provider = KeyboardPassTokenProvider(
            baseURL: URL(string: "https://token.example.test")!,
            passes: MemoryPassStore(validPass),
            session: URLSession(configuration: configuration)
        )
        provider.attemptLimits = [0.15, 2]
        provider.retryPause = .milliseconds(1)
        return provider
    }

    func testWakingServiceIsTriedAgain() async throws {
        StubURLProtocol.reset([path: [
            StubURLProtocol.Reply(status: 503, body: "{}"),
            StubURLProtocol.Reply(status: 200, body: #"{"token":"after-wake"}"#)
        ]])
        let result = try await quickRetryProvider().token(for: .elevenLabs)
        XCTAssertEqual(result.value, "after-wake")
        XCTAssertEqual(StubURLProtocol.requests.count, 2)
    }

    func testRequestThatNeverAnswersIsTriedAgain() async throws {
        HangingURLProtocol.reset(hangingRequests: 1)
        let result = try await quickRetryProvider(protocolClass: HangingURLProtocol.self).token(for: .elevenLabs)
        XCTAssertEqual(result.value, "after-hang")
        XCTAssertEqual(HangingURLProtocol.requestCount, 2)
    }

    func testRetriesOnlyOnce() async {
        StubURLProtocol.reset([path: [StubURLProtocol.Reply(status: 503, body: "{}")]])
        do {
            _ = try await quickRetryProvider().token(for: .elevenLabs)
            XCTFail("Expected failure")
        } catch {
            XCTAssertEqual(error as? KeyboardPassError, .serviceFailed(status: 503))
        }
        XCTAssertEqual(StubURLProtocol.requests.count, 2)
    }

    func testReachedLimitIsNotTriedAgain() async {
        StubURLProtocol.reset([path: [StubURLProtocol.Reply(status: 429, body: #"{"error":"device_limit"}"#)]])
        do {
            _ = try await quickRetryProvider().token(for: .elevenLabs)
            XCTFail("Expected failure")
        } catch {
            XCTAssertEqual(error as? KeyboardPassError, .serviceFailed(status: 429))
        }
        XCTAssertEqual(StubURLProtocol.requests.count, 1)
    }

    func testCancelledRequestIsNotTriedAgain() async throws {
        HangingURLProtocol.reset(hangingRequests: 2)
        var provider = quickRetryProvider(protocolClass: HangingURLProtocol.self)
        provider.attemptLimits = [5, 5]
        let request = Task { try await provider.token(for: .elevenLabs) }
        try await Task.sleep(for: .milliseconds(100))
        request.cancel()
        _ = try? await request.value
        XCTAssertEqual(HangingURLProtocol.requestCount, 1)
    }

    func testWaitCoversTheMeasuredWakeAndFitsEachLimit() {
        let tokenWait = KeyboardSpeechTiming.tokenAttempts.reduce(0, +)
        XCTAssertEqual(KeyboardSpeechTiming.tokenAttempts.count, 2)
        XCTAssertGreaterThan(KeyboardSpeechTiming.tokenAttempts[0], 9.9)
        XCTAssertLessThan(tokenWait, KeyboardSpeechTiming.providerConnectSeconds)
        XCTAssertLessThan(KeyboardSpeechTiming.providerConnectSeconds, KeyboardSpeechTiming.giveUpSeconds)
    }

    func testExpiredPassMakesNoRequest() async {
        StubURLProtocol.reset([:])
        let expired = KeyboardPass(value: "old", expiresAt: Date().addingTimeInterval(-5))
        do {
            _ = try await provider(MemoryPassStore(expired)).token(for: .elevenLabs)
            XCTFail("Expected failure")
        } catch {
            XCTAssertEqual(error as? KeyboardPassError, .unavailable)
        }
        XCTAssertTrue(StubURLProtocol.requests.isEmpty)
    }

    func testRejectedPassIsCleared() async {
        StubURLProtocol.reset([path: [StubURLProtocol.Reply(status: 401, body: #"{"error":"invalid_pass"}"#)]])
        let passes = MemoryPassStore(validPass)
        do {
            _ = try await provider(passes).token(for: .elevenLabs)
            XCTFail("Expected failure")
        } catch {
            XCTAssertEqual(error as? KeyboardPassError, .rejected)
        }
        XCTAssertNil(passes.load())
    }

    func testServiceLimitKeepsThePass() async {
        StubURLProtocol.reset([path: [StubURLProtocol.Reply(status: 429, body: #"{"error":"device_limit"}"#)]])
        let passes = MemoryPassStore(validPass)
        do {
            _ = try await provider(passes).token(for: .elevenLabs)
            XCTFail("Expected failure")
        } catch {
            XCTAssertEqual(error as? KeyboardPassError, .serviceFailed(status: 429))
        }
        XCTAssertEqual(passes.load(), validPass)
    }

    func testDiagnosticsHideTokens() {
        let line = SpeechDiagnostics.redact("closed wss://x?access_token=auth_tokens/secret123&a=1\nauth_tokens/other")
        XCTAssertFalse(line.contains("secret123"))
        XCTAssertFalse(line.contains("other"))
        XCTAssertFalse(line.contains("\n"))
    }

    func testRefreshAndUsabilityWindows() {
        let now = Date()
        XCTAssertFalse(KeyboardPass(value: "x", expiresAt: now.addingTimeInterval(25 * 86400)).needsRefresh(at: now))
        XCTAssertTrue(KeyboardPass(value: "x", expiresAt: now.addingTimeInterval(19 * 86400)).needsRefresh(at: now))
        XCTAssertFalse(KeyboardPass(value: "x", expiresAt: now.addingTimeInterval(30)).isUsable(at: now))
    }
}

final class IPCTests: XCTestCase {
    func testStateRoundTripAndHeartbeat() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let channel = SharedChannel(directory: directory)

        var state = DictationHostState()
        state.isSessionLive = true
        state.heartbeat = Date()
        state.committedText = "Բարև ձեզ։"
        state.partialText = "Այսօր"
        try channel.write(state, to: .hostState)

        let loaded = try XCTUnwrap(channel.read(DictationHostState.self, from: .hostState))
        XCTAssertEqual(loaded.transcript, "Բարև ձեզ։ Այսօր")
        XCTAssertTrue(loaded.isHostAlive())
        XCTAssertFalse(loaded.isHostAlive(now: Date().addingTimeInterval(10)))
    }

    func testOldStartCommandIsNotFresh() {
        let id = UUID()
        let command = DictationCommand(id: id, dictationID: id, kind: .start, sentAt: Date().addingTimeInterval(-60))
        XCTAssertFalse(command.isFresh())
    }

    func testDictationURLRoundTrip() {
        let id = UUID()
        XCTAssertEqual(AppIdentifiers.requestID(fromDictationURL: AppIdentifiers.dictationURL(requestID: id)), id)
    }
}

final class VoiceConsentTests: XCTestCase {
    private func emptyStore() throws -> UserDefaults {
        let name = "consent-tests-\(UUID().uuidString)"
        let store = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { store.removePersistentDomain(forName: name) }
        return store
    }

    func testVoiceIsNotAllowedUntilTheUserAgrees() throws {
        XCTAssertFalse(VoiceConsent.isGranted(in: try emptyStore()))
        XCTAssertFalse(VoiceConsent.isGranted(in: nil))
    }

    func testAgreeingCanBeWithdrawn() throws {
        let store = try emptyStore()
        VoiceConsent.grant(in: store)
        XCTAssertTrue(VoiceConsent.isGranted(in: store))
        VoiceConsent.revoke(in: store)
        XCTAssertFalse(VoiceConsent.isGranted(in: store))
    }

    func testAnOlderAnswerDoesNotCount() throws {
        let store = try emptyStore()
        store.set(VoiceConsent.currentVersion - 1, forKey: VoiceConsent.key)
        XCTAssertFalse(VoiceConsent.isGranted(in: store))
    }

    func testConsentKeyCanBeObservedByTheScreen() {
        XCTAssertFalse(VoiceConsent.key.contains("."))
    }

    func testPrivacyPolicyLinkIsSecure() throws {
        let url = try XCTUnwrap(VoiceConsent.privacyPolicyURL)
        XCTAssertEqual(url.scheme, "https")
        XCTAssertEqual(url.host, "armenian-voice.agenticfi.wtf")
    }

    func testVoiceModeOfferExpires() {
        let now = Date()
        let request = DictationOpenRequest(id: UUID(), sentAt: now)
        XCTAssertTrue(request.isRecent(now: now.addingTimeInterval(DictationOpenRequest.voiceModeOfferAge - 1)))
        XCTAssertFalse(request.isRecent(now: now.addingTimeInterval(DictationOpenRequest.voiceModeOfferAge + 1)))
    }
}
