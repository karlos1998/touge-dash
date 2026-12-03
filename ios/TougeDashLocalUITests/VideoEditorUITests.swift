import XCTest

@MainActor
final class VideoEditorUITests: XCTestCase {
    func testTrimsResizesAndReopensProject() throws {
        let source = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "parity-drive", withExtension: "mp4"))
        let app = XCUIApplication()
        let device = XCUIDevice.shared
        device.orientation = .portrait
        defer { device.orientation = .portrait }
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment["TOUGE_DASH_HISTORY_PREVIEW"] = "1"
        app.launchEnvironment["TOUGE_DASH_VIDEO_PREVIEW_PATH"] = source.path
        app.launchEnvironment["TOUGE_DASH_LOCAL_UI_TEST"] = "1"
        app.launch()

        let session = app.descendants(matching: .any)["history-session-row"].firstMatch
        XCTAssertTrue(session.waitForExistence(timeout: 12))
        session.tap()
        let edit = app.buttons["video-open-editor"].firstMatch
        for _ in 0..<4 where !edit.isHittable { app.swipeUp() }
        XCTAssertTrue(edit.waitForExistence(timeout: 8))
        edit.tap()
        let track = app.descendants(matching: .any)["video-trim-track"].firstMatch
        XCTAssertTrue(track.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["video-export"].isHittable)
        let range = app.staticTexts["video-trim-range"]
        let wholeClip = range.label
        track.coordinate(withNormalizedOffset: CGVector(dx: 0.30, dy: 0.5)).tap()
        let start = app.buttons["video-mark-start"]
        XCTAssertTrue(start.isEnabled)
        start.tap()
        XCTAssertNotEqual(range.label, wholeClip)
        let selectedClip = range.label
        XCTAssertTrue(selectedClip.hasPrefix("0:03."), "Expected the 30% cursor near 3.6 s, got \(selectedClip)")

        app.buttons["video-add-widget"].tap()
        app.buttons["video-add-speed"].tap()
        let enlarge = app.buttons["video-enlarge-widget"]
        for _ in 0..<3 where !enlarge.isHittable { app.swipeUp() }
        XCTAssertTrue(enlarge.exists)
        enlarge.tap()
        XCTAssertEqual(app.staticTexts["video-widget-scale"].label, "110%")
        XCTAssertTrue(app.buttons["video-export"].isHittable)
        attach("ios-editor-portrait")
        device.orientation = .landscapeLeft
        XCTAssertTrue(app.buttons["video-add-widget"].waitForExistence(timeout: 8))
        attach("ios-editor-landscape")
        app.buttons["video-save-project"].tap()
        device.orientation = .portrait
        for _ in 0..<3 where !edit.isHittable { app.swipeUp() }
        edit.tap()
        XCTAssertTrue(range.waitForExistence(timeout: 8))
        XCTAssertEqual(range.label, selectedClip)
        app.buttons["video-reset-trim"].tap()
        XCTAssertEqual(range.label, wholeClip)
    }

    private func attach(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
