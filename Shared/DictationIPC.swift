import Foundation

// MARK: - Messages

enum DictationCommandKind: String, Codable {
    case start, stop, cancel
}

/// Written only by the keyboard.
struct DictationCommand: Codable, Equatable {
    let id: UUID
    /// The dictation this command belongs to. For `.start`, equal to `id`.
    let dictationID: UUID
    let kind: DictationCommandKind
    let sentAt: Date

    /// A start command older than this is ignored, so a stale tap can never open the mic later.
    static let maxStartAge: TimeInterval = 10

    func isFresh(now: Date = Date()) -> Bool {
        now.timeIntervalSince(sentAt) <= Self.maxStartAge
    }
}

enum DictationPhase: String, Codable {
    case idle, connecting, recording, finalizing, finished, failed
}

enum DictationErrorCode: String, Codable {
    case microphoneDenied
    case sessionNotLive
    case audioFailed
    case interrupted
    case providersFailed
    /// Some speech came back in the wrong alphabet and was left out.
    case wrongAlphabet
}

/// Written only by the containing app.
struct DictationHostState: Codable, Equatable {
    var revision = 0
    var heartbeat = Date.distantPast
    /// True while the app holds a running audio session and can start dictating instantly.
    var isSessionLive = false
    var dictationID: UUID?
    var phase = DictationPhase.idle
    var committedText = ""
    var partialText = ""
    var providerName: String?
    var didFailOver = false
    var errorCode: DictationErrorCode?

    var transcript: String {
        switch (committedText.isEmpty, partialText.isEmpty) {
        case (false, false): return committedText + " " + partialText
        case (false, true): return committedText
        default: return partialText
        }
    }

    /// The app heartbeats every second while live. A suspended or killed app stops doing so.
    static let heartbeatTimeout: TimeInterval = 3

    func isHostAlive(now: Date = Date()) -> Bool {
        isSessionLive && now.timeIntervalSince(heartbeat) < Self.heartbeatTimeout
    }
}

/// Written only by the keyboard. Lets the app's onboarding detect Full Access.
struct KeyboardStatus: Codable, Equatable {
    var hasFullAccess: Bool
    var lastSeen: Date
}

// MARK: - Shared files

/// File-based channel in the App Group container.
///
/// Each file has exactly one writer, and writes are atomic renames. That means no file
/// locks, which matters because a suspended process holding a lock in a shared container
/// is terminated by iOS.
struct SharedChannel {
    enum File: String {
        case command = "command.json"
        case hostState = "host-state.json"
        case keyboardStatus = "keyboard-status.json"
    }

    let directory: URL

    init?(fileManager: FileManager = .default) {
        guard let container = fileManager.containerURL(
            forSecurityApplicationGroupIdentifier: AppIdentifiers.appGroup
        ) else { return nil }
        self.init(directory: container.appendingPathComponent("IPC", isDirectory: true), fileManager: fileManager)
    }

    init(directory: URL, fileManager: FileManager = .default) {
        self.directory = directory
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    func write<Value: Encodable>(_ value: Value, to file: File) throws {
        let data = try Self.encoder.encode(value)
        try data.write(
            to: directory.appendingPathComponent(file.rawValue),
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        )
    }

    func read<Value: Decodable>(_ type: Value.Type, from file: File) -> Value? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(file.rawValue)) else {
            return nil
        }
        return try? Self.decoder.decode(type, from: data)
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return decoder
    }()
}
