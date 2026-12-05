import Foundation

/// Optional AI cleanup of finished text. A failure never loses text, because the unedited
/// dictation is already in the field.
protocol DictationTextEditor: Sendable {
    func edit(_ text: String, punctuation: PunctuationStyle) async throws -> String
}

enum DictationEditError: Error, Equatable {
    case unavailable
    case serviceFailed(status: Int)
    case invalidResponse
}

/// Sends finished text to our service, which holds the AI provider key.
struct KeyboardPassTextEditor: DictationTextEditor {
    /// Longer than this and the user is better served by the unedited text. A rewrite uses a
    /// stronger, slower model, and the user chose it for quality over speed.
    private static let timeout: TimeInterval = 5
    private static let rewriteTimeout: TimeInterval = 12

    let baseURL: URL
    let passes: any KeyboardPassStore
    let session: URLSession

    func edit(_ text: String, punctuation: PunctuationStyle) async throws -> String {
        guard let pass = passes.load(), pass.isUsable() else { throw DictationEditError.unavailable }

        var request = URLRequest(
            url: baseURL.appendingPathComponent("api").appendingPathComponent("v1/keyboard-edit-text"),
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: punctuation == .rewrite ? Self.rewriteTimeout : Self.timeout
        )
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(
            withJSONObject: ["pass": pass.value, "text": text, "punctuation": punctuation.rawValue]
        )

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw DictationEditError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw DictationEditError.serviceFailed(status: http.statusCode)
        }
        guard let decoded = try? JSONDecoder().decode(EditResponse.self, from: data) else {
            throw DictationEditError.invalidResponse
        }
        return decoded.text
    }

    private struct EditResponse: Decodable {
        let text: String
    }
}

/// Rejects an AI edit that changed what the user said instead of cleaning it.
enum EditSafety {
    private static let minimumKeptShare = 0.5
    private static let maximumGrowth = 1.3
    private static let growthAllowance = 20
    private static let minimumScriptLetters = 8
    private static let minimumScriptShare = 0.6
    private static let allowedNewScriptLetters = 3

    /// A rewrite may shorten a lot and use new words, but it must stay in the speaker's
    /// language and must not grow.
    private static let rewriteMaximumGrowth = 1.1
    private static let rewriteGrowthAllowance = 40

    static func acceptsRewrite(edited: String, original: String) -> Bool {
        let edited = edited.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !edited.isEmpty,
              Double(edited.count) <= Double(original.count) * rewriteMaximumGrowth + Double(rewriteGrowthAllowance)
        else { return false }

        let before = scriptCounts(original)
        let after = scriptCounts(edited)
        if addsNewScript(before: before, after: after) { return false }
        // The language the speaker mostly used must still be the main one, so nothing was translated.
        guard let spoken = before.max(by: { $0.value < $1.value })?.key else { return true }
        return after.max(by: { $0.value < $1.value })?.key == spoken
    }

    static func accepts(edited: String, original: String, punctuation: PunctuationStyle) -> Bool {
        punctuation == .rewrite
            ? acceptsRewrite(edited: edited, original: original)
            : accepts(edited: edited, original: original)
    }

    static func accepts(edited: String, original: String) -> Bool {
        let edited = edited.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !edited.isEmpty else { return false }

        let originalLength = Double(original.count)
        guard Double(edited.count) >= originalLength * minimumKeptShare,
              Double(edited.count) <= originalLength * maximumGrowth + Double(growthAllowance)
        else { return false }

        guard Set(numbers(in: original)).isSubset(of: Set(numbers(in: edited))) else { return false }

        let before = scriptCounts(original)
        let after = scriptCounts(edited)
        // English words and digits take the place of Armenian letters (միթինգ → meeting, հինգ → 5).
        let replacedArmenian = max(0, after[.latin, default: 0] - before[.latin, default: 0])
            + max(0, digitCount(edited) - digitCount(original))
        for script in Script.allCases {
            let was = before[script, default: 0]
            let now = after[script, default: 0] + (script == .armenian ? replacedArmenian : 0)
            if was >= minimumScriptLetters, Double(now) < Double(was) * minimumScriptShare { return false }
        }
        if addsNewScript(before: before, after: after) { return false }
        return keepsArmenianWords(edited: edited, original: original)
    }

    /// English words spoken inside Armenian are written in English letters (meeting-ին), so some
    /// new Latin is fine. More than that, or any other new script, means the text was translated.
    private static let maximumNewLatinShare = 0.4

    private static func addsNewScript(before: [Script: Int], after: [Script: Int]) -> Bool {
        let letters = after.values.reduce(0, +)
        for script in Script.allCases where before[script, default: 0] == 0 {
            let now = after[script, default: 0]
            guard now > allowedNewScriptLetters else { continue }
            if script != .latin || Double(now) > Double(letters) * maximumNewLatinShare { return true }
        }
        return false
    }

    /// Cleanup only removes words and adds punctuation, plus the odd fixed word. An edit that
    /// brings in many Armenian words the speaker never said is rewriting, or making up words.
    private static let allowedNewWordShare = 0.2
    private static let allowedNewWords = 2

    static func keepsArmenianWords(edited: String, original: String) -> Bool {
        let said = Set(armenianWords(in: original))
        let written = armenianWords(in: edited)
        let newWords = written.filter { !said.contains($0) }.count
        return newWords <= max(allowedNewWords, Int(Double(written.count) * allowedNewWordShare))
    }

    /// Lowercased Armenian words, without the stress, emphasis, and question marks that sit inside them.
    /// An English word with an Armenian ending (meeting-ին) is English, not a new Armenian word.
    static func armenianWords(in text: String) -> [String] {
        let marks: Set<Character> = ["\u{055B}", "\u{055C}", "\u{055E}"]
        return text.lowercased()
            .filter { !marks.contains($0) }
            .split { !($0.isLetter || $0.isNumber || $0 == "-") }
            .map(String.init)
            .filter { word in
                word.unicodeScalars.contains { (0x0531...0x0587).contains($0.value) }
                    && !word.unicodeScalars.contains { (0x0041...0x024F).contains($0.value) && $0.properties.isAlphabetic }
            }
    }

    private enum Script: CaseIterable {
        case armenian, latin, cyrillic
    }

    private static func digitCount(_ text: String) -> Int {
        text.filter(\.isNumber).count
    }

    private static func numbers(in text: String) -> [Substring] {
        text.split { !$0.isNumber }
    }

    private static func scriptCounts(_ text: String) -> [Script: Int] {
        var counts: [Script: Int] = [:]
        for scalar in text.unicodeScalars where scalar.properties.isAlphabetic {
            switch scalar.value {
            case 0x0531...0x0587: counts[.armenian, default: 0] += 1
            case 0x0041...0x024F: counts[.latin, default: 0] += 1
            case 0x0400...0x04FF: counts[.cyrillic, default: 0] += 1
            default: break
            }
        }
        return counts
    }
}
