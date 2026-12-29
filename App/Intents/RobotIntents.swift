import AppIntents
import RoombaKit

/// Siriやショートカットアプリから使える操作。
///
/// どれもアプリを開かずに、自宅のWi-Fi経由で本体へ直接つなぐ。
/// 外出先からは使えない。
struct StartCleaningIntent: AppIntent {
    static let title: LocalizedStringResource = "掃除を開始"
    static let description = IntentDescription("ルンバの掃除を始めます。一時停止中なら再開します。自宅のWi-Fiで使えます。")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = try await AppModel.shared.performRemotely { session in
            guard let command = session.state.activity.primaryCommand else {
                throw AppModel.RemoteFailure.notPossible("いまは始められません。\(session.state.activity.title)です。")
            }
            return RemoteOutcome.message(for: await session.perform(command))
        }
        return .result(dialog: "\(message)")
    }
}

struct PauseCleaningIntent: AppIntent {
    static let title: LocalizedStringResource = "掃除を一時停止"
    static let description = IntentDescription("ルンバの掃除を一時停止します。自宅のWi-Fiで使えます。")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = try await AppModel.shared.performRemotely { session in
            guard session.state.activity.canPause else {
                throw AppModel.RemoteFailure.notPossible("一時停止できる状態ではありません。\(session.state.activity.title)です。")
            }
            return RemoteOutcome.message(for: await session.perform(.pause))
        }
        return .result(dialog: "\(message)")
    }
}

struct ReturnHomeIntent: AppIntent {
    static let title: LocalizedStringResource = "ホームへ帰還"
    static let description = IntentDescription("ルンバをホームベースへ戻します。自宅のWi-Fiで使えます。")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = try await AppModel.shared.performRemotely { session in
            guard session.state.activity.canReturnHome else {
                throw AppModel.RemoteFailure.notPossible("帰還できる状態ではありません。\(session.state.activity.title)です。")
            }
            return RemoteOutcome.message(for: await session.returnHome())
        }
        return .result(dialog: "\(message)")
    }
}

struct RobotStatusIntent: AppIntent {
    static let title: LocalizedStringResource = "ルンバの状態を確認"
    static let description = IntentDescription("電池残量と運転状態を読み上げます。自宅のWi-Fiで使えます。")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = try await AppModel.shared.performRemotely { session in
            let battery = session.state.batteryPercent.map { "電池残量は\($0)%です。" } ?? ""
            let bin = session.state.isBinFull == true ? "ゴミ箱がいっぱいです。" : ""
            return "\(session.state.activity.title)。\(battery)\(bin)"
        }
        return .result(dialog: "\(message)")
    }
}

private enum RemoteOutcome {
    static func message(for record: CommandRecord?) -> String {
        record?.statusText ?? "ほかの操作の途中のため、送れませんでした。"
    }
}

struct RobotShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartCleaningIntent(),
            phrases: ["\(.applicationName)で掃除を開始", "\(.applicationName)で掃除して"],
            shortTitle: "掃除を開始",
            systemImageName: "play.circle"
        )
        AppShortcut(
            intent: PauseCleaningIntent(),
            phrases: ["\(.applicationName)を一時停止"],
            shortTitle: "一時停止",
            systemImageName: "pause.circle"
        )
        AppShortcut(
            intent: ReturnHomeIntent(),
            phrases: ["\(.applicationName)をホームに戻して", "\(.applicationName)で帰還"],
            shortTitle: "ホームへ帰還",
            systemImageName: "house.circle"
        )
        AppShortcut(
            intent: RobotStatusIntent(),
            phrases: ["\(.applicationName)の状態を確認", "\(.applicationName)の電池残量"],
            shortTitle: "状態を確認",
            systemImageName: "battery.75percent"
        )
    }
}
