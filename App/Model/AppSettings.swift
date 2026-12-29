import Foundation
import Observation
import SwiftUI

/// 利用者の設定。端末内にだけ保存する。
@MainActor
@Observable
final class AppSettings {
    enum Appearance: String, CaseIterable, Identifiable {
        case system, light, dark

        var id: String { rawValue }

        var title: String {
            switch self {
            case .system: "自動"
            case .light: "ライト"
            case .dark: "ダーク"
            }
        }

        var colorScheme: ColorScheme? {
            switch self {
            case .system: nil
            case .light: .light
            case .dark: .dark
            }
        }
    }

    private enum Key {
        static let appearance = "appearance"
        static let notifiesBinFull = "notifiesBinFull"
        static let checksInBackground = "checksInBackground"
        static let selectedRobot = "selectedRobot"
    }

    private let defaults: UserDefaults

    var appearance: Appearance {
        didSet { defaults.set(appearance.rawValue, forKey: Key.appearance) }
    }
    /// ゴミ箱がいっぱいになったら知らせる。
    var notifiesBinFull: Bool {
        didSet { defaults.set(notifiesBinFull, forKey: Key.notifiesBinFull) }
    }
    /// アプリを閉じている間も、iOSが許したときに状態を確かめる。
    var checksInBackground: Bool {
        didSet { defaults.set(checksInBackground, forKey: Key.checksInBackground) }
    }
    var selectedRobotID: UUID? {
        didSet { defaults.set(selectedRobotID?.uuidString, forKey: Key.selectedRobot) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        appearance = defaults.string(forKey: Key.appearance).flatMap(Appearance.init) ?? .system
        notifiesBinFull = defaults.bool(forKey: Key.notifiesBinFull)
        checksInBackground = defaults.bool(forKey: Key.checksInBackground)
        selectedRobotID = defaults.string(forKey: Key.selectedRobot).flatMap { UUID(uuidString: $0) }
    }
}
