import XCTest

@MainActor
final class CloudAuthUITests: XCTestCase {
    func testPasswordChallengeReportsOfflineFailureAndCanBeCancelled() {
        let app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment["TOUGE_DASH_SETTINGS_PREVIEW"] = "1"
        app.launchEnvironment["TOUGE_DASH_LOCAL_UI_TEST"] = "1"
        app.launchEnvironment["TOUGE_DASH_LOCAL_UI_TEST_API"] = "https://127.0.0.1:49157"
        app.launch()

        let sync = app.buttons["Enable online sync"].firstMatch
        for _ in 0..<4 where !sync.isHittable { app.swipeUp() }
        XCTAssertTrue(sync.waitForExistence(timeout: 8))
        sync.tap()

        let email = app.textFields["auth-email"]
        XCTAssertTrue(email.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["auth-apple"].isEnabled)
        XCTAssertTrue(app.buttons["auth-google"].isEnabled)
        XCTAssertFalse(app.navigationBars["Anti-bot verification"].exists)

        email.tap()
        email.typeText("driver@example.invalid")
        let password = app.secureTextFields["auth-password"]
        password.tap()
        password.typeText("local-test-password")
        let submit = app.buttons["auth-password-submit"]
        for _ in 0..<2 where !submit.isHittable { app.swipeUp() }
        submit.tap()

        XCTAssertTrue(app.navigationBars["Anti-bot verification"].waitForExistence(timeout: 5))
        let retry = app.buttons["Try again"]
        XCTAssertTrue(retry.waitForExistence(timeout: 15))
        retry.tap()
        XCTAssertTrue(retry.waitForExistence(timeout: 15))
        app.buttons["Cancel"].tap()
        XCTAssertTrue(email.waitForExistence(timeout: 5))
        XCTAssertEqual(email.value as? String, "driver@example.invalid")
    }
}
