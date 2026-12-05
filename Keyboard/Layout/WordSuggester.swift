import UIKit

/// Completes the word being typed. Everything runs on the device and nothing is stored.
/// iOS has no Armenian dictionary, so Armenian uses a bundled list and English uses the system's.
final class WordSuggester {
    private enum Script {
        case armenian, latin
    }

    private let checker = UITextChecker()

    /// The letters directly before the cursor, or an empty string when there is no open word.
    static func currentWord(before text: String?) -> String {
        guard let text else { return "" }
        let tail = text.reversed().prefix { $0.isLetter || $0 == "'" || $0 == "’" }
        return String(tail.reversed())
    }

    func suggestions(for word: String, limit: Int = 2) -> [String] {
        guard !word.isEmpty, word.allSatisfy(\.isLetter), let script = Self.script(of: word) else { return [] }

        let folded = word.lowercased()
        let candidates: [String]
        switch script {
        case .armenian:
            candidates = ArmenianWords.all
        case .latin:
            let range = NSRange(location: 0, length: (word as NSString).length)
            candidates = checker.completions(forPartialWordRange: range, in: folded, language: "en_US") ?? []
        }

        var seen = Set<String>()
        return candidates
            .filter { $0.count > word.count && $0.lowercased().hasPrefix(folded) && seen.insert($0.lowercased()).inserted }
            .prefix(limit)
            .map { Self.matchCase(of: word, in: $0) }
    }

    private static func script(of word: String) -> Script? {
        let scalars = word.unicodeScalars
        if scalars.allSatisfy({ (0x0531...0x0587).contains($0.value) }) { return .armenian }
        if scalars.allSatisfy({ $0.isASCII }) { return .latin }
        return nil
    }

    private static func matchCase(of typed: String, in candidate: String) -> String {
        guard let first = typed.first, first.isUppercase else { return candidate }
        if typed.count > 1, typed.allSatisfy(\.isUppercase) {
            return candidate.map(upper).joined()
        }
        return upper(candidate.first ?? first) + candidate.dropFirst()
    }

    /// «և» has no single capital letter, so it stays lowercase.
    private static func upper(_ character: Character) -> String {
        let capital = String(character).uppercased()
        return capital.count == 1 ? capital : String(character)
    }
}
