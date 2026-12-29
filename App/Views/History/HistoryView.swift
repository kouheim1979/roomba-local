import RoombaKit
import SwiftUI

struct HistoryView: View {
    @Environment(AppModel.self) private var app

    private var missions: [MissionRecord] { app.session?.records.archive.missions ?? [] }

    private struct Month: Identifiable {
        let id: Date
        let records: [MissionRecord]
    }

    private var months: [Month] {
        let calendar = Calendar.current
        let groups = Dictionary(grouping: missions) {
            calendar.dateInterval(of: .month, for: $0.sortDate)?.start ?? $0.sortDate
        }
        return groups.keys.sorted(by: >).map { key in
            Month(id: key, records: (groups[key] ?? []).sorted { $0.sortDate > $1.sortDate })
        }
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(months) { month in
                    Section(month.id.formatted(.dateTime.year().month(.wide))) {
                        ForEach(month.records) { MissionRow(record: $0) }
                            .onDelete { offsets in
                                let ids = Set(offsets.map { month.records[$0].id })
                                app.session?.records.deleteMissions(ids)
                            }
                    }
                }
                if !missions.isEmpty {
                    Section {
                    } footer: {
                        Text("960は過去の履歴一覧をLAN経由では返しません。アプリの接続中に確認できた清掃と、未接続の間の合計（本体の累積値の差）を、この端末に記録しています。")
                    }
                }
            }
            .overlay {
                if missions.isEmpty {
                    ContentUnavailableView(
                        "まだ記録がありません",
                        systemImage: "clock.arrow.circlepath",
                        description: Text("アプリを開いて接続している間の清掃を記録します。閉じていた間の分は、次に接続したときに合計で追加されます。")
                    )
                }
            }
            .navigationTitle("清掃履歴")
        }
    }
}

private struct MissionRow: View {
    let record: MissionRecord

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(tint)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 3) {
                Text(headline).font(.headline)
                Text(measurements)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if let footnote {
                    Text(footnote)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private var headline: String {
        switch record.kind {
        case .observed:
            if let start = record.startedAt {
                return start.formatted(.dateTime.day().weekday(.abbreviated).hour().minute())
            }
            return "\(record.sortDate.formatted(.dateTime.day().weekday(.abbreviated)))（開始時刻は不明）"
        case .whileDisconnected:
            return "未接続の間に \(record.count)回"
        }
    }

    private var measurements: String {
        var parts: [String] = []
        if let minutes = record.minutes {
            let text = Formatting.duration(minutes: minutes)
            parts.append(record.kind == .whileDisconnected ? "合計\(text)" : text)
        }
        if let area = record.areaSquareMeters { parts.append(Formatting.area(area)) }
        return parts.isEmpty ? "時間と面積は取得できませんでした" : parts.joined(separator: "・")
    }

    private var footnote: String? {
        switch record.kind {
        case .observed:
            if let code = record.errorCode, let problem = ErrorCatalog.problem(for: code) {
                return "\(outcomeTitle)・\(problem.title)（エラー \(code)）"
            }
            return outcomeTitle
        case .whileDisconnected:
            var parts: [String] = []
            if let period = record.periodStart {
                parts.append("\(Formatting.moment(period)) 〜 \(Formatting.moment(record.recordedAt))")
            }
            if let completed = record.completedCount { parts.append("完了\(completed)回") }
            if let cancelled = record.cancelledCount, cancelled > 0 { parts.append("中止\(cancelled)回") }
            if let failed = record.failedCount, failed > 0 { parts.append("失敗\(failed)回") }
            return parts.isEmpty ? nil : parts.joined(separator: "・")
        }
    }

    private var outcomeTitle: String {
        switch record.outcome {
        case .completed: "完了"
        case .cancelled: "中止"
        case .failed: "途中で停止"
        case .unknown: "結果は不明"
        }
    }

    private var symbol: String {
        if record.kind == .whileDisconnected { return "square.stack" }
        return switch record.outcome {
        case .completed: "checkmark.circle.fill"
        case .cancelled: "minus.circle.fill"
        case .failed: "exclamationmark.circle.fill"
        case .unknown: "questionmark.circle"
        }
    }

    private var tint: Color {
        if record.kind == .whileDisconnected { return .secondary }
        return switch record.outcome {
        case .completed: .green
        case .cancelled: .secondary
        case .failed: .orange
        case .unknown: .secondary
        }
    }
}
