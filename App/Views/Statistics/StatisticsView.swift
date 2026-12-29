import Charts
import RoombaKit
import SwiftUI

struct StatisticsView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if let session = app.session {
                        LifetimeSection(session: session)
                        BatteryChartSection(samples: session.records.archive.battery)
                    }
                }
                .padding(.horizontal)
                .padding(.bottom, 24)
            }
            .background(Color(.systemGroupedBackground))
            .overlay {
                if app.session == nil {
                    ContentUnavailableView(
                        "ルンバが登録されていません", systemImage: "chart.bar",
                        description: Text("登録すると、本体の累積値と電池の記録を表示します。")
                    )
                }
            }
            .navigationTitle("統計")
        }
    }
}

/// 本体が数えている累積値。
private struct LifetimeSection: View {
    let session: RobotSession

    private var counters: LifetimeCounters? {
        session.state.counters ?? session.records.archive.counters
    }

    private var caption: String {
        guard let date = session.records.archive.countersAt, counters != nil else {
            return "接続すると、本体の累積値を表示します。"
        }
        return "本体が報告した値（\(Formatting.moment(date)) 時点）"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible())], spacing: 12) {
                tile("累積清掃時間", counters?.totalMinutes.map { Formatting.duration(minutes: $0) }, "timer")
                tile("累積清掃面積", counters?.totalAreaSquareMeters.map(Formatting.area), "square.dashed")
                tile("累積清掃回数", counters?.missions.map { "\($0.formatted())回" }, "repeat")
                tile("1回の平均", counters?.averageMinutes.map { Formatting.duration(minutes: $0) }, "gauge.with.dots.needle.50percent")
            }
            if let completed = counters?.completed, let cancelled = counters?.cancelled,
               let failed = counters?.failed {
                OutcomeBar(completed: completed, cancelled: cancelled, failed: failed)
            }
            if let cycles = session.state.chargeCycles {
                ValueRow(title: "電池の充電回数", value: "\(cycles.formatted())回", systemImage: "bolt.batteryblock")
                    .cardSurface()
            }
            Text(caption)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
        }
    }

    private func tile(_ title: String, _ value: String?, _ systemImage: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: systemImage)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(value ?? "–")
                .font(.system(.title2, design: .rounded, weight: .semibold))
                .monospacedDigit()
                .minimumScaleFactor(0.6)
                .lineLimit(1)
        }
        .cardSurface()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(value ?? "まだ届いていません")
    }
}

/// 完了・中止・途中で停止の内訳。
private struct OutcomeBar: View {
    let completed: Int
    let cancelled: Int
    let failed: Int

    private struct Part: Identifiable {
        let id: String
        let count: Int
        let color: Color
    }

    private var parts: [Part] {
        [
            Part(id: "完了", count: completed, color: .green),
            Part(id: "中止", count: cancelled, color: .gray),
            Part(id: "途中で停止", count: failed, color: .orange)
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("清掃の結果").font(.headline)
            Chart(parts) { part in
                BarMark(x: .value("回数", part.count))
                    .foregroundStyle(part.color)
            }
            .chartXAxis(.hidden)
            .chartLegend(.hidden)
            .frame(height: 18)
            .clipShape(.capsule)
            .accessibilityHidden(true)
            HStack(spacing: 16) {
                ForEach(parts) { part in
                    HStack(spacing: 6) {
                        Circle().fill(part.color).frame(width: 8, height: 8)
                        Text("\(part.id) \(part.count.formatted())")
                            .font(.footnote)
                            .monospacedDigit()
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .cardSurface()
    }
}

/// 電池残量の推移。
private struct BatteryChartSection: View {
    enum Period: String, CaseIterable, Identifiable {
        case day = "24時間"
        case week = "7日"
        case month = "30日"

        var id: String { rawValue }

        var length: TimeInterval {
            switch self {
            case .day: 24 * 60 * 60
            case .week: 7 * 24 * 60 * 60
            case .month: 30 * 24 * 60 * 60
            }
        }
    }

    let samples: [BatterySample]
    @State private var period = Period.week

    /// これより長く記録が空いたら、線をつながない。
    private static let gap: TimeInterval = 6 * 60 * 60

    private struct Point: Identifiable {
        let id: Int
        let sample: BatterySample
        let run: Int
    }

    private var points: [Point] {
        let limit = Date.now.addingTimeInterval(-period.length)
        var run = 0
        var previous: Date?
        return samples.filter { $0.date >= limit }.enumerated().map { index, sample in
            if let previous, sample.date.timeIntervalSince(previous) > Self.gap { run += 1 }
            previous = sample.date
            return Point(id: index, sample: sample, run: run)
        }
    }

    var body: some View {
        let points = points
        VStack(alignment: .leading, spacing: 12) {
            Text("電池残量の推移").font(.headline)
            Picker("期間", selection: $period) {
                ForEach(Period.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            if points.isEmpty {
                Text("この期間の記録はありません。アプリが接続している間に記録します。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 160)
            } else {
                chart(points)
            }
            Text("アプリが接続していた間だけの記録です。記録がない時間は線をつないでいません。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .cardSurface()
    }

    private func chart(_ points: [Point]) -> some View {
        Chart(points) { point in
            LineMark(
                x: .value("時刻", point.sample.date),
                y: .value("電池残量", point.sample.percent),
                series: .value("区間", point.run)
            )
            .interpolationMethod(.monotone)
            .foregroundStyle(Color.accentColor)
            if points.count < 60 {
                PointMark(
                    x: .value("時刻", point.sample.date),
                    y: .value("電池残量", point.sample.percent)
                )
                .symbolSize(18)
                .foregroundStyle(Color.accentColor)
            }
        }
        .chartYScale(domain: 0...100)
        .chartXScale(domain: Date.now.addingTimeInterval(-period.length)...Date.now)
        .chartYAxis {
            AxisMarks(values: [0, 25, 50, 75, 100]) { value in
                AxisGridLine()
                AxisValueLabel { Text("\(value.as(Int.self) ?? 0)%") }
            }
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                AxisGridLine()
                switch period {
                case .day: AxisValueLabel(format: .dateTime.hour())
                case .week, .month: AxisValueLabel(format: .dateTime.month(.defaultDigits).day())
                }
            }
        }
        .frame(height: 200)
        .accessibilityLabel("電池残量の推移")
    }
}
