# Testing on real iPhones

The Simulator cannot prove the microphone, background audio, App Attest, or live speech. Check
these on a real iPhone before publishing.

## How tokens reach the phone

```text
App ── App Attest proof ──► Azure Function ── server key ──► ElevenLabs or Gemini
App ◄───────────────────── single-use token ◄──────────────
App ── audio over WebSocket, using the token ─────────────► ElevenLabs or Gemini

App ── App Attest proof ──► Azure Function ── 24-hour device pass ──► Keyboard
Keyboard ── pass ─────────► Azure Function ── single-use token ─────► Keyboard
Keyboard ── audio over WebSocket, using the token ──────────────────► ElevenLabs or Gemini
```

The service refuses token requests until the Apple certificate is in
`TokenService/certs/Apple_App_Attestation_Root_CA.pem`. Each provider also needs its Key Vault
secret: `elevenlabs-api-key` for the primary and `gemini-api-key` for the fallback. If the primary
secret is missing, dictation fails over to Gemini.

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
- [ ] Open the app once, then tap the voice button in Notes. Dictation starts with no app switch.
- [ ] Remove Full Access or the microphone permission. The keyboard explains what is needed.
- [ ] If in-keyboard capture is blocked, the app opens. Return with `◀`, and dictation starts.
- [ ] Speak two sentences. The preview updates, and the final text appears once.
- [ ] Say a number such as «երկու հազար քսանվեց». It appears as `2026`.
- [ ] Say an English name inside an Armenian sentence. It stays in the text.
- [ ] Lock the phone, take a call, and switch apps during dictation. Nothing is inserted twice.
- [ ] Turn on Airplane Mode and dictate. A clear error appears.
- [ ] Leave voice mode idle for 5 minutes. The orange microphone dot turns off.
