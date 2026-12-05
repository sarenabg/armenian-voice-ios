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

/// Written only by the keyboard, just before it opens the app to turn on voice mode.
/// The app starts the microphone only for a link that matches it, so a link opened by
/// another app or a web page can never turn the microphone on.
struct DictationOpenRequest: Codable, Equatable {
    let id: UUID
    let sentAt: Date

    /// Long enough for a cold launch of the app. The ID is what proves the tap.
    static let maxAge: TimeInterval = 30
    /// How long the app offers voice mode after the keyboard asked the user to open it.
    static let voiceModeOfferAge: TimeInterval = 120

    func authorizes(_ requestID: UUID, now: Date = Date()) -> Bool {
        id == requestID && abs(now.timeIntervalSince(sentAt)) <= Self.maxAge
    }

    func isRecent(now: Date = Date()) -> Bool {
        abs(now.timeIntervalSince(sentAt)) <= Self.voiceModeOfferAge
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
        case openRequest = "open-request.json"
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
