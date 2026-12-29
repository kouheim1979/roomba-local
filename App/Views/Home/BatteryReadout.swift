import RoombaKit
import SwiftUI

/// 電池残量を大きく表示する。
///
/// 今回の接続で届いた値がなければ、前回の値を「前回の値」と断って薄く出す。
/// どちらもなければ、数字は出さない。
struct BatteryReadout: View {
    let session: RobotSession

    private var previous: StatusSnapshot? { session.records.archive.snapshot }
    private var isCurrent: Bool { session.state.hasCoreStatus && session.isOnline }
    private var percent: Int? {
        isCurrent ? session.state.batteryPercent : previous?.batteryPercent
    }

    private var symbol: String {
        guard let percent else { return "battery.0percent" }
        if isCurrent, session.state.activity.isOnDock { return "battery.100percent.bolt" }
        return switch percent {
        case ..<13: "battery.0percent"
        case ..<38: "battery.25percent"
        case ..<63: "battery.50percent"
        case ..<88: "battery.75percent"
        default: "battery.100percent"
        }
    }

    private var tint: Color {
        guard let percent, isCurrent else { return .secondary }
        return percent <= 20 ? .red : .primary
    }

    private var caption: String {
        if isCurrent { return session.state.activity.chargingTitle ?? "電池残量" }
        if let previous {
            return "前回の値（\(Formatting.moment(previous.receivedAt))）"
        }
        return "電池残量はまだ届いていません"
    }

    var body: some View {
        VStack(spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(percent.map { $0.formatted() } ?? "–")
                    .font(.system(size: 76, weight: .semibold, design: .rounded))
                    .contentTransition(.numericText())
                Text("%")
                    .font(.system(size: 30, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
            }
            .foregroundStyle(tint)
            .monospacedDigit()
            Label(caption, systemImage: symbol)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .animation(.default, value: percent)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("電池残量")
        .accessibilityValue(percent.map { "\($0)パーセント、\(caption)" } ?? caption)
        .accessibilityIdentifier("batteryReadout")
    }
}
