import XCTest

@MainActor
final class LiveAnswerTests: XCTestCase {
    private func launch(_ sample: String) throws -> XCUIApplication {
        continueAfterFailure = false
        let url = URL(filePath: try XCTUnwrap(ProcessInfo.processInfo.environment["MEET_DOCS_APP"]))
        let run = url.deletingLastPathComponent().lastPathComponent
        XCTAssertEqual(Bundle(url: url)?.bundleIdentifier, "com.yusukematsumoto.meetdocs.uitestapp." + run)
        let app = XCUIApplication(url: url)
        app.launchEnvironment["MEET_DOCS_SAMPLE"] = sample
        addTeardownBlock { @MainActor in app.terminate() }
        app.launch()
        return app
    }

    func testCompactRecording() throws {
        let app = try launch("compact")
        let main = app.windows["meeting"]
        let retry = main.buttons["answer.retry"]
        XCTAssertTrue(retry.waitForExistence(timeout: 6))
        retry.click()
        XCTAssertTrue(main.staticTexts["約43分12秒です。"].waitForExistence(timeout: 5))
        XCTAssertTrue(main.buttons["一時停止"].isHittable)
        let image = XCTAttachment(screenshot: main.screenshot())
        image.name = "コンパクト"
        image.lifetime = .keepAlways
        add(image)
        main.buttons["一時停止"].click()
        XCTAssertTrue(main.staticTexts["会議の振り返り"].waitForExistence(timeout: 5))
    }

    func testRetryAndMiniPanel() throws {
        let app = try launch("standard")
        let main = app.windows["meeting"]
        func control(_ id: String) -> XCUIElement {
            let element = app.descendants(matching: .any)[id]
            XCTAssertTrue(element.waitForExistence(timeout: 6), id)
            return element
        }
        func capture(_ window: XCUIElement, _ name: String) {
            let image = XCTAttachment(screenshot: window.screenshot())
            image.lifetime = .keepAlways
            image.name = name
            add(image)
        }
        XCTAssertTrue(main.waitForExistence(timeout: 8), app.debugDescription)
        capture(main, "再試行前")
        _ = control("recording.elapsed")
        XCTAssertTrue(control("recording.input").exists)
        control("answer.retry").click()
        XCTAssertTrue(main.staticTexts["約43分12秒です。"].waitForExistence(timeout: 5))
        control("answer.detail").click()
        XCTAssertTrue(main.staticTexts["30日間を基準に計算しています。"].waitForExistence(timeout: 5))
        capture(main, "記録中の回答")
        control("answer.panel").click()
        let mode = control("answer.mode")
        let panel = app.dialogs.containing(.button, identifier: "answer.mode").firstMatch
        XCTAssertTrue(panel.staticTexts["稼働率99.9%なら月に何分停止できますか？"].waitForExistence(timeout: 5))
        capture(panel, "標準")
        mode.click()
        XCTAssertTrue(panel.staticTexts["結論のみ"].waitForExistence(timeout: 5))
        XCTAssertTrue(panel.staticTexts["約43分12秒です。"].exists)
        XCTAssertFalse(panel.staticTexts["稼働率99.9%なら月に何分停止できますか？"].exists)
        capture(panel, "ミニ")
        mode.click()
        XCTAssertTrue(panel.staticTexts["稼働率99.9%なら月に何分停止できますか？"].waitForExistence(timeout: 5))
    }
}
