import Foundation

/// 本体が報告した状態。受信した差分を重ねて保持する。
///
/// 値が届いていない項目はすべて nil です。画面側で推測値を補わないでください。
public struct RobotState: Sendable, Equatable {
    public private(set) var reported: JSONValue = .object([:])

    public init() {}

    /// 受信した電文を取り込む。
    ///
    /// - Returns: 今回の電文に含まれていた項目名。状態の電文でなければ空。
    @discardableResult
    public mutating func apply(_ payload: Data) -> Set<String> {
        guard let message = try? JSONValue(decoding: payload),
              let delta = message["state"]?["reported"],
              case .object(let members) = delta
        else { return [] }
        reported = reported.merging(delta)
        return Set(members.keys)
    }

    /// 電池残量と運転状態の両方が届いているか。
    ///
    /// 960では接続から7〜17秒ほどかかった記録があるため、
    /// 届くまでは「接続済み・状態待ち」として扱います。
    public var hasCoreStatus: Bool {
        batteryPercent != nil && mission != nil
    }

    // MARK: 電池

    /// 電池残量（%）。
    public var batteryPercent: Int? {
        guard let value = reported["batPct"]?.intValue, (0...100).contains(value) else {
            return nil
        }
        return value
    }

    /// リチウム／ニッケル水素電池の累積充電回数。
    public var chargeCycles: Int? {
        let stats = reported["bbchg3"]
        return stats?["nLithChrg"]?.intValue.flatMap { $0 > 0 ? $0 : nil }
            ?? stats?["nNimhChrg"]?.intValue
    }

    // MARK: 運転

    public var mission: MissionStatus? {
        MissionStatus(reported["cleanMissionStatus"])
    }

    public var activity: RobotActivity {
        RobotActivity(mission: mission, batteryPercent: batteryPercent)
    }

    /// 運転状態に添える、本体が報告した時間の目安。なければ nil。
    public var timeNote: String? {
        switch activity {
        case .paused:
            mission?.minutesUntilExpiry.map {
                "一時停止が長く続くと清掃は取り消されます（本体の報告で約\($0)分）"
            }
        case .rechargingMidMission:
            mission?.minutesUntilResume.map { "清掃の再開まで約\($0)分（本体の報告）" }
        default:
            nil
        }
    }

    public var lastCommand: ReportedCommand? {
        guard let value = reported["lastCommand"],
              let command = value["command"]?.stringValue
        else { return nil }
        return ReportedCommand(
            command: command,
            timestamp: value["time"]?.intValue,
            initiator: value["initiator"]?.stringValue
        )
    }

    // MARK: ゴミ箱

    public var isBinFull: Bool? { reported["bin"]?["full"]?.boolValue }
    public var isBinPresent: Bool? { reported["bin"]?["present"]?.boolValue }

    // MARK: 累積値

    public var counters: LifetimeCounters? { LifetimeCounters(reported) }

    // MARK: 予定

    public var schedule: CleanSchedule? { CleanSchedule(reported["cleanSchedule"]) }
    /// 予定を一時停止しているか。
    public var isScheduleOnHold: Bool? { reported["schedHold"]?.boolValue }

    // MARK: 本体情報

    public var name: String? { reported["name"]?.stringValue }
    public var sku: String? { reported["sku"]?.stringValue }
    public var firmware: String? { reported["softwareVer"]?.stringValue }
    public var timeZoneIdentifier: String? {
        reported["timezone"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
    }
    /// 本体の時計（UNIX秒）。予定運転の時刻ずれの確認に使う。
    public var robotClock: Date? {
        reported["utctime"]?.doubleValue.map { Date(timeIntervalSince1970: $0) }
    }
    /// Wi-Fiの電波強度（dBm）。
    public var signalStrength: Int? { reported["signal"]?["rssi"]?.intValue }
    /// 本体が報告するクラウド接続コード。意味は公開されていないため、数値のまま扱う。
    public var cloudStatusCode: Int? { reported["wifistat"]?["cloud"]?.intValue }
}

/// `lastCommand`。本体が最後に受け付けた指令。
public struct ReportedCommand: Sendable, Equatable {
    public let command: String
    public let timestamp: Int?
    public let initiator: String?
}

/// `cleanMissionStatus`。
public struct MissionStatus: Sendable, Equatable {
    /// 清掃の種類。`none` なら清掃の途中ではない。
    public let cycle: String
    /// 動作の段階。`run`・`charge`・`stop` など。
    public let phase: String
    public let errorCode: Int
    /// 0以外なら、何らかの理由で清掃を始められない。
    public let notReadyCode: Int
    /// 今回（または直近）の清掃時間（分）。
    public let minutes: Int?
    /// 今回（または直近）の清掃面積（平方フィート）。
    public let areaSquareFeet: Int?
    public let missionNumber: Int?
    public let initiator: String?
    /// 開始時刻。本体が 0 を返す場合は nil。
    public let startedAt: Date?
    /// 一時停止がこのまま続くと、清掃が取り消されるまでの時間（分）。
    public let minutesUntilExpiry: Int?
    /// 途中充電が終わり、清掃を再開するまでの時間（分）。
    public let minutesUntilResume: Int?

    init?(_ json: JSONValue?) {
        guard let json, let phase = json["phase"]?.stringValue else { return nil }
        self.phase = phase
        cycle = json["cycle"]?.stringValue ?? "none"
        errorCode = json["error"]?.intValue ?? 0
        notReadyCode = json["notReady"]?.intValue ?? 0
        minutes = json["mssnM"]?.intValue
        areaSquareFeet = json["sqft"]?.intValue
        missionNumber = json["nMssn"]?.intValue
        initiator = json["initiator"]?.stringValue
        startedAt = json["mssnStrtTm"]?.doubleValue.flatMap {
            $0 > 0 ? Date(timeIntervalSince1970: $0) : nil
        }
        minutesUntilExpiry = json["expireM"]?.intValue.flatMap { $0 > 0 ? $0 : nil }
        minutesUntilResume = json["rechrgM"]?.intValue.flatMap { $0 > 0 ? $0 : nil }
    }

    /// 清掃の途中か（一時停止・途中充電を含む）。
    public var isInProgress: Bool { cycle != "none" }
}

/// 累積の清掃回数・時間・面積。
///
/// 面積の `bbrun.sqft` は「100平方フィート単位」です
/// （Home Assistant の実装のコメントと換算式で確認）。
public struct LifetimeCounters: Sendable, Equatable, Codable {
    public var missions: Int?
    public var completed: Int?
    public var cancelled: Int?
    public var failed: Int?
    public var averageMinutes: Int?
    public var totalMinutes: Int?
    public var areaHundredSquareFeet: Int?

    init?(_ reported: JSONValue) {
        let missionStats = reported["bbmssn"]
        let runStats = reported["bbrun"]
        guard missionStats != nil || runStats != nil else { return nil }
        missions = missionStats?["nMssn"]?.intValue
        completed = missionStats?["nMssnOk"]?.intValue
        cancelled = missionStats?["nMssnC"]?.intValue
        failed = missionStats?["nMssnF"]?.intValue
        averageMinutes = missionStats?["aMssnM"]?.intValue
        if let hours = runStats?["hr"]?.intValue {
            totalMinutes = hours * 60 + (runStats?["min"]?.intValue ?? 0)
        }
        areaHundredSquareFeet = runStats?["sqft"]?.intValue
    }

    public init(
        missions: Int? = nil,
        completed: Int? = nil,
        cancelled: Int? = nil,
        failed: Int? = nil,
        averageMinutes: Int? = nil,
        totalMinutes: Int? = nil,
        areaHundredSquareFeet: Int? = nil
    ) {
        self.missions = missions
        self.completed = completed
        self.cancelled = cancelled
        self.failed = failed
        self.averageMinutes = averageMinutes
        self.totalMinutes = totalMinutes
        self.areaHundredSquareFeet = areaHundredSquareFeet
    }

    /// 回数と時間の両方がそろっているか。
    public var isComplete: Bool {
        missions != nil && totalMinutes != nil && areaHundredSquareFeet != nil
    }

    public var totalAreaSquareMeters: Double? {
        areaHundredSquareFeet.map { AreaUnit.squareMeters(fromSquareFeet: Double($0) * 100) }
    }
}

public enum AreaUnit {
    /// 1平方フィート = 0.09290304 平方メートル（定義値）。
    public static func squareMeters(fromSquareFeet value: Double) -> Double {
        value * 0.09290304
    }
}
