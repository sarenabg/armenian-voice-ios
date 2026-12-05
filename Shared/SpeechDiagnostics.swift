import Foundation

/// A short, debug-only record of why dictation failed, shared by the keyboard and the app.
/// It holds step names and service errors, never audio, transcripts, passes, or tokens.
enum SpeechDiagnostics {
    private static let maxLines = 60
    private static let timeline = Timeline()

    /// Starts timing a dictation at the moment of the tap.
    static func beginTimeline() {
        timeline.reset()
        record("--- tap")
    }

    /// Records one startup step, in milliseconds since the tap.
    static func mark(_ step: String) {
        guard let elapsed = timeline.elapsedMilliseconds else { return }
        record("+\(elapsed)ms \(step)")
    }

    private final class Timeline: @unchecked Sendable {
        private let lock = NSLock()
        private var start: TimeInterval?

        func reset() {
            lock.lock()
            start = ProcessInfo.processInfo.systemUptime
            lock.unlock()
        }

        var elapsedMilliseconds: Int? {
            lock.lock()
            defer { lock.unlock() }
            return start.map { Int((ProcessInfo.processInfo.systemUptime - $0) * 1000) }
        }
    }

    /// In Library/Caches, the only shared folder a development Mac can copy from the iPhone.
    private static var cachesURL: URL? {
        guard let container = FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: AppIdentifiers.appGroup) else { return nil }
        let caches = container.appendingPathComponent("Library/Caches", isDirectory: true)
        try? FileManager.default.createDirectory(at: caches, withIntermediateDirectories: true)
        return caches
    }

    private static var fileURL: URL? {
        cachesURL?.appendingPathComponent("speech-diagnostics.log")
    }

    /// Debug builds only: keeps the last dictation's text before and after AI editing, so a bad
    /// edit can be checked. Release builds never store dictated text.
    static func recordLastDictation(dictated: String, edited: String?, outcome: String) {
        #if DEBUG
        guard let url = cachesURL?.appendingPathComponent("last-dictation.json") else { return }
        let record: [String: String] = [
            "time": Date().formatted(.iso8601),
            "dictated": dictated,
            "edited": edited ?? "",
            "outcome": outcome
        ]
        if let data = try? JSONSerialization.data(withJSONObject: record, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: url, options: .atomic)
        }
        #endif
    }

    static func record(_ message: String) {
        #if DEBUG
        guard let fileURL else { return }
        let time = Date().formatted(.iso8601.time(includingFractionalSeconds: false))
        let line = "\(time) \(redact(message))"
        let lines = (recent() + [line]).suffix(maxLines)
        try? lines.joined(separator: "\n").write(to: fileURL, atomically: true, encoding: .utf8)
        #endif
    }

    static func recent() -> [String] {
        guard let fileURL, let text = try? String(contentsOf: fileURL, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").map(String.init)
    }

    static func redact(_ message: String) -> String {
        let flat = message.replacingOccurrences(of: "\n", with: " ")
        let clean = flat.replacingOccurrences(
            of: #"(auth_tokens/|access_token=|token=)[^\s&"']+"#,
            with: "$1[hidden]",
            options: .regularExpression
        )
        return String(clean.prefix(240))
    }
}
