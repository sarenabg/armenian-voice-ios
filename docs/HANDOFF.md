# Keyboard-to-app dictation handoff

## What Apple's rules require

| Fact | Source |
| --- | --- |
| Custom keyboards have no microphone access. | [Custom Keyboard guide](https://developer.apple.com/library/archive/documentation/General/Conceptual/ExtensibilityPG/CustomKeyboard.html) (archived, last updated 2017) |
| The shared container and network need Full Access (`RequestsOpenAccess`). | Same guide |
| Keyboards must work without Full Access, must offer a next-keyboard control, and must not "Launch other apps besides Settings". | [App Review Guideline 4.4.1](https://developer.apple.com/app-store/review/guidelines/) |
| `NSExtensionContext.open` is supported by the Today and iMessage extension points. Keyboards are not listed. | [`open(_:completionHandler:)`](https://developer.apple.com/documentation/foundation/nsextensioncontext/open(_:completionhandler:)) |
| Continuing to record in the background needs the `audio` background mode. | [`AVAudioSession.Category.record`](https://developer.apple.com/documentation/avfaudio/avaudiosession/category-swift.struct/record) |
| Darwin notifications are system-wide, and the receiver's main run loop must be running. | [`CFNotificationCenterGetDarwinNotifyCenter`](https://developer.apple.com/documentation/corefoundation/cfnotificationcentergetdarwinnotifycenter()) |

Not confirmed from Apple's docs: whether a suspended app can *start* recording from the
background. The design assumes it cannot and always starts the audio session in the foreground.

## Design

The app owns the microphone. The keyboard only sends commands and writes text.

```text
Keyboard extension                        Containing app
------------------                        --------------
tap mic
write command.json  ───────────────────►  read command
post ".command" Darwin signal             gate opens, PCM flows to SpeechRouter
                                                  │
insert text with textDocumentProxy  ◄───  write host-state.json
on each ".state" Darwin signal            post ".state" Darwin signal
```

- **Live session.** The user starts it in the foreground. The audio engine keeps running in the
  background through the `audio` mode, so later dictations start instantly. Audio is discarded
  unless a dictation is active, and the mic turns off after 5 idle minutes. The orange
  microphone indicator stays on during a live session, so the product should explain this.
- **Files.** Each file in the App Group has one writer and is replaced by an atomic rename.
  There are no file locks, because a suspended process holding one can be killed by iOS.
- **Signals.** Darwin notifications carry no data, so they only mean "read the file". The
  keyboard also polls every 250 ms during a dictation in case a signal is missed.
- **Liveness.** The app writes a heartbeat every second. If it is more than 3 seconds old, the
  keyboard treats the app as unavailable.
- **Safety.** Start commands expire after 10 seconds, so an old tap can never open the mic later.
- **Text.** Only final text is inserted through `textDocumentProxy`. Partials appear in the
  keyboard panel as a preview. If the user moves the cursor or edits during dictation, the
  keyboard stops rewriting and only appends what is missing.

## When no live session exists

1. The keyboard saves a pending start and opens `armenianvoice://dictate?id=…` through the
   responder chain, falling back to `extensionContext.open`.
2. The app starts the live session and shows a screen telling the user how to go back. iOS has
   no public API to return to the previous app, so the user taps `◀` or swipes the home bar.
3. When the keyboard reappears within 20 seconds, it starts dictating by itself, so the text
   lands in the field the user was in.
4. If the app cannot be opened, the keyboard asks the user to open it themselves.

**App Review risk.** The responder-chain call is undocumented and conflicts with Guideline
4.4.1. It works on the Simulator and has not been tested on a device or in review. To remove
it, set `KeyboardViewController.opensContainingApp` to `false`.

## Provider requirement

`SpeechEvent.final` must report where the utterance ends in the audio timeline (`audioEnd`).
Failover uses it to replay only speech that is not yet committed. Neither live API returns a
per-final timestamp here, so both adapters report the audio sent so far. ElevenLabs uses manual
commit, so its one final covers everything sent. The router keeps up to 10 minutes of audio for
replay, and dictation stops itself at 9.5 minutes to stay inside Gemini's session cap.
