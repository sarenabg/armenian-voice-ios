import UIKit

struct KeyboardTheme: Equatable {
    let characterKey: UIColor
    let characterKeyPressed: UIColor
    let functionKey: UIColor
    let functionKeyPressed: UIColor
    let text: UIColor
    let secondaryText: UIColor
    let keyShadow: UIColor
    let accent: UIColor
    let onAccent: UIColor
    let recording: UIColor
    let popup: UIColor

    static let light = KeyboardTheme(
        characterKey: .white,
        characterKeyPressed: UIColor(white: 0.84, alpha: 1),
        functionKey: UIColor(red: 0.68, green: 0.70, blue: 0.74, alpha: 1),
        functionKeyPressed: .white,
        text: .black,
        secondaryText: UIColor(white: 0.25, alpha: 1),
        keyShadow: UIColor(white: 0, alpha: 0.32),
        accent: UIColor(red: 0.102, green: 0.102, blue: 0.090, alpha: 1),
        onAccent: UIColor(red: 0.996, green: 0.996, blue: 0.941, alpha: 1),
        recording: UIColor(red: 0.102, green: 0.102, blue: 0.090, alpha: 1),
        popup: .white
    )

    static let dark = KeyboardTheme(
        characterKey: UIColor(white: 0.42, alpha: 1),
        characterKeyPressed: UIColor(white: 0.30, alpha: 1),
        functionKey: UIColor(white: 0.25, alpha: 1),
        functionKeyPressed: UIColor(white: 0.42, alpha: 1),
        text: .white,
        secondaryText: UIColor(white: 0.82, alpha: 1),
        keyShadow: UIColor(white: 0, alpha: 0.5),
        accent: UIColor(red: 0.996, green: 0.996, blue: 0.941, alpha: 1),
        onAccent: UIColor(red: 0.102, green: 0.102, blue: 0.090, alpha: 1),
        recording: UIColor(red: 0.996, green: 0.996, blue: 0.941, alpha: 1),
        popup: UIColor(white: 0.42, alpha: 1)
    )
}
