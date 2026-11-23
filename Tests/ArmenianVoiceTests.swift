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

    func testYevUsesEasternArmenianCapitals() throws {
        let page = try XCTUnwrap(layout().pages["armenian"])
        XCTAssertTrue(characters(on: page).contains(.character(output: "և", shifted: "Եվ", caps: "ԵՎ")))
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
        let query = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(url.host, "api.elevenlabs.io")
        XCTAssertEqual(query["model_id"], "scribe_v3_live")
        XCTAssertEqual(query["audio_format"], "pcm_16000")
        XCTAssertEqual(query["language_code"], "hye")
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
