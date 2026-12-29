import XCTest

/// 画面試験の共通処理。
@MainActor
class ScreenTestCase: XCTestCase {
    lazy var app = XCUIApplication()

    override func setUp() async throws {
        try await super.setUp()
        continueAfterFailure = false
        app.launchArguments = ["-AppleLanguages", "(ja)", "-AppleLocale", "ja_JP"]
    }

    /// 画面を撮り、結果に添付する。環境変数で置き場所を渡すと、そこにも保存する。
    func capture(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let directory = ProcessInfo.processInfo.environment["SCREENSHOT_DIR"] {
            let url = URL(filePath: directory).appending(path: "\(name).png")
            try? shot.pngRepresentation.write(to: url)
        }
    }

    func openTab(_ title: String) {
        app.tabBars.buttons[title].tap()
    }

    /// 条件に合う文字が出るまで待つ。
    @discardableResult
    func waitForText(
        containing text: String,
        timeout: TimeInterval,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> XCUIElement {
        let element = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
        XCTAssertTrue(element.waitForExistence(timeout: timeout), "「\(text)」が表示されない", file: file, line: line)
        return element
    }

    func button(_ identifier: String) -> XCUIElement { app.buttons[identifier].firstMatch }

    func waitUntilEnabled(_ element: XCUIElement, timeout: TimeInterval) {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND isEnabled == true"), object: element
        )
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: timeout), .completed, "\(element) が使えるようにならない")
    }
}
