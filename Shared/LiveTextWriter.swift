import Foundation

/// The small part of `UITextDocumentProxy` that live dictation needs.
protocol LiveTextTarget {
    var contextBeforeCursor: String? { get }
    func insert(_ text: String)
    func deleteBackward()
}

/// Streams a changing transcript into a text field with minimal edits.
///
/// If the user moves the cursor or edits during dictation, the writer stops rewriting
/// text, because a delete would then remove the user's own words. It appends what is
/// missing when dictation finishes.
final class LiveTextWriter {
    private var rendered = ""
    private var leading = ""
    private var isDetached = false
    private var mismatchCount = 0

    /// `textDocumentProxy` context can lag briefly after an insert, so one mismatch is tolerated.
    private let allowedMismatches = 1

    func begin(contextBefore: String?) {
        rendered = ""
        isDetached = false
        mismatchCount = 0
        if let last = contextBefore?.last, !last.isWhitespace {
            leading = " "
        } else {
            leading = ""
        }
    }

    func update(to transcript: String, target: LiveTextTarget) {
        guard !transcript.isEmpty, !isDetached else { return }
        guard anchorMatches(target) else {
            mismatchCount += 1
            if mismatchCount > allowedMismatches { isDetached = true }
            return
        }
        mismatchCount = 0
        apply(leading + transcript, target: target)
    }

    func finish(with transcript: String, target: LiveTextTarget) {
        guard !transcript.isEmpty else { return }
        let desired = leading + transcript + " "
        if !isDetached, anchorMatches(target) {
            apply(desired, target: target)
        } else {
            let shared = Self.commonPrefixCount(rendered, desired)
            let remainder = String(desired.dropFirst(shared))
            if !remainder.isEmpty { target.insert(remainder) }
            rendered = desired
        }
    }

    /// Removes what dictation wrote, for the cancel button. If the user edited the field
    /// meanwhile, the text stays, because a delete could remove their own words.
    func discard(target: LiveTextTarget) {
        defer { rendered = "" }
        guard !isDetached, !rendered.isEmpty, anchorMatches(target) else { return }
        for _ in 0..<rendered.count { target.deleteBackward() }
    }

    private func anchorMatches(_ target: LiveTextTarget) -> Bool {
        guard !rendered.isEmpty else { return true }
        guard let context = target.contextBeforeCursor else { return false }
        let overlap = min(context.count, rendered.count)
        return overlap > 0 && context.suffix(overlap) == rendered.suffix(overlap)
    }

    private func apply(_ desired: String, target: LiveTextTarget) {
        let shared = Self.commonPrefixCount(rendered, desired)
        for _ in 0..<(rendered.count - shared) { target.deleteBackward() }
        let addition = String(desired.dropFirst(shared))
        if !addition.isEmpty { target.insert(addition) }
        rendered = desired
    }

    static func commonPrefixCount(_ lhs: String, _ rhs: String) -> Int {
        var count = 0
        for (left, right) in zip(lhs, rhs) {
            guard left == right else { break }
            count += 1
        }
        return count
    }
}
