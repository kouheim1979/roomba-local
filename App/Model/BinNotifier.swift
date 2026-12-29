import Foundation
import UserNotifications

/// ゴミ箱がいっぱいになったことを、iPhoneの通知で知らせる。
///
/// サーバーは使わず、アプリが本体の状態を受信したときに端末内で通知を出す。
@MainActor
final class BinNotifier: NSObject, UNUserNotificationCenterDelegate {
    /// すでに知らせた本体。ゴミ箱を空にすると取り除く。
    private var notified: Set<UUID>

    private static let storageKey = "binFullNotified"

    override init() {
        let saved = UserDefaults.standard.stringArray(forKey: Self.storageKey) ?? []
        notified = Set(saved.compactMap { UUID(uuidString: $0) })
        super.init()
        UNUserNotificationCenter.current().delegate = self
    }

    static func requestPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }

    /// 満杯に変わったときに1回だけ通知する。
    func update(robotID: UUID, robotName: String, isBinFull: Bool?, isEnabled: Bool) {
        guard let isBinFull else { return }
        if !isBinFull {
            if notified.remove(robotID) != nil { save() }
            return
        }
        guard isEnabled, notified.insert(robotID).inserted else { return }
        save()

        let content = UNMutableNotificationContent()
        content.title = "ゴミ箱がいっぱいです"
        content.body = "\(robotName)のゴミ箱を空にしてください。"
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: "bin-full-\(robotID.uuidString)", content: content, trigger: nil
        )
        Task { try? await UNUserNotificationCenter.current().add(request) }
    }

    private func save() {
        UserDefaults.standard.set(notified.map(\.uuidString), forKey: Self.storageKey)
    }

    /// アプリを開いているときも、通知を画面に出す。
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
