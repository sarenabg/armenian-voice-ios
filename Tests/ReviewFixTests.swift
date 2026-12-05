import XCTest

private final class ByteCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var total = 0

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return total
    }

    func add(_ bytes: Int) {
        lock.lock()
        total += bytes
        lock.unlock()
    }
}

/// Shows an optional preview, reads all the audio, and ends with an optional final.
private struct EndingProvider: SpeechProvider {
    let name: String
    var partial: String?
    var final: String?
    var received = ByteCounter()

    func stream(audio: AsyncStream<PCMAudioChunk>, configuration: SpeechConfiguration) -> AsyncThrowingStream<SpeechEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                continuation.yield(.ready)
                if let partial { continuation.yield(.partial(partial)) }
                var end = 0.0
                for await chunk in audio {
                    end = chunk.endTime
                    received.add(chunk.data.count)
                }
                if let final { continuation.yield(.final(final, audioEnd: end)) }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

final class RouterPreviewTests: XCTestCase {
    private func audio(chunks: Int) -> AsyncStream<PCMAudioChunk> {
        AsyncStream { continuation in
            var position = 0.0
            for _ in 0..<chunks {
                let chunk = PCMAudioChunk(startTime: position, data: Data(count: 3200))
                continuation.yield(chunk)
                position = chunk.endTime
            }
            continuation.finish()
        }
    }

    private func run(_ router: SpeechRouter, chunks: Int = 5) async throws -> [SpeechRouterEvent] {
        var events: [SpeechRouterEvent] = []
        for try await event in router.stream(audio: audio(chunks: chunks)) { events.append(event) }
        return events
    }

    func testPreviewThePrimaryNeverMadeFinalIsRetriedOnTheFallback() async throws {
        let primary = EndingProvider(name: "A", partial: "Բարև", final: nil)
        let fallback = EndingProvider(name: "B", partial: nil, final: "Բարև ձեզ։")
        let events = try await run(SpeechRouter(primary: primary, fallback: fallback))

        XCTAssertTrue(events.contains(.failedOver(from: "A", to: "B")))
        XCTAssertEqual(events.last, .finished("Բարև ձեզ։"))
        XCTAssertEqual(fallback.received.count, 5 * 3200, "The fallback must receive the whole utterance")
    }

    func testOnlyTheSpeechAfterTheLastFinalIsReplayed() async throws {
        let primary = TwoPartProvider()
        let fallback = EndingProvider(name: "B", partial: nil, final: "Ինչպե՞ս եք։")
        let events = try await run(SpeechRouter(primary: primary, fallback: fallback), chunks: 6)

        XCTAssertEqual(events.last, .finished("Բարև ձեզ։ Ինչպե՞ս եք։"))
        XCTAssertEqual(fallback.received.count, 3 * 3200, "Text that is already final must not be transcribed twice")
    }

    func testSilenceEndsOnThePrimaryWithoutFailover() async throws {
        let primary = EndingProvider(name: "A", partial: nil, final: nil)
        let fallback = EndingProvider(name: "B", partial: nil, final: "չպետք է հայտնվի")
        let events = try await run(SpeechRouter(primary: primary, fallback: fallback))

        XCTAssertFalse(events.contains { if case .failedOver = $0 { return true } else { return false } })
        XCTAssertEqual(events.last, .finished(""))
        XCTAssertEqual(fallback.received.count, 0)
    }
}

/// Makes the first three chunks final, previews the rest, and ends without a second final.
private struct TwoPartProvider: SpeechProvider {
    let name = "A"

    func stream(audio: AsyncStream<PCMAudioChunk>, configuration: SpeechConfiguration) -> AsyncThrowingStream<SpeechEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                continuation.yield(.ready)
                var count = 0
                for await chunk in audio {
                    count += 1
                    if count == 3 { continuation.yield(.final("Բարև ձեզ։", audioEnd: chunk.endTime)) }
                    if count == 4 { continuation.yield(.partial("Ինչ")) }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

final class OpenRequestTests: XCTestCase {
    func testOnlyTheLinkTheKeyboardAskedForTurnsVoiceModeOn() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let channel = SharedChannel(directory: directory)
        let id = UUID()

        XCTAssertNil(channel.read(DictationOpenRequest.self, from: .openRequest), "No tap, no request")

        try channel.write(DictationOpenRequest(id: id, sentAt: Date()), to: .openRequest)
        let request = try XCTUnwrap(channel.read(DictationOpenRequest.self, from: .openRequest))
        XCTAssertTrue(request.authorizes(id))
        XCTAssertFalse(request.authorizes(UUID()), "A link with another ID was not asked for by the keyboard")
    }

    func testAnOldRequestNoLongerTurnsVoiceModeOn() {
        let id = UUID()
        let old = DictationOpenRequest(id: id, sentAt: Date().addingTimeInterval(-120))
        XCTAssertFalse(old.authorizes(id))
        let future = DictationOpenRequest(id: id, sentAt: Date().addingTimeInterval(120))
        XCTAssertFalse(future.authorizes(id))
    }
}
