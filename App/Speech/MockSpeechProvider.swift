// Debug only, so a released app cannot contain fake speech.
#if DEBUG
import Foundation

/// Streams a fixed Eastern Armenian script, paced by the audio it receives.
///
/// Word positions come from the audio timeline, so a fallback that receives replayed audio
/// continues from the same sentence, the way a real provider would.
struct MockSpeechProvider: SpeechProvider {
    enum Behavior: Sendable, Equatable {
        case normal
        case failsOnConnect
        case hangsOnConnect
        case failsAfterWords(Int)
    }

    static let easternArmenianScript =
        "Բարև ձեզ։ Այսօր եղանակը շատ գեղեցիկ է, և ես ուզում եմ զբոսնել այգում։ Կարո՞ղ եք ինձ հետ գալ։"

    let name: String
    var script: String
    var secondsPerWord: TimeInterval
    var connectDelay: Duration
    var behavior: Behavior

    init(
        name: String,
        script: String = MockSpeechProvider.easternArmenianScript,
        secondsPerWord: TimeInterval = 0.28,
        connectDelay: Duration = .milliseconds(150),
        behavior: Behavior = .normal
    ) {
        self.name = name
        self.script = script
        self.secondsPerWord = secondsPerWord
        self.connectDelay = connectDelay
        self.behavior = behavior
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
        switch behavior {
        case .failsOnConnect:
            try await Task.sleep(for: connectDelay)
            throw SpeechProviderError.connectionFailed(provider: name)
        case .hangsOnConnect:
            try await Task.sleep(for: .seconds(3600))
        case .normal, .failsAfterWords:
            try await Task.sleep(for: connectDelay)
        }
        output.yield(.ready)

        let words = script.split(separator: " ").map(String.init)
        var nextWord: Int?
        var utterance: [String] = []
        var emittedWords = 0
        var lastAudioEnd: TimeInterval = 0

        for await chunk in audio {
            try Task.checkCancellation()
            if nextWord == nil {
                // The small offset keeps a chunk that starts exactly on a word boundary in that word.
                let startWord = Int((chunk.startTime + 0.001) / secondsPerWord)
                nextWord = Self.sentenceStart(containing: startWord, in: words)
            }
            lastAudioEnd = chunk.endTime
            let target = min(words.count, Int(chunk.endTime / secondsPerWord))
            while let index = nextWord, index < target {
                if case .failsAfterWords(let limit) = behavior, emittedWords >= limit {
                    throw SpeechProviderError.streamFailed(provider: name)
                }
                utterance.append(words[index])
                nextWord = index + 1
                emittedWords += 1

                let text = utterance.joined(separator: " ")
                if words[index].hasSuffix("։") {
                    output.yield(.final(text, audioEnd: Double(index + 1) * secondsPerWord))
                    utterance.removeAll()
                } else {
                    output.yield(.partial(text))
                }
            }
        }

        if !utterance.isEmpty {
            output.yield(.final(utterance.joined(separator: " "), audioEnd: lastAudioEnd))
        }
    }

    private static func sentenceStart(containing wordIndex: Int, in words: [String]) -> Int {
        var index = min(wordIndex, words.count)
        while index > 0, !words[index - 1].hasSuffix("։") { index -= 1 }
        return index
    }
}
#endif
