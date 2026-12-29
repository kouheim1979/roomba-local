import XCTest

/// デモ（模擬データ）で全画面を開く。
final class DemoScreenTests: ScreenTestCase {
    func testAllScreensInDemoMode() {
        app.launchArguments.append("-demo")
        app.launch()

        waitForText(containing: "デモ（模擬データ）", timeout: 30)
        waitForText(containing: "オンライン", timeout: 30)
        capture("01-ホーム")

        button("cleanButton").tap()
        waitForText(containing: "掃除開始：動作を確認しました", timeout: 30)
        capture("02-清掃中")
        waitUntilEnabled(button("dockButton"), timeout: 30)
        button("dockButton").tap()
        waitForText(containing: "ホームへ帰還：動作を確認しました", timeout: 30)

        openTab("清掃履歴")
        waitForText(containing: "完了", timeout: 30)
        capture("03-清掃履歴")

        openTab("統計")
        waitForText(containing: "累積清掃時間", timeout: 30)
        capture("04-統計")

        openTab("通信診断")
        button("runDiagnostics").tap()
        waitForText(containing: "デモ中は実機と通信しないため", timeout: 30)
        capture("05-通信診断")

        openTab("設定")
        waitForText(containing: "ルンバを登録する", timeout: 30)
        capture("06-設定")
    }

    /// 端末の設定に関係なく、アプリの「外観」をダークにして確かめる。
    func testDarkMode() {
        app.launchArguments += ["-demo", "-appearance", "dark"]
        app.launch()
        waitForText(containing: "オンライン", timeout: 60)
        capture("07-ダークモード-ホーム")
        openTab("統計")
        waitForText(containing: "累積清掃時間", timeout: 30)
        capture("08-ダークモード-統計")
    }
}
