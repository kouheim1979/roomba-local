import XCTest

/// 疑似ルンバ（Tools/fake_roomba.py）を相手に、登録から操作まで通す。
///
/// 相手は模擬です。実機での動作を保証するものではありません。
/// Tools/run_ui_tests.sh が、条件の違う3台を起動してから、この試験を始める。
final class FakeRobotFlowTests: ScreenTestCase {
    private var isAvailable: Bool {
        ProcessInfo.processInfo.environment["FAKE_ROOMBA_AVAILABLE"] == "1"
    }

    private func beginEnrollment(host: String) {
        app.launch()
        openTab("設定")
        button("addRobot").tap()
        let field = app.textFields["manualHost"]
        XCTAssertTrue(field.waitForExistence(timeout: 30))
        field.tap()
        field.typeText(host)
        button("useManualHost").tap()
        waitUntilEnabled(button("readFromRobot"), timeout: 90)
        button("readFromRobot").tap()
        waitForText(containing: "発行者", timeout: 40)
    }

    private func finishEnrollment() {
        button("trustRobot").tap()
        waitForText(containing: "接続できました", timeout: 60)
        capture("登録-接続テスト")
        button("finishEnrollment").tap()
        waitForText(containing: "オンライン", timeout: 60)
    }

    /// 通信診断を実行し、終わるまで待つ。
    private func runDiagnostics() {
        openTab("通信診断")
        button("runDiagnostics").tap()
        waitForText(containing: "を受信しました", timeout: 120)
        waitUntilEnabled(button("runDiagnostics"), timeout: 60)
    }

    func testEnrollOperateAndReconnect() throws {
        try XCTSkipUnless(isAvailable, "疑似ルンバを起動していない")

        beginEnrollment(host: "127.0.0.1")
        capture("登録-証明書の確認")
        finishEnrollment()
        capture("疑似ルンバ-ホーム")

        // 開始 → 一時停止 → 再開 → 帰還。どれも本体側の状態の変化まで確かめる。
        waitUntilEnabled(button("cleanButton"), timeout: 30)
        button("cleanButton").tap()
        waitForText(containing: "掃除開始：動作を確認しました", timeout: 40)
        waitForText(containing: "清掃中", timeout: 30)

        waitUntilEnabled(button("pauseButton"), timeout: 30)
        button("pauseButton").tap()
        waitForText(containing: "一時停止：動作を確認しました", timeout: 30)

        waitUntilEnabled(button("cleanButton"), timeout: 30)
        button("cleanButton").tap()
        waitForText(containing: "掃除再開：動作を確認しました", timeout: 30)

        // 清掃中の帰還は、内部で一時停止をはさむ。
        waitUntilEnabled(button("dockButton"), timeout: 30)
        button("dockButton").tap()
        waitForText(containing: "ホームへ帰還：動作を確認しました", timeout: 60)

        runDiagnostics()
        waitForText(containing: "暗号化通信を確立できました", timeout: 30)
        waitForText(containing: "認証を通りました", timeout: 30)
        capture("疑似ルンバ-通信診断")
        app.swipeUp()
        waitForText(containing: "直前の操作が動作に反映されました", timeout: 30)
        waitForText(containing: "診断結果を共有", timeout: 30)
        capture("疑似ルンバ-通信診断の続き")

        // 予定を本体に書き込み、読み返しで一致すること。
        openTab("ホーム")
        waitForText(containing: "オンライン", timeout: 60)
        openTab("設定")
        app.buttons["scheduleLink"].firstMatch.tap()
        let sunday = app.switches["日曜日"].firstMatch
        XCTAssertTrue(sunday.waitForExistence(timeout: 30))
        sunday.switches.firstMatch.tap()
        waitUntilEnabled(button("saveSchedule"), timeout: 30)
        button("saveSchedule").tap()
        waitForText(containing: "読み返した内容も一致しました", timeout: 30)
        capture("疑似ルンバ-予定")

        // 起動し直しても、Keychainの認証情報だけでつながること。
        app.terminate()
        sleep(2)
        app.launch()
        waitForText(containing: "オンライン", timeout: 60)
    }

    func testExpiredCertificateNeedsConsent() throws {
        try XCTSkipUnless(isAvailable, "疑似ルンバを起動していない")

        beginEnrollment(host: "127.0.0.2")
        waitForText(containing: "有効期限が切れています", timeout: 30)
        XCTAssertFalse(button("trustRobot").isEnabled, "許可する前に進めてはいけない")
        capture("登録-期限切れ")

        let consent = app.switches["allowExpired"].firstMatch
        (consent.switches.firstMatch.exists ? consent.switches.firstMatch : consent).tap()
        waitUntilEnabled(button("trustRobot"), timeout: 30)
        finishEnrollment()
    }

    /// 標準方式ではつながらない相手でも、自動で切り替わって登録と診断まで進めること。
    func testRobotThatNeedsLegacyEngine() throws {
        try XCTSkipUnless(isAvailable, "疑似ルンバを起動していない")

        beginEnrollment(host: "127.0.0.3")
        finishEnrollment()

        runDiagnostics()
        waitForText(containing: "AES_128_CBC_SHA256（互換方式）", timeout: 30)
        capture("互換方式-通信診断")
    }
}
