import Foundation

/// UDP 5678番への問い合わせに対する、本体の自己紹介。
public struct DiscoveredRobot: Sendable, Equatable, Identifiable {
    /// 本体識別番号。画面には伏せ字で表示し、ログには残さない。
    public let blid: String
    public let name: String?
    public let address: String
    public let firmware: String?
    public let sku: String?
    /// 応答に `"proto":"mqtt"` が含まれていたか。
    public let speaksMQTT: Bool

    public var id: String { blid }

    public init(
        blid: String,
        name: String?,
        address: String,
        firmware: String?,
        sku: String?,
        speaksMQTT: Bool
    ) {
        self.blid = blid
        self.name = name
        self.address = address
        self.firmware = firmware
        self.sku = sku
        self.speaksMQTT = speaksMQTT
    }
}

public enum DiscoveryMessage {
    public static let port: UInt16 = 5678
    public static let query = Data("irobotmcs".utf8)

    /// 応答を解釈する。ルンバ以外からの返事は nil。
    ///
    /// - Parameter sourceAddress: 実際に返事が届いた送信元アドレス。
    ///   本文の `ip` より信頼できるため、こちらを優先します。
    public static func parse(_ data: Data, sourceAddress: String?) -> DiscoveredRobot? {
        guard let reply = try? JSONValue(decoding: data),
              let hostname = reply["hostname"]?.stringValue
        else { return nil }

        let parts = hostname.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2,
              ["roomba", "irobot"].contains(parts[0].lowercased()),
              !parts[1].isEmpty,
              parts[1].allSatisfy(\.isHexDigit)
        else { return nil }

        guard let address = sourceAddress ?? reply["ip"]?.stringValue else { return nil }
        return DiscoveredRobot(
            blid: String(parts[1]),
            name: reply["robotname"]?.stringValue,
            address: address,
            firmware: reply["sw"]?.stringValue,
            sku: reply["sku"]?.stringValue,
            speaksMQTT: reply["proto"]?.stringValue == "mqtt"
        )
    }
}
