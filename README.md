# Armenian Voice (iOS)

An Eastern Armenian voice keyboard for iPhone: a SwiftUI containing app plus a custom keyboard
extension. ElevenLabs Scribe v3 Live is the primary speech model and Gemini 3.5 Transcribe Live
is the fallback. Debug builds without App Attest, including the Simulator, use mock dictation.
Release builds never use mock text.

## Build and test

```bash
xcodegen generate
```

```bash
xcodebuild -project ArmenianVoice.xcodeproj -scheme ArmenianVoice -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -derivedDataPath /tmp/ArmenianVoiceBuild build
```

```bash
xcodebuild test -project ArmenianVoice.xcodeproj -scheme ArmenianVoice -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -derivedDataPath /tmp/ArmenianVoiceBuild
```

## Where things are

| Change | File |
| --- | --- |
| Keys, rows, symbols | `Keyboard/Layout/KeyboardLayouts.json` |
| First-run screens | `App/Views/OnboardingView.swift` |
| Colors, type, buttons | `App/Views/DesignSystem.swift` |
| Keyboard opening the app | `KeyboardViewController.opensContainingApp` |
| Speech models and failover | `App/Speech/`, wired in `DictationHost.makeRouter()` |
| Number and wrong-alphabet rules | `App/Speech/FinalTranscriptFilter.swift` |
| Token server (Azure) | `TokenService/`, deployed with `TokenService/scripts/deploy.sh` |
| Installing on real iPhones | `docs/DEVICE_TESTING.md` |
| Keyboard-to-app protocol | `Shared/DictationIPC.swift`, explained in `docs/HANDOFF.md` |
| Bundle IDs and App Group | `project.yml` and `Shared/AppIdentifiers.swift` |

## First-run flow

Four screens, with no account and no practice step: welcome, add the keyboard, allow the
microphone, and how to dictate. Home repeats the three how-to steps.

## Layout

Eastern Armenian Phonetic, based on Microsoft's Armenian Phonetic layout (KBDARMPH) and adapted
to four iPhone letter rows. `և` capitalizes the Eastern way: `Եվ` with Shift, `ԵՎ` with Caps Lock.

## Secrets

No provider key is in the app, the keyboard, the App Group, or this repository. Keys live in
Azure Key Vault. The app proves itself with Apple App Attest and receives a single-use token for
each speech session.

## Running your own copy

The project is set up for one developer account and one Azure service. To run your own:

1. Change `DEVELOPMENT_TEAM`, the bundle IDs, and the App Group in `project.yml` and
   `Shared/AppIdentifiers.swift`, then run `xcodegen generate`.
2. Edit the names at the top of `TokenService/scripts/deploy.sh` and run it with your own Azure
   subscription.
3. Put your ElevenLabs and Gemini keys in the Key Vault the script creates, as the secrets
   `elevenlabs-api-key` and `gemini-api-key`. Never put them in the app or this repository.
4. Set `SPEECH_TOKEN_SERVICE_URL` in `project.yml` to your service's address.

## License

MIT. See [LICENSE](LICENSE) and [docs/THIRD_PARTY_NOTICES.md](docs/THIRD_PARTY_NOTICES.md).
