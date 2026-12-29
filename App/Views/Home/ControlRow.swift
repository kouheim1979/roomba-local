import RoombaKit
import SwiftUI

/// 一時停止・停止・ホームへ帰還。
struct ControlRow: View {
    let session: RobotSession

    private var activity: RobotActivity { session.state.activity }
    private var isReady: Bool { session.isOnline && !session.isBusy }

    var body: some View {
        HStack(spacing: 12) {
            button("一時停止", systemImage: "pause.fill", isEnabled: activity.canPause, id: "pauseButton") {
                await session.perform(.pause)
            }
            button("停止", systemImage: "stop.fill", isEnabled: activity.canStop, id: "stopButton") {
                await session.perform(.stop)
            }
            button("ホームへ", systemImage: "house.fill", isEnabled: activity.canReturnHome, id: "dockButton") {
                await session.returnHome()
            }
        }
    }

    private func button(
        _ title: String,
        systemImage: String,
        isEnabled: Bool,
        id: String,
        action: @escaping @MainActor () async -> Void
    ) -> some View {
        Button {
            Task { await action() }
        } label: {
            VStack(spacing: 6) {
                Image(systemName: systemImage).font(.title3)
                Text(title).font(.footnote.weight(.semibold))
            }
            .frame(maxWidth: .infinity, minHeight: 60)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: 18))
        .disabled(!isReady || !isEnabled)
        .accessibilityIdentifier(id)
    }
}

/// 送った指令が、いまどこまで進んだか。
struct CommandStatus: View {
    let session: RobotSession

    var body: some View {
        if let note = session.operationNote {
            line(note, systemImage: "hourglass", tint: .secondary)
        } else if let record = session.latestCommand {
            line(record.statusText, systemImage: symbol(for: record), tint: tint(for: record))
        }
    }

    private func line(_ text: String, systemImage: String, tint: Color) -> some View {
        Label(text, systemImage: systemImage)
            .font(.subheadline)
            .foregroundStyle(tint)
            .frame(maxWidth: .infinity)
            .multilineTextAlignment(.center)
            .accessibilityIdentifier("commandStatus")
    }

    private func symbol(for record: CommandRecord) -> String {
        if record.isSuccess { return "checkmark.circle.fill" }
        return record.needsAttention ? "exclamationmark.triangle.fill" : "hourglass"
    }

    private func tint(for record: CommandRecord) -> Color {
        if record.isSuccess { return .green }
        return record.needsAttention ? .orange : .secondary
    }
}

/// 運転状態の一覧。届いていない項目は「届いていません」と示す。
struct StatusCard: View {
    let session: RobotSession

    private static let missing = "届いていません"

    var body: some View {
        VStack(spacing: 14) {
            if session.isOnline {
                current
            } else if let previous = session.records.archive.snapshot {
                Text("前回の情報（\(Formatting.moment(previous.receivedAt))）")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ValueRow(title: "運転状態", value: previous.activityTitle, systemImage: "circle.circle")
                Divider()
                ValueRow(title: "ゴミ箱", value: binText(previous.isBinFull), systemImage: "trash")
            } else {
                ValueRow(title: "運転状態", value: Self.missing, systemImage: "circle.circle")
            }
        }
        .cardSurface()
    }

    @ViewBuilder
    private var current: some View {
        let state = session.state
        ValueRow(title: "運転状態", value: state.activity.title, systemImage: "circle.circle")
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("activityRow")
        if let note = state.timeNote {
            Text(note)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        Divider()
        ValueRow(
            title: "充電",
            value: state.activity.chargingTitle ?? Self.missing,
            systemImage: "bolt"
        )
        if let mission = state.mission, mission.isInProgress || state.activity.isMoving {
            Divider()
            ValueRow(title: "今回の清掃", value: progress(mission), systemImage: "timer")
        }
        Divider()
        ValueRow(title: "ゴミ箱", value: binText(state.isBinFull), systemImage: "trash")
        if let signal = state.signalStrength {
            Divider()
            ValueRow(title: "本体の電波", value: "\(signalText(signal))（\(signal) dBm）", systemImage: "wifi")
        }
    }

    private func progress(_ mission: MissionStatus) -> String {
        var parts: [String] = []
        if let minutes = mission.minutes { parts.append(Formatting.duration(minutes: minutes)) }
        if let area = mission.areaSquareFeet {
            parts.append(Formatting.area(AreaUnit.squareMeters(fromSquareFeet: Double(area))))
        }
        return parts.isEmpty ? Self.missing : parts.joined(separator: "・")
    }

    private func binText(_ isFull: Bool?) -> String {
        switch isFull {
        case true?: "いっぱいです"
        case false?: "空きがあります"
        case nil: Self.missing
        }
    }

    private func signalText(_ value: Int) -> String {
        switch value {
        case (-60)...: "強い"
        case (-72)...: "ふつう"
        default: "弱い"
        }
    }
}
