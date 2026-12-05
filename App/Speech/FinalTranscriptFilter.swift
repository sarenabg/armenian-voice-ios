import Foundation

enum FinalTranscriptDecision: Sendable, Equatable {
    case accept(String)
    /// Armenian speech came back in the wrong alphabet. It must not be inserted silently.
    case wrongAlphabet
}

/// Cleans final text. Partials never pass through here, because they are only a preview.
enum FinalTranscriptFilter {
    static func process(_ text: String) -> FinalTranscriptDecision {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .accept("") }
        if ScriptCheck.isWrongAlphabet(trimmed) { return .wrongAlphabet }
        return .accept(ArmenianNumberNormalizer.normalize(trimmed))
    }
}

enum ScriptCheck {
    /// True when a final that should be Armenian came back mostly in another alphabet.
    ///
    /// Dictation is Armenian only. One Latin word alone ("OK", "iPhone") and English words or
    /// names inside Armenian text still pass. Text that is mainly Russian never does.
    static func isWrongAlphabet(_ text: String) -> Bool {
        var armenian = 0
        var cyrillic = 0
        var latin = 0
        for scalar in text.unicodeScalars {
            if isArmenianLetter(scalar) {
                armenian += 1
            } else if isCyrillicLetter(scalar) {
                cyrillic += 1
            } else if isLatinLetter(scalar) {
                latin += 1
            }
        }
        if cyrillic > armenian { return true }
        guard latin > 0 else { return false }

        let latinWords = text.split(whereSeparator: \.isWhitespace).filter { word in
            word.unicodeScalars.contains(where: isLatinLetter)
                && !word.unicodeScalars.contains { isArmenianLetter($0) || isCyrillicLetter($0) }
        }
        let native = armenian + cyrillic
        return native == 0
            ? latinWords.count >= 2
            : Double(latin) / Double(native + latin) > 0.7 && latinWords.count >= 4
    }

    private static func isArmenianLetter(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0531...0x0556, 0x0561...0x0587, 0xFB13...0xFB17: return true
        default: return false
        }
    }

    private static func isCyrillicLetter(_ scalar: Unicode.Scalar) -> Bool {
        (0x0400...0x04FF).contains(scalar.value)
    }

    private static func isLatinLetter(_ scalar: Unicode.Scalar) -> Bool {
        (0x0041...0x024F).contains(scalar.value) && scalar.properties.isAlphabetic
    }
}

/// Converts spelled-out Eastern Armenian cardinal numbers to digits.
///
/// It is deliberately cautious:
/// - A lone «մեկ» stays a word, because it often means "a" or "once" («մեկ անգամ»).
/// - Adjacent numbers that do not form one value stay words («երկու երեք օր», "two or three days").
/// - Inflected or hyphenated forms («երկուսը», «մեկ-մեկ») are not touched.
enum ArmenianNumberNormalizer {
    private static let units = [
        "մեկ": 1, "երկու": 2, "երեք": 3, "չորս": 4, "հինգ": 5,
        "վեց": 6, "յոթ": 7, "ութ": 8, "ինը": 9
    ]
    private static let tens = [
        "քսան": 20, "երեսուն": 30, "քառասուն": 40, "հիսուն": 50,
        "վաթսուն": 60, "յոթանասուն": 70, "ութսուն": 80, "իննսուն": 90
    ]
    private static let scales = ["հազար": 1_000, "միլիոն": 1_000_000, "միլիարդ": 1_000_000_000]
    private static let hundred = "հարյուր"
    private static let zero = "զրո"
    /// The joining form of ten, as in «տասն հինգ».
    private static let tenJoiner = "տասն"

    /// Single-word values: 10, the teens, and joined tens such as «քսանհինգ».
    private static let joined: [String: Int] = {
        var values = ["տասը": 10]
        for (unit, value) in units {
            values[tenJoiner + unit] = 10 + value
            for (ten, tenValue) in tens { values[ten + unit] = tenValue + value }
        }
        return values
    }()

    private static func isNumberWord(_ word: String) -> Bool {
        units[word] != nil || tens[word] != nil || scales[word] != nil || joined[word] != nil
            || word == hundred || word == zero || word == tenJoiner
    }

    static func normalize(_ text: String) -> String {
        let segments = tokenize(text)
        var output = ""
        var index = 0

        while index < segments.count {
            let segment = segments[index]
            guard segment.isWord, isNumberWord(segment.text.lowercased()) else {
                output += segment.text
                index += 1
                continue
            }

            // A run of number words separated only by single spaces.
            var words = [segment.text.lowercased()]
            var end = index
            while end + 2 < segments.count,
                  segments[end + 1].text == " ",
                  segments[end + 2].isWord,
                  isNumberWord(segments[end + 2].text.lowercased()) {
                words.append(segments[end + 2].text.lowercased())
                end += 2
            }

            if words != ["մեկ"], let value = parse(words) {
                output += String(value)
            } else {
                output += segments[index...end].map(\.text).joined()
            }
            index = end + 1
        }
        return output
    }

    /// The value of `words`, or nil unless they form exactly one well-formed number.
    private static func parse(_ words: [String]) -> Int? {
        if words == [zero] { return 0 }
        var index = 0
        var total = 0
        var lastScale = Int.max

        while index < words.count {
            let group = parseGroup(words, from: index)
            let next = group?.next ?? index
            if next < words.count, let scale = scales[words[next]], scale < lastScale {
                total += (group?.value ?? 1) * scale
                lastScale = scale
                index = next + 1
            } else if let group {
                total += group.value
                index = group.next
                break
            } else {
                return nil
            }
        }
        return index == words.count ? total : nil
    }

    /// A value below one thousand.
    private static func parseGroup(_ words: [String], from start: Int) -> (value: Int, next: Int)? {
        var value = 0
        var index = start

        if words[index] == hundred {
            value = 100
            index += 1
        } else if let unit = units[words[index]], index + 1 < words.count, words[index + 1] == hundred {
            value = unit * 100
            index += 2
        }

        if index < words.count, let rest = parseBelowHundred(words, from: index) {
            value += rest.value
            index = rest.next
        }
        return index > start ? (value, index) : nil
    }

    private static func parseBelowHundred(_ words: [String], from index: Int) -> (value: Int, next: Int)? {
        let word = words[index]
        if let value = joined[word] { return (value, index + 1) }
        if word == tenJoiner {
            guard index + 1 < words.count, let unit = units[words[index + 1]] else { return nil }
            return (10 + unit, index + 2)
        }
        if let ten = tens[word] {
            if index + 1 < words.count, let unit = units[words[index + 1]] {
                return (ten + unit, index + 2)
            }
            return (ten, index + 1)
        }
        if let unit = units[word] { return (unit, index + 1) }
        return nil
    }

    private struct Segment {
        var text: String
        var isWord: Bool
    }

    /// Splits text into words and separators. Armenian stress and question marks and hyphens
    /// stay inside a word, so «երկու՞» and «մեկ-մեկ» are not read as plain numbers.
    private static func tokenize(_ text: String) -> [Segment] {
        var segments: [Segment] = []
        for character in text {
            let isWordCharacter = character.isLetter || character.isNumber || "՛՜՞-".contains(character)
            if let last = segments.last, last.isWord == isWordCharacter {
                segments[segments.count - 1].text.append(character)
            } else {
                segments.append(Segment(text: String(character), isWord: isWordCharacter))
            }
        }
        return segments
    }
}
