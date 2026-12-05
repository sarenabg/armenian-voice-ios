import CryptoKit
import DeviceCheck
import Foundation
import OSLog
import Security

/// The device's App Attest functions, separated so tests can run without a real device.
protocol AppAttestDevice: Sendable {
    var isSupported: Bool { get }
    func generateKey() async throws -> String
    func attestKey(_ keyID: String, clientDataHash: Data) async throws -> Data
    func generateAssertion(_ keyID: String, clientDataHash: Data) async throws -> Data
}

struct SystemAppAttestDevice: AppAttestDevice {
    var isSupported: Bool { DCAppAttestService.shared.isSupported }

    func generateKey() async throws -> String {
        try await DCAppAttestService.shared.generateKey()
    }

    func attestKey(_ keyID: String, clientDataHash: Data) async throws -> Data {
        try await DCAppAttestService.shared.attestKey(keyID, clientDataHash: clientDataHash)
    }

    func generateAssertion(_ keyID: String, clientDataHash: Data) async throws -> Data {
        try await DCAppAttestService.shared.generateAssertion(keyID, clientDataHash: clientDataHash)
    }
}

/// Remembers which App Attest key this install has registered.
protocol AttestedKeyStore: Sendable {
    func load() -> String?
    func save(_ keyID: String)
    func clear()
}

/// Stored in the app's own Keychain, which the keyboard extension cannot read.
struct KeychainAttestedKeyStore: AttestedKeyStore {
    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "speech-token-service",
            kSecAttrAccount as String: "app-attest-key"
        ]
    }

    func load() -> String? {
        var search = query
        search[kSecReturnData as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(search as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func save(_ keyID: String) {
        clear()
        var item = query
        item[kSecValueData as String] = Data(keyID.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }

    func clear() {
        SecItemDelete(query as CFDictionary)
    }
}

enum SpeechTokenError: Error, Equatable {
    case attestationUnsupported
    case rejected(status: Int, code: String)
    case invalidResponse
}

/// Gets single-use speech tokens from our server, proving with App Attest that the request
/// comes from a genuine copy of this app. Tokens are returned to the caller and never stored.
actor AppAttestTokenProvider: SpeechTokenProvider {
    private let baseURL: URL
    private let device: any AppAttestDevice
    private let keys: any AttestedKeyStore
    private let session: URLSession
    private var attesting: Task<String, Error>?

    init(
        baseURL: URL,
        device: any AppAttestDevice = SystemAppAttestDevice(),
        keys: any AttestedKeyStore = KeychainAttestedKeyStore(),
        session: URLSession? = nil
    ) {
        self.baseURL = baseURL
        self.device = device
        self.keys = keys
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 2.5
            configuration.waitsForConnectivity = false
            self.session = URLSession(configuration: configuration)
        }
    }

    /// Registers the device ahead of time, so the first dictation fits the connect budget.
    func prepare() async {
        _ = try? await attestedKey()
    }

    func token(for service: SpeechService) async throws -> SpeechToken {
        do {
            return try await requestToken(service, keyID: attestedKey())
        } catch SpeechTokenError.rejected(let status, let code)
            where status == 401 && (code == "unknown_device" || code == "assertion_rejected") {
            keys.clear()
            return try await requestToken(service, keyID: attestedKey())
        }
    }

    /// Proves this device with App Attest and returns a pass the keyboard can use by itself.
    func keyboardPass() async throws -> KeyboardPass {
        do {
            return try await requestKeyboardPass(keyID: attestedKey())
        } catch SpeechTokenError.rejected(let status, let code)
            where status == 401 && (code == "unknown_device" || code == "assertion_rejected") {
            keys.clear()
            return try await requestKeyboardPass(keyID: attestedKey())
        }
    }

    private func requestKeyboardPass(keyID: String) async throws -> KeyboardPass {
        let challenge = try await fetchChallenge()
        let clientData = try JSONSerialization.data(
            withJSONObject: ["challenge": challenge, "service": "keyboardPass"],
            options: [.sortedKeys]
        )
        let hash = Data(SHA256.hash(data: clientData))
        let assertion: Data
        do {
            assertion = try await device.generateAssertion(keyID, clientDataHash: hash)
        } catch let error as DCError where error.code == .invalidKey {
            throw SpeechTokenError.rejected(status: 401, code: "unknown_device")
        }
        let response: PassResponse = try await post("v1/keyboard-pass", body: [
            "keyId": keyID,
            "assertion": assertion.base64EncodedString(),
            "clientData": clientData.base64EncodedString()
        ])
        guard let expiresAt = ISO8601DateFormatter.fractional.date(from: response.expiresAt) else {
            throw SpeechTokenError.invalidResponse
        }
        return KeyboardPass(value: response.pass, expiresAt: expiresAt)
    }

    private func attestedKey() async throws -> String {
        guard device.isSupported else { throw SpeechTokenError.attestationUnsupported }
        if let saved = keys.load() { return saved }
        if let attesting { return try await attesting.value }

        let task = Task { [device, keys] in
            let keyID = try await device.generateKey()
            let challenge = try await self.fetchChallenge()
            let hash = Data(SHA256.hash(data: Data(challenge.utf8)))
            let attestation = try await device.attestKey(keyID, clientDataHash: hash)
            let _: AttestResponse = try await self.post("v1/attest", body: [
                "keyId": keyID,
                "attestation": attestation.base64EncodedString(),
                "challenge": challenge
            ])
            keys.save(keyID)
            return keyID
        }
        attesting = task
        defer { attesting = nil }
        return try await task.value
    }

    private func requestToken(_ service: SpeechService, keyID: String) async throws -> SpeechToken {
        let challenge = try await fetchChallenge()
        let clientData = try JSONSerialization.data(
            withJSONObject: ["challenge": challenge, "service": service.rawValue],
            options: [.sortedKeys]
        )
        let hash = Data(SHA256.hash(data: clientData))
        let assertion: Data
        do {
            assertion = try await device.generateAssertion(keyID, clientDataHash: hash)
        } catch let error as DCError where error.code == .invalidKey {
            throw SpeechTokenError.rejected(status: 401, code: "unknown_device")
        }

        let response: TokenResponse = try await post("v1/speech-token", body: [
            "keyId": keyID,
            "assertion": assertion.base64EncodedString(),
            "clientData": clientData.base64EncodedString()
        ])
        return SpeechToken(
            value: response.token,
            expiresAt: ISO8601DateFormatter.fractional.date(from: response.expiresAt ?? "")
        )
    }

    private func fetchChallenge() async throws -> String {
        let response: ChallengeResponse = try await post("v1/challenge", body: [:])
        return response.challenge
    }

    private func post<Response: Decodable>(_ path: String, body: [String: String]) async throws -> Response {
        var request = URLRequest(url: baseURL.appendingPathComponent("api").appendingPathComponent(path))
        request.httpMethod = "POST"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, urlResponse) = try await session.data(for: request)
        guard let http = urlResponse as? HTTPURLResponse else { throw SpeechTokenError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            let failure = try? JSONDecoder().decode(ErrorResponse.self, from: data)
            throw SpeechTokenError.rejected(status: http.statusCode, code: failure?.error ?? "unknown")
        }
        guard let decoded = try? JSONDecoder().decode(Response.self, from: data) else {
            throw SpeechTokenError.invalidResponse
        }
        return decoded
    }

    private struct ChallengeResponse: Decodable { let challenge: String }
    private struct AttestResponse: Decodable { let ok: Bool }
    private struct TokenResponse: Decodable { let token: String; let expiresAt: String? }
    private struct PassResponse: Decodable { let pass: String; let expiresAt: String }
    private struct ErrorResponse: Decodable { let error: String }
}

private extension ISO8601DateFormatter {
    static var fractional: ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }
}

/// The real speech stack, available when the build has a token service and the device
/// supports App Attest. The Simulator does not, so it keeps using mock dictation.
struct SpeechBackend: Sendable {
    let tokens: AppAttestTokenProvider
    let primary: ElevenLabsSpeechProvider
    let fallback: GeminiSpeechProvider

    static let shared: SpeechBackend? = {
        let log = Logger(subsystem: "com.sarenabgaryan.armenianvoice", category: "speech")
        guard SystemAppAttestDevice().isSupported else {
            log.error("Speech backend unavailable: App Attest is not supported")
            return nil
        }
        guard let value = Bundle.main.object(forInfoDictionaryKey: "SpeechTokenServiceURL") as? String,
              let url = URL(string: value), url.scheme == "https"
        else {
            log.error("Speech backend unavailable: token service URL is missing or invalid")
            return nil
        }
        let tokens = AppAttestTokenProvider(baseURL: url)
        let sockets = URLSessionSpeechSocketFactory()
        return SpeechBackend(
            tokens: tokens,
            primary: ElevenLabsSpeechProvider(tokens: tokens, sockets: sockets),
            fallback: GeminiSpeechProvider(tokens: tokens, sockets: sockets)
        )
    }()
}

/// Used by release builds with no real backend, so testers can never receive mock text.
struct UnavailableSpeechProvider: SpeechProvider {
    let name = "Unavailable"

    func stream(
        audio: AsyncStream<PCMAudioChunk>,
        configuration: SpeechConfiguration
    ) -> AsyncThrowingStream<SpeechEvent, Error> {
        AsyncThrowingStream { $0.finish(throwing: SpeechProviderError.connectionFailed(provider: name)) }
    }
}
