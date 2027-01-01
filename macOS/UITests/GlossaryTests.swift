import XCTest

@MainActor
final class GlossaryTests: XCTestCase {
    func testPersonalTermSurvivesRelaunch() throws {
        continueAfterFailure = false
        let path = try XCTUnwrap(ProcessInfo.processInfo.environment["MEET_DOCS_APP"])
        let url = URL(filePath: path)
        let run = url.deletingLastPathComponent().lastPathComponent
        XCTAssertEqual(Bundle(url: url)?.bundleIdentifier, "com.yusukematsumoto.meetdocs.uitestapp." + run)
        let app = XCUIApplication(url: url)
        addTeardownBlock { @MainActor in app.terminate() }

        func control(_ name: String) -> XCUIElement {
            let element = app.descendants(matching: .any)["glossary." + name]
            XCTAssertTrue(element.waitForExistence(timeout: 5), "Missing glossary.\(name)")
            return element
        }

        func capture(_ title: String) {
            let image = XCTAttachment(screenshot: app.windows["meeting"].screenshot())
            image.name = title
            image.lifetime = .keepAlways
            add(image)
        }

        app.launch()
        control("open").click()
        control("add").click()
        let name = control("name")
        name.click()
        name.typeText("OrbitKit")
        XCTAssertFalse(control("save").isEnabled)
        let meaning = control("meaning")
        meaning.click()
        meaning.typeText("Sample definition")
        capture("入力内容")
        control("save").click()
        XCTAssertTrue(app.staticTexts["OrbitKit"].waitForExistence(timeout: 5))

        app.terminate()
        app.launch()
        control("open").click()
        let search = control("search")
        let unrelated = app.staticTexts["CQRS"]
        XCTAssertTrue(unrelated.waitForExistence(timeout: 5))
        search.click()
        search.typeText("orbitkit")
        XCTAssertTrue(app.staticTexts["Sample definition"].waitForExistence(timeout: 5))
        XCTAssertTrue(unrelated.waitForNonExistence(timeout: 5))
        capture("再起動後の検索結果")
    }
}
