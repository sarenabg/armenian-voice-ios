import CoreGraphics
import Foundation

enum KeyAction: Equatable {
    case character(output: String, shifted: String, caps: String)
    case shift
    case delete
    case space
    case returnKey
    case globe
    case page(String)
}

struct KeySpec: Decodable, Equatable {
    var action: KeyAction
    var label: String?
    var width: CGFloat
    var isFlexible: Bool

    private enum CodingKeys: String, CodingKey {
        case type, output, shifted, caps, to, label, width, flex
    }

    init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(), let text = try? single.decode(String.self) {
            let upper = text.uppercased()
            action = .character(output: text, shifted: upper, caps: upper)
            label = nil
            width = 1
            isFlexible = false
            return
        }

        let container = try decoder.container(keyedBy: CodingKeys.self)
        label = try container.decodeIfPresent(String.self, forKey: .label)
        width = try container.decodeIfPresent(CGFloat.self, forKey: .width) ?? 1
        isFlexible = try container.decodeIfPresent(Bool.self, forKey: .flex) ?? false

        switch try container.decodeIfPresent(String.self, forKey: .type) ?? "character" {
        case "character":
            let output = try container.decode(String.self, forKey: .output)
            let shifted = try container.decodeIfPresent(String.self, forKey: .shifted) ?? output.uppercased()
            let caps = try container.decodeIfPresent(String.self, forKey: .caps) ?? shifted
            action = .character(output: output, shifted: shifted, caps: caps)
        case "shift": action = .shift
        case "delete": action = .delete
        case "space": action = .space
        case "return": action = .returnKey
        case "globe": action = .globe
        case "page": action = .page(try container.decode(String.self, forKey: .to))
        case let other:
            throw DecodingError.dataCorruptedError(forKey: .type, in: container, debugDescription: "Unknown key type \(other)")
        }
    }
}

struct KeyboardPage: Decodable, Equatable {
    let spaceLabel: String
    let rows: [[KeySpec]]
}

struct KeyboardLayoutFile: Decodable, Equatable {
    let version: Int
    let name: String
    let defaultLetters: String
    let letterPages: [String]
    let pages: [String: KeyboardPage]

    static func load(from bundle: Bundle) throws -> KeyboardLayoutFile {
        guard let url = bundle.url(forResource: "KeyboardLayouts", withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try JSONDecoder().decode(KeyboardLayoutFile.self, from: Data(contentsOf: url))
    }
}
