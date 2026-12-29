import Foundation

/// 本体の動作状態。`phase` と `cycle` の組み合わせから決める。
///
/// 対応表は roombapy と Home Assistant の実装に合わせています。
/// 知らない `phase` は推測せず、原文のまま `.other` にします。
public enum RobotActivity: Sendable, Equatable {
    case unknown
    case cleaning
    case spotCleaning
    case paused
    case stopped
    case charging
    case fullyCharged
    /// 充電台にいるが、電池残量がまだ届いていない。
    case docked
    /// 清掃の途中で充電している。終わると清掃に戻る。
    case rechargingMidMission
    case returningByRequest
    case returningAfterMission
    case returningToRecharge
    case stuck
    case chargingError
    case other(String)

    init(mission: MissionStatus?, batteryPercent: Int?) {
        guard let mission else {
            self = .unknown
            return
        }
        switch mission.phase {
        case "run":
            self = .cleaning
        case "spot":
            self = .spotCleaning
        case "pause":
            self = .paused
        case "stop", "":
            // 960は一時停止中も phase が stop になる。清掃の途中かどうかで見分ける。
            self = mission.isInProgress ? .paused : .stopped
        case "charge":
            if mission.isInProgress {
                self = .rechargingMidMission
            } else if let batteryPercent {
                self = batteryPercent >= 100 ? .fullyCharged : .charging
            } else {
                self = .docked
            }
        case "hmUsrDock":
            self = .returningByRequest
        case "hmPostMsn":
            self = .returningAfterMission
        case "hmMidMsn":
            self = .returningToRecharge
        case "stuck":
            self = .stuck
        case "chargingerror":
            self = .chargingError
        default:
            self = .other(mission.phase)
        }
    }

    public var title: String {
        switch self {
        case .unknown: "状態を受信していません"
        case .cleaning: "清掃中"
        case .spotCleaning: "スポット清掃中"
        case .paused: "一時停止中"
        case .stopped: "停止中"
        case .charging: "充電中"
        case .fullyCharged: "充電完了"
        case .docked: "充電台で待機中"
        case .rechargingMidMission: "清掃の途中で充電中"
        case .returningByRequest: "ホームへ帰還中"
        case .returningAfterMission: "清掃を終えて帰還中"
        case .returningToRecharge: "充電のため帰還中"
        case .stuck: "立ち往生しています"
        case .chargingError: "充電台の電源エラー"
        case .other(let phase): "本体の状態: \(phase)"
        }
    }

    /// 充電状態の表示。わからないときは nil。
    public var chargingTitle: String? {
        switch self {
        case .unknown: nil
        case .charging, .rechargingMidMission: "充電中"
        case .fullyCharged: "充電完了"
        case .docked: "充電台の上"
        case .chargingError: "充電エラー"
        case .other: nil
        default: "充電していません"
        }
    }

    /// 走行している（モーターが動いている）状態か。
    public var isMoving: Bool {
        switch self {
        case .cleaning, .spotCleaning, .returningByRequest, .returningAfterMission,
             .returningToRecharge:
            true
        default:
            false
        }
    }

    public var isCleaning: Bool { self == .cleaning || self == .spotCleaning }

    public var isOnDock: Bool {
        switch self {
        case .charging, .fullyCharged, .docked, .rechargingMidMission, .chargingError: true
        default: false
        }
    }

    // MARK: 受け付けられる操作

    /// 中央の CLEAN ボタンで行う操作。いま押せない状態なら nil。
    public var primaryCommand: RoombaCommand? {
        switch self {
        case .paused: .resume
        case .stopped, .charging, .fullyCharged, .docked: .start
        default: nil
        }
    }

    public var canPause: Bool { isMoving }

    public var canStop: Bool { isMoving || self == .paused || self == .stuck }

    public var canReturnHome: Bool {
        switch self {
        case .cleaning, .spotCleaning, .paused, .stopped: true
        default: false
        }
    }

    /// 帰還の前に一時停止が必要か。
    ///
    /// 清掃中に直接 `dock` を送っても受け付けられないため、
    /// 先に一時停止します（dorita980 の注意書きと Home Assistant の実装による）。
    public var needsPauseBeforeDocking: Bool { isCleaning }
}
