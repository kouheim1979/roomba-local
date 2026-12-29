import RoombaKit
import SwiftUI
import WidgetKit

@main
struct RoombaWidgetBundle: WidgetBundle {
    var body: some Widget {
        RoombaStatusWidget()
    }
}

/// 最後に受信した状態を表示するウィジェット。
///
/// ウィジェット自身は本体と通信しない。本体の接続枠は1つだけなので、
/// 裏で勝手につなぐと、アプリや純正アプリの邪魔になるため。
struct RoombaStatusWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: SnapshotStore.widgetKind, provider: StatusProvider()) { entry in
            StatusWidgetView(entry: entry)
                .tint(Color(.brand))
                .containerBackground(for: .widget) { Color(.systemBackground) }
        }
        .configurationDisplayName("ルンバの状態")
        .description("最後に受信した電池残量と運転状態を表示します。")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular])
    }
}

struct StatusEntry: TimelineEntry {
    let date: Date
    let snapshot: StatusSnapshot?
    /// アプリと情報を共有できない署名方法でインストールされているか。
    var isSharingUnavailable = false
}

struct StatusProvider: TimelineProvider {
    func placeholder(in context: Context) -> StatusEntry {
        StatusEntry(date: .now, snapshot: nil)
    }

    func getSnapshot(in context: Context, completion: @escaping (StatusEntry) -> Void) {
        completion(currentEntry())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<StatusEntry>) -> Void) {
        // 新しい状態を受信したときは、アプリの側から描き直しを頼む。
        completion(Timeline(entries: [currentEntry()], policy: .after(.now.addingTimeInterval(60 * 60))))
    }

    private func currentEntry() -> StatusEntry {
        guard let store = SnapshotStore() else {
            return StatusEntry(date: .now, snapshot: nil, isSharingUnavailable: true)
        }
        return StatusEntry(date: .now, snapshot: store.load())
    }
}

struct StatusWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: StatusEntry

    var body: some View {
        switch family {
        case .accessoryCircular: CircularStatus(snapshot: entry.snapshot)
        case .accessoryRectangular: RectangularStatus(snapshot: entry.snapshot)
        case .systemMedium: MediumStatus(entry: entry)
        default: SmallStatus(entry: entry)
        }
    }
}

private extension StatusSnapshot {
    var receivedText: String {
        let time = Calendar.current.isDateInToday(receivedAt)
            ? receivedAt.formatted(date: .omitted, time: .shortened)
            : receivedAt.formatted(.dateTime.month(.defaultDigits).day().hour().minute())
        return "\(time) 時点"
    }

    /// 状態のうち、いちばん伝えるべきもの。
    var headline: String {
        if isBinFull == true { return "ゴミ箱がいっぱい" }
        return problemTitle ?? activityTitle
    }

    var needsAttention: Bool { isBinFull == true || problemTitle != nil }
}

/// まだ状態がないときの案内。架空の数値は出さない。
private struct EmptyStatus: View {
    let isSharingUnavailable: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: "circle.circle").font(.title2).foregroundStyle(.tint)
            Text(isSharingUnavailable ? "この方法でインストールした場合、状態は表示できません" : "アプリを開いて接続すると、状態を表示します")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

private struct StatusSummary: View {
    let snapshot: StatusSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(snapshot.isDemo ? "デモ（模擬）" : snapshot.robotName)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            HStack(alignment: .firstTextBaseline, spacing: 1) {
                Text(snapshot.batteryPercent.map { $0.formatted() } ?? "–")
                    .font(.system(size: 42, weight: .semibold, design: .rounded))
                Text("%").font(.headline).foregroundStyle(.secondary)
            }
            .monospacedDigit()
            Text(snapshot.headline)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(snapshot.needsAttention ? Color.orange : Color.primary)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 0)
            Text(snapshot.receivedText)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

private struct SmallStatus: View {
    let entry: StatusEntry

    var body: some View {
        if let snapshot = entry.snapshot {
            StatusSummary(snapshot: snapshot)
        } else {
            EmptyStatus(isSharingUnavailable: entry.isSharingUnavailable)
        }
    }
}

private struct MediumStatus: View {
    let entry: StatusEntry

    var body: some View {
        HStack(spacing: 16) {
            SmallStatus(entry: entry)
            VStack(spacing: 8) {
                link("掃除を始める", systemImage: "play.fill", action: "start")
                link("ホームへ", systemImage: "house.fill", action: "dock")
            }
            .frame(maxWidth: 140)
        }
    }

    /// アプリを開いて、確認してから操作する。
    @ViewBuilder
    private func link(_ title: String, systemImage: String, action: String) -> some View {
        if let url = URL(string: "roombalocal://\(action)") {
            Link(destination: url) {
                Label(title, systemImage: systemImage)
                    .font(.footnote.weight(.semibold))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.tint.opacity(0.15), in: .rect(cornerRadius: 14))
            }
        }
    }
}

private struct CircularStatus: View {
    let snapshot: StatusSnapshot?

    var body: some View {
        if let percent = snapshot?.batteryPercent {
            Gauge(value: Double(percent), in: 0...100) {
                Image(systemName: "circle.circle")
            } currentValueLabel: {
                Text("\(percent)")
            }
            .gaugeStyle(.accessoryCircular)
        } else {
            Image(systemName: "circle.circle").font(.title2)
        }
    }
}

private struct RectangularStatus: View {
    let snapshot: StatusSnapshot?

    var body: some View {
        VStack(alignment: .leading) {
            if let snapshot {
                Text(snapshot.isDemo ? "デモ（模擬）" : snapshot.robotName).font(.headline).lineLimit(1)
                Text([snapshot.batteryPercent.map { "\($0)%" }, snapshot.headline].compactMap(\.self).joined(separator: "・"))
                    .lineLimit(1)
                Text(snapshot.receivedText).font(.caption2).foregroundStyle(.secondary)
            } else {
                Text("ルンバ").font(.headline)
                Text("アプリを開いて接続してください").font(.caption)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
