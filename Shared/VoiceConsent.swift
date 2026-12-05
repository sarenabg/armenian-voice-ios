import Foundation

/// The user's permission to send their voice to third-party AI services, which App Review
/// Guideline 5.1.2(i) requires first. The app writes it and the keyboard reads it.
enum VoiceConsent {
    /// No dots: `@AppStorage` watches this key, and a dotted key would not update the screen.
    static let key = "voiceConsentVersion"
    /// Raise this when voice goes to a new service, so everyone is asked again.
    static let currentVersion = 1

    static func isGranted(in store: UserDefaults? = DictationSettings.defaults) -> Bool {
        (store?.integer(forKey: key) ?? 0) >= currentVersion
    }

    static func grant(in store: UserDefaults? = DictationSettings.defaults) {
        store?.set(currentVersion, forKey: key)
    }

    static func revoke(in store: UserDefaults? = DictationSettings.defaults) {
        store?.removeObject(forKey: key)
    }

    static let privacyPolicyURL = URL(string: "https://armenian-voice.agenticfi.wtf/privacy")
}
