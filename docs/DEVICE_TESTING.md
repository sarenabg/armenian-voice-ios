# Testing on real iPhones

The Simulator cannot prove the microphone, background audio, App Attest, or live speech. Check
these on a real iPhone before publishing.

## How tokens reach the phone

```text
App ── App Attest proof ──► Azure Function ── server key ──► ElevenLabs or Gemini
App ◄───────────────────── single-use token ◄──────────────
App ── audio over WebSocket, using the token ─────────────► ElevenLabs or Gemini
```

The service refuses every token request until all of these are in place:

- `TokenService/certs/Apple_App_Attestation_Root_CA.pem`
- the `elevenlabs-api-key` secret in Key Vault
- the `gemini-api-key` secret in Key Vault, for the fallback

Limits are 200 tokens per device per day and 3,000 per day overall. Change them with the
`DEVICE_DAILY_LIMIT` and `GLOBAL_DAILY_LIMIT` app settings.

## TestFlight

1. In App Store Connect, create the app with bundle ID `com.sarenabgaryan.armenianvoice`.
2. Archive and upload from `ios/`.
3. Add testers by email or share the public TestFlight link.

## Checklist for each test iPhone

- [ ] Install, finish onboarding, and allow the microphone.
- [ ] Add the keyboard and turn on Full Access.
- [ ] Type Armenian in Notes and in Messages.
- [ ] Tap the voice button with voice mode off. The app opens. Return with `◀`, and dictation starts.
- [ ] Speak two sentences. The preview updates, and the final text appears once.
- [ ] Say a number such as «երկու հազար քսանվեց». It appears as `2026`.
- [ ] Say an English name inside an Armenian sentence. It stays in the text.
- [ ] Lock the phone, take a call, and switch apps during dictation. Nothing is inserted twice.
- [ ] Turn on Airplane Mode and dictate. A clear error appears.
- [ ] Leave voice mode idle for 5 minutes. The orange microphone dot turns off.
