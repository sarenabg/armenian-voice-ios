import Foundation
import Security

/// A 30-day pass that lets this device's keyboard request speech tokens.
///
/// App Attest does not run inside keyboards, so the app proves the device with App Attest and
/// receives this pass. It holds no provider key and works only for this device, within its
/// daily limit.
struct KeyboardPass: Codable, Sendable, Equatable {
    let value: String
    let expiresAt: Date

    func isUsable(at now: Date = Date()) -> Bool {
        expiresAt.timeIntervalSince(now) > 60
    }

    func needsRefresh(at now: Date = Date()) -> Bool {
        // Renewed early, because the keyboard cannot open the app when the pass runs out.
        expiresAt.timeIntervalSince(now) < 20 * 24 * 60 * 60
    }
}

protocol KeyboardPassStore: Sendable {
    func load() -> KeyboardPass?
    func save(_ pass: KeyboardPass)
    func clear()
}

/// Shared between the app and keyboard through the App Group's Keychain access group.
struct KeychainKeyboardPassStore: KeyboardPassStore {
    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "speech-token-service",
            kSecAttrAccount as String: "keyboard-pass",
            kSecAttrAccessGroup as String: AppIdentifiers.appGroup
        ]
    }

    func load() -> KeyboardPass? {
        var search = query
        search[kSecReturnData as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(search as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(KeyboardPass.self, from: data)
    }

    func save(_ pass: KeyboardPass) {
        guard let data = try? JSONEncoder().encode(pass) else { return }
        clear()
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }

    func clear() {
        SecItemDelete(query as CFDictionary)
    }
}

enum KeyboardPassError: Error, Equatable {
    case unavailable
    case rejected
    case serviceFailed(status: Int)
    case invalidResponse
}

/// How long the keyboard waits for a connection. The token service sleeps when idle and took
/// about 9 seconds to wake on a real dictation. Speech is held during the wait.
enum KeyboardSpeechTiming {
    /// The first try covers a slow wake. The second is shorter because the service is awake by then.
    static let tokenAttempts: [TimeInterval] = [10, 5]
    /// One provider's limit: both token tries, then opening its speech connection.
    static let providerConnectSeconds: TimeInterval = 18
    /// The whole dictation stops waiting here, even if the fallback is still connecting.
    static let giveUpSeconds: TimeInterval = 20
}

/// Exchanges the keyboard pass for a single-use speech token. Tokens stay in memory.
struct KeyboardPassTokenProvider: SpeechTokenProvider {
    let baseURL: URL
    let passes: any KeyboardPassStore
    let session: URLSession
    var attemptLimits: [TimeInterval] = KeyboardSpeechTiming.tokenAttempts
    var retryPause: Duration = .milliseconds(300)

    func token(for service: SpeechService) async throws -> SpeechToken {
        guard let pass = passes.load(), pass.isUsable() else {
            SpeechDiagnostics.record("keyboard pass missing or expired")
            throw KeyboardPassError.unavailable
        }

        var request = URLRequest(
            url: baseURL.appendingPathComponent("api").appendingPathComponent("v1/keyboard-speech-token")
        )
        request.httpMethod = "POST"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(
            withJSONObject: ["pass": pass.value, "service": service.rawValue]
        )

        let (data, response) = try await send(request, for: service)
        guard let http = response as? HTTPURLResponse else { throw KeyboardPassError.invalidResponse }
        if !(200..<300).contains(http.statusCode) {
            let code = String(decoding: data.prefix(80), as: UTF8.self)
            SpeechDiagnostics.record("\(service.rawValue) token status=\(http.statusCode) \(code)")
        }
        if http.statusCode == 401 {
            passes.clear()
            throw KeyboardPassError.rejected
        }
        guard (200..<300).contains(http.statusCode) else {
            throw KeyboardPassError.serviceFailed(status: http.statusCode)
        }
        guard let decoded = try? JSONDecoder().decode(TokenResponse.self, from: data) else {
            throw KeyboardPassError.invalidResponse
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return SpeechToken(value: decoded.token, expiresAt: formatter.date(from: decoded.expiresAt ?? ""))
    }

    /// Tries again once when the service is waking or the connection dropped. A rejected pass
    /// or a reached limit is a real answer, so those are never retried.
    private func send(_ request: URLRequest, for service: SpeechService) async throws -> (Data, URLResponse) {
        for (index, limit) in attemptLimits.enumerated() {
            let isLastAttempt = index == attemptLimits.count - 1
            SpeechDiagnostics.mark("\(service.rawValue) token requested")
            do {
                let reply = try await fetch(request, limit: limit)
                SpeechDiagnostics.mark("\(service.rawValue) token response")
                let status = (reply.1 as? HTTPURLResponse)?.statusCode ?? 0
                guard !isLastAttempt, Self.isWakingStatus(status) else { return reply }
                SpeechDiagnostics.record("\(service.rawValue) token status=\(status), trying again")
            } catch {
                try Task.checkCancellation()
                SpeechDiagnostics.record("\(service.rawValue) token network error=\((error as NSError).code)")
                guard !isLastAttempt, Self.isTemporary(error) else { throw error }
            }
            try await Task.sleep(for: retryPause)
        }
        throw KeyboardPassError.invalidResponse
    }

    private func fetch(_ request: URLRequest, limit: TimeInterval) async throws -> (Data, URLResponse) {
        let session = self.session
        return try await withThrowingTaskGroup(of: (Data, URLResponse).self) { group in
            group.addTask { try await session.data(for: request) }
            group.addTask {
                try await Task.sleep(for: .seconds(limit))
                throw URLError(.timedOut)
            }
            defer { group.cancelAll() }
            guard let reply = try await group.next() else { throw URLError(.unknown) }
            return reply
        }
    }

    private static func isWakingStatus(_ status: Int) -> Bool {
        [502, 503, 504].contains(status)
    }

    private static func isTemporary(_ error: Error) -> Bool {
        guard let code = (error as? URLError)?.code else { return false }
        return [
            .timedOut, .networkConnectionLost, .notConnectedToInternet,
            .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed
        ].contains(code)
    }

    private struct TokenResponse: Decodable {
        let token: String
        let expiresAt: String?
    }
}

/// Starts one token request at the tap, so it runs while the microphone opens.
/// A prepared token is used once, for the dictation that requested it.
actor PreparedTokenProvider: SpeechTokenProvider {
    private let base: any SpeechTokenProvider
    private var prepared: (service: SpeechService, request: Task<SpeechToken, Error>)?

    init(base: any SpeechTokenProvider) {
        self.base = base
    }

    func prepare(_ service: SpeechService) {
        prepared?.request.cancel()
        let base = self.base
        prepared = (service, Task { try await base.token(for: service) })
    }

    func discard() {
        prepared?.request.cancel()
        prepared = nil
    }

    func token(for service: SpeechService) async throws -> SpeechToken {
        guard let current = prepared, current.service == service else {
            return try await base.token(for: service)
        }
        prepared = nil
        let request = current.request
        return try await withTaskCancellationHandler {
            try await request.value
        } onCancel: {
            request.cancel()
        }
    }
}

/// The speech stack the keyboard runs by itself.
struct KeyboardSpeechBackend: Sendable {
    let passes: any KeyboardPassStore
    let tokens: PreparedTokenProvider
    let primary: ElevenLabsSpeechProvider
    let fallback: GeminiSpeechProvider
    let editor: KeyboardPassTextEditor
    let healthURL: URL
    let session: URLSession

    var isReady: Bool { passes.load()?.isUsable() == true }

    /// Wakes the token service without requesting a token or touching the microphone.
    func wakeTokenService() async {
        var request = URLRequest(url: healthURL)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        _ = try? await session.data(for: request)
    }

    static let shared: KeyboardSpeechBackend? = {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "SpeechTokenServiceURL") as? String,
              let url = URL(string: value), url.scheme == "https"
        else { return nil }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 6
        configuration.waitsForConnectivity = false
        let session = URLSession(configuration: configuration)
        // Token requests and wake-ups must outlast a sleeping service. Each token try has its
        // own shorter limit in KeyboardPassTokenProvider.
        let wakingConfiguration = URLSessionConfiguration.ephemeral
        wakingConfiguration.timeoutIntervalForRequest = KeyboardSpeechTiming.giveUpSeconds
        wakingConfiguration.waitsForConnectivity = false
        let wakingSession = URLSession(configuration: wakingConfiguration)
        let passes = KeychainKeyboardPassStore()
        let tokens = PreparedTokenProvider(
            base: KeyboardPassTokenProvider(baseURL: url, passes: passes, session: wakingSession)
        )
        let sockets = URLSessionSpeechSocketFactory()
        return KeyboardSpeechBackend(
            passes: passes,
            tokens: tokens,
            primary: ElevenLabsSpeechProvider(tokens: tokens, sockets: sockets),
            fallback: GeminiSpeechProvider(tokens: tokens, sockets: sockets),
            editor: KeyboardPassTextEditor(baseURL: url, passes: passes, session: session),
            healthURL: url.appendingPathComponent("api").appendingPathComponent("health"),
            session: wakingSession
        )
    }()
}
