import Foundation

/// 最後に受信した状態の要約。画面の「前回の情報」とウィジェットで使う。
///
/// 認証情報・アドレス・識別番号は含めない。
public struct StatusSnapshot: Codable, Sendable, Equatable {
    public var robotName: String
    public var batteryPercent: Int?
    public var activityTitle: String
    public var chargingTitle: String?
    public var isBinFull: Bool?
    public var problemTitle: String?
    /// 本体から受信した時刻。
    public var receivedAt: Date
    /// デモ用の模擬データか。
    public var isDemo: Bool

    public init(robotName: String, state: RobotState, receivedAt: Date, isDemo: Bool) {
        self.robotName = robotName
        batteryPercent = state.batteryPercent
        activityTitle = state.activity.title
        chargingTitle = state.activity.chargingTitle
        isBinFull = state.isBinFull
        problemTitle = state.mission.flatMap { ErrorCatalog.problem(for: $0.errorCode)?.title }
        self.receivedAt = receivedAt
        self.isDemo = isDemo
    }
}

/// アプリとウィジェットで共有する置き場所。
///
/// 無料のApple IDで署名し直すと、共有領域（App Group）の名前が変わったり、
/// 使えなくなったりすることがあります。使えない場合は nil になり、
/// ウィジェットは「アプリを開いてください」と案内します。
public struct SnapshotStore: Sendable {
    /// Info.plist に書いた App Group の名前。
    public static let groupInfoKey = "RLAppGroupIdentifier"
    /// AltStore / SideStore が署名し直したときに、実際の名前を書き込む項目。
    static let resignedGroupInfoKey = "ALTAppGroups"
    public static let widgetKind = "RoombaStatusWidget"

    private let fileURL: URL

    public init?(bundle: Bundle = .main) {
        var candidates = bundle.object(forInfoDictionaryKey: Self.resignedGroupInfoKey) as? [String] ?? []
        if let declared = bundle.object(forInfoDictionaryKey: Self.groupInfoKey) as? String {
            candidates.append(declared)
        }
        let container = candidates.lazy.compactMap {
            FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0)
        }.first
        guard let container else { return nil }
        self.init(directory: container)
    }

    public init(directory: URL) {
        fileURL = directory.appending(path: "status-snapshot.json")
    }

    public func load() -> StatusSnapshot? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? JSONDecoder().decode(StatusSnapshot.self, from: data)
    }

    public func save(_ snapshot: StatusSnapshot) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    public func clear() {
        try? FileManager.default.removeItem(at: fileURL)
    }
}
