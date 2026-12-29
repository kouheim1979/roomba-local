import BackgroundTasks
import SwiftUI
import UIKit

@main
struct RoombaLocalApp: App {
    static let refreshTaskID = "local.roomba.controller.refresh"

    @Environment(\.scenePhase) private var scenePhase
    @State private var app = AppModel.shared

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(app)
                .tint(Color(.brand))
                .preferredColorScheme(app.settings.appearance.colorScheme)
                .onOpenURL { app.handle($0) }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            switch phase {
            case .active:
                app.enterForeground()
            case .background:
                leaveConnection()
                Self.scheduleRefresh()
            default:
                break
            }
        }
        .backgroundTask(.appRefresh(Self.refreshTaskID)) {
            await AppModel.shared.refreshInBackground()
            await Self.scheduleRefresh()
        }
    }

    /// 切断の電文を送り終えるまで、iOSに時間をもらう。
    private func leaveConnection() {
        let assertion = BackgroundAssertion(name: "ルンバとの切断")
        Task {
            await app.enterBackground()
            assertion.end()
        }
    }

    /// 次の裏での確認を予約する。実行するかどうかと時刻は、iOSが決める。
    @MainActor
    private static func scheduleRefresh() {
        guard AppModel.shared.settings.checksInBackground else { return }
        let request = BGAppRefreshTaskRequest(identifier: refreshTaskID)
        request.earliestBeginDate = .now.addingTimeInterval(30 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }
}

/// 裏へ回ったあとも少しだけ処理を続けるための、iOSへの申請。
@MainActor
private final class BackgroundAssertion {
    private var identifier = UIBackgroundTaskIdentifier.invalid

    init(name: String) {
        identifier = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            self?.end()
        }
    }

    func end() {
        guard identifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(identifier)
        identifier = .invalid
    }
}
