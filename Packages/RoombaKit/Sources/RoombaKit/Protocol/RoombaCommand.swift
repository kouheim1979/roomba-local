import Foundation

/// 本体へ送る操作指令。
///
/// `cmd` トピックに `{"command":…,"time":…,"initiator":"localApp"}` を送ります
/// （dorita980・roombapy で共通の形式）。
public enum RoombaCommand: String, Sendable, Codable, CaseIterable {
    case start
    case stop
    case pause
    case resume
    case dock
    /// 本体の音を鳴らす。充電台の上では何も起きない（dorita980 の説明による）。
    case find

    public static let topic = "cmd"

    public var title: String {
        switch self {
        case .start: "掃除開始"
        case .stop: "掃除停止"
        case .pause: "一時停止"
        case .resume: "掃除再開"
        case .dock: "ホームへ帰還"
        case .find: "本体の音を鳴らす"
        }
    }

    /// - Parameter timestamp: 送信時刻（UNIX秒）。
    ///   本体は `lastCommand` に同じ値を載せて返すため、受付の確認にも使います。
    public func payload(timestamp: Int) -> Data {
        // キーと値は固定のASCII文字だけなので、文字列の組み立てで安全に作れる。
        Data(#"{"command":"\#(rawValue)","initiator":"localApp","time":\#(timestamp)}"#.utf8)
    }
}

/// 本体に保存する設定の書き込み。`delta` トピックに `{"state":{…}}` を送る。
public enum RoombaSettings {
    public static let topic = "delta"

    public static func payload(_ settings: [String: JSONValue]) throws -> Data {
        try JSONValue.object(["state": .object(settings)]).encoded()
    }
}
