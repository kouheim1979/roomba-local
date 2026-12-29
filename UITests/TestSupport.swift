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
        let tab = app.tabBars.buttons[title]
        XCTAssertTrue(tab.waitForExistence(timeout: 60), "タブ「\(title)」が出てこない")
        tab.tap()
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
        if !element.waitForExistence(timeout: timeout) {
            describeScreen()
            XCTFail("「\(text)」が表示されない", file: file, line: line)
        }
        return element
    }

    /// 画面を下へ送りながら、条件に合う文字を探す。一覧の下のほうは、近づくまで作られないため。
    func scrollToText(
        containing text: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let element = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
        for _ in 0..<5 where !element.waitForExistence(timeout: 3) {
            app.swipeUp()
        }
        waitForText(containing: text, timeout: 10, file: file, line: line)
    }

    func button(_ identifier: String) -> XCUIElement { app.buttons[identifier].firstMatch }

    func waitUntilEnabled(
        _ element: XCUIElement,
        timeout: TimeInterval,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND isEnabled == true"), object: element
        )
        if XCTWaiter.wait(for: [expectation], timeout: timeout) != .completed {
            describeScreen()
            XCTFail("\(element) が使えるようにならない", file: file, line: line)
        }
    }

    /// 失敗したときの手がかりに、画面に出ている文字を記録する。
    private func describeScreen() {
        capture("失敗-\(name.filter { $0.isLetter || $0.isNumber })")
        let labels = app.debugDescription.matches(of: #/label: '([^']+)'/#).map { String($0.1) }
        print("画面の文字: " + labels.joined(separator: " | "))
    }
}
