import Foundation

/// 本体に保存されている週間予定（`cleanSchedule`）。日曜始まりの7日分。
///
/// 本体側の時計で動くため、iPhoneが圏外でも電源が切れていても実行されます。
public struct CleanSchedule: Sendable, Equatable {
    public struct Day: Sendable, Equatable {
        public var isEnabled: Bool
        public var hour: Int
        public var minute: Int

        public init(isEnabled: Bool, hour: Int, minute: Int) {
            self.isEnabled = isEnabled
            self.hour = hour
            self.minute = minute
        }
    }

    public static let weekdayNames = ["日", "月", "火", "水", "木", "金", "土"]

    /// 0 = 日曜 … 6 = 土曜。
    public var days: [Day]

    public init?(days: [Day]) {
        guard days.count == 7,
              days.allSatisfy({ (0...23).contains($0.hour) && (0...59).contains($0.minute) })
        else { return nil }
        self.days = days
    }

    init?(_ json: JSONValue?) {
        guard let json,
              let cycles = json["cycle"]?.arrayValue?.compactMap(\.stringValue),
              let hours = json["h"]?.arrayValue?.compactMap(\.intValue),
              let minutes = json["m"]?.arrayValue?.compactMap(\.intValue),
              cycles.count == 7, hours.count == 7, minutes.count == 7
        else { return nil }
        self.init(days: (0..<7).map {
            Day(isEnabled: cycles[$0] != "none", hour: hours[$0], minute: minutes[$0])
        })
    }

    public var json: JSONValue {
        .object([
            "cycle": .array(days.map { .string($0.isEnabled ? "start" : "none") }),
            "h": .array(days.map { .number(Double($0.hour)) }),
            "m": .array(days.map { .number(Double($0.minute)) })
        ])
    }

    public var hasEnabledDay: Bool { days.contains(where: \.isEnabled) }
}
