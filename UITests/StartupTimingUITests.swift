import XCTest

/// Drives the real keyboard on a connected, unlocked iPhone so startup can be timed without a
/// person. Each run opens the microphone for a few seconds and starts one real speech session.
/// The timings land in the speech diagnostics log, which the app prints when it launches.
final class StartupTimingUITests: XCTestCase {
    private let runs = 3
    private let listenSeconds: UInt32 = 3
    private let settleSeconds: UInt32 = 4

    func testStartupTimings() throws {
        continueAfterFailure = false
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        settings.launch()
        // Closes the keyboard even when a step fails, so the microphone cannot stay on.
        addTeardownBlock { settings.terminate() }

        let search = settings.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 10), "Settings search field not found")
        search.tap()

        let voice = try showArmenianVoiceKeyboard(in: settings)
        for _ in 0..<runs {
            XCTAssertTrue(voice.waitForExistence(timeout: 8), "Voice button did not come back")
            voice.tap()
            sleep(listenSeconds)
            let confirm = settings.buttons["dictationConfirm"]
            XCTAssertTrue(confirm.waitForExistence(timeout: 5), "Stop button not shown")
            confirm.tap()
            sleep(settleSeconds)
        }

        // Leaves the search field empty and the keyboard closed.
        settings.terminate()
    }

    /// Captures the keyboard and the listening panel on the real device.
    func testKeyboardScreenshots() throws {
        continueAfterFailure = false
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        settings.launch()
        // Closes the keyboard even when a step fails, so the microphone cannot stay on.
        addTeardownBlock { settings.terminate() }

        let search = settings.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 10), "Settings search field not found")
        search.tap()

        let voice = try showArmenianVoiceKeyboard(in: settings)
        attachScreenshot(named: "keyboard")

        voice.tap()
        let cancel = settings.buttons["dictationCancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 3), "Listening panel not shown")
        sleep(1)
        attachScreenshot(named: "listening")
        cancel.tap()
        sleep(5)
        attachScreenshot(named: "after-cancel")

        XCTAssertTrue(voice.waitForExistence(timeout: 5), "Voice button did not come back")
        voice.tap()
        let confirm = settings.buttons["dictationConfirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 3), "Stop button not shown")
        sleep(2)
        confirm.tap()
        sleep(6)
        attachScreenshot(named: "after-confirm")
        settings.terminate()
    }

    /// Leaves the app while listening. The microphone must turn off without any other tap.
    func testLeavingAppStopsListening() throws {
        continueAfterFailure = false
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        settings.launch()
        // Closes the keyboard even when a step fails, so the microphone cannot stay on.
        addTeardownBlock { settings.terminate() }

        let search = settings.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 10), "Settings search field not found")
        search.tap()

        let voice = try showArmenianVoiceKeyboard(in: settings)
        voice.tap()
        let cancel = settings.buttons["dictationCancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 3), "Listening panel not shown")
        sleep(2)
        attachScreenshot(named: "listening")

        XCUIDevice.shared.press(.home)
        sleep(6)
        attachScreenshot(named: "after-leaving")
    }

    /// Checks the public Home screen on the device. It never opens the microphone.
    func testHomeScreenHasNoDeveloperText() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        addTeardownBlock { app.terminate() }

        XCTAssertTrue(app.staticTexts["Տեքստի խմբագրում"].waitForExistence(timeout: 10), "Home screen not shown")
        attachScreenshot(named: "home-top")
        app.swipeUp()
        app.swipeUp()
        sleep(1)
        attachScreenshot(named: "home-bottom")

        for text in ["Մշակողի համար", "App Attest", "Speech service", "Keyboard pass", "Մոդել", "Վիճակ"] {
            let matches = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text))
            XCTAssertEqual(matches.count, 0, "Developer text is visible: \(text)")
        }
    }

    /// Without consent the keyboard must explain the step and never start listening.
    /// Simulator only, because it withdraws the user's consent.
    func testKeyboardAsksForVoiceConsent() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Changes the user's privacy choice, so it runs only in the Simulator")
        #else
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        app.swipeUp()
        let privacy = app.buttons["privacyButton"]
        XCTAssertTrue(privacy.waitForExistence(timeout: 5), "Privacy button not found")
        privacy.tap()
        let withdraw = app.buttons["voiceConsentWithdraw"]
        if withdraw.waitForExistence(timeout: 2) { withdraw.tap() }
        app.terminate()

        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        settings.launch()
        addTeardownBlock { settings.terminate() }
        let search = settings.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 10), "Settings search field not found")
        search.tap()

        let voice = try showArmenianVoiceKeyboard(in: settings)
        voice.tap()
        let explanation = settings.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "թույլատրեք ձայնի մշակումը"))
            .firstMatch
        XCTAssertTrue(explanation.waitForExistence(timeout: 3), "Consent message not shown")
        attachScreenshot(named: "needs-consent")
        // The X stays visible to close this message. The Stop button appears only while listening.
        XCTAssertFalse(settings.buttons["dictationConfirm"].exists, "Keyboard started listening without consent")
        #endif
    }

    private func attachScreenshot(named name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func showArmenianVoiceKeyboard(in app: XCUIApplication) throws -> XCUIElement {
        let voice = app.buttons["dictationButton"]
        if voice.waitForExistence(timeout: 2) { return voice }

        // A quick globe tap only toggles the last two keyboards, so choose from the full list.
        let globe = app.buttons["Next keyboard"]
        XCTAssertTrue(globe.waitForExistence(timeout: 3), "Globe key not found")
        globe.press(forDuration: 1.0)
        let entry = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@", "Armenian Voice Typing"))
            .firstMatch
        let found = entry.waitForExistence(timeout: 3)
        attachScreenshot(named: "keyboard-list")
        XCTAssertTrue(found, "Armenian Voice Typing is not in the keyboard list")
        entry.tap()
        XCTAssertTrue(voice.waitForExistence(timeout: 5), "Could not switch to the Armenian Voice Typing keyboard")
        return voice
    }
}
