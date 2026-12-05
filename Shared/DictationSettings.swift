import Foundation

/// How much punctuation dictated text keeps.
enum PunctuationStyle: String, CaseIterable, Sendable {
    case full
    /// No punctuation, no sentence endings, and no capital letters.
    case light
    /// AI turns what was said into a short, well-written version. Needs AI editing.
    case rewrite

    /// Rewrite sends the text to the AI, so it only works with AI editing on.
    var needsAIEditing: Bool { self == .rewrite }

    /// Written inside an Armenian word, so removing them must not split the word.
    private static let insideWordMarks: Set<Character> = ["՞", "՛", "՜", "՚"]
    /// Kept between digits, as in 10:30 and 1,5.
    private static let numberSeparators: Set<Character> = [".", ",", ":", "։"]
    /// Kept inside a word, as in 15-ին and iPhone-ը.
    private static let wordJoiners: Set<Character> = ["-", "֊", "'", "’"]
    /// Symbols that carry meaning, as in 20% and email addresses.
    private static let keptSymbols: Set<Character> = ["%", "#", "@", "&", "/", "_"]

    func apply(to text: String) -> String {
        guard self == .light else { return text }

        let characters = Array(text)
        var output = ""
        for (index, character) in characters.enumerated() {
            if character.isWhitespace {
                if let last = output.last, !last.isWhitespace { output.append(character) }
            } else if !character.isPunctuation || Self.isKept(characters, index) {
                output.append(character)
            } else if !Self.insideWordMarks.contains(character),
                      index + 1 < characters.count,
                      Self.isWordCharacter(characters[index + 1]),
                      let last = output.last, !last.isWhitespace {
                // "բարև։ինչպես" must not become one word.
                output.append(" ")
            }
        }
        return output.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func isKept(_ characters: [Character], _ index: Int) -> Bool {
        let character = characters[index]
        if keptSymbols.contains(character) { return true }
        guard index > 0, index + 1 < characters.count else { return false }
        let before = characters[index - 1]
        let after = characters[index + 1]
        if numberSeparators.contains(character), before.isNumber, after.isNumber { return true }
        if wordJoiners.contains(character) { return isWordCharacter(before) && isWordCharacter(after) }
        // Web addresses, as in google.com.
        return character == "." && before.isASCII && before.isLetter && after.isASCII && after.isLetter
    }

    private static func isWordCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber
    }
}

/// The user's text settings. The app writes them and the keyboard reads them.
struct DictationSettings: Sendable, Equatable {
    static let aiEditingKey = "editing.aiEnabled"
    static let punctuationKey = "editing.punctuation"
    static var defaults: UserDefaults? { UserDefaults(suiteName: AppIdentifiers.appGroup) }

    /// Off by default, because it sends the finished text to another service.
    var usesAIEditing = false
    var punctuation = PunctuationStyle.full

    static func load(from store: UserDefaults? = defaults) -> DictationSettings {
        DictationSettings(
            usesAIEditing: store?.bool(forKey: aiEditingKey) ?? false,
            punctuation: store?.string(forKey: punctuationKey).flatMap(PunctuationStyle.init) ?? .full
        )
    }
}
