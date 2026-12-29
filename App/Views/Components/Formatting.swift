import SwiftUI

enum Formatting {
    /// 「1時間35分」の形。
    static func duration(minutes: Int) -> String {
        let (hours, rest) = minutes.quotientAndRemainder(dividingBy: 60)
        if hours == 0 { return "\(rest)分" }
        return rest == 0 ? "\(hours.formatted())時間" : "\(hours.formatted())時間\(rest)分"
    }

    static func area(_ squareMeters: Double) -> String {
        "\(squareMeters.formatted(.number.precision(.fractionLength(0)))) m²"
    }

    /// 今日なら時刻だけ、それより前なら日付も付ける。
    static func moment(_ date: Date, includesSeconds: Bool = false) -> String {
        let time: Date.FormatStyle.TimeStyle = includesSeconds ? .standard : .shortened
        if Calendar.current.isDateInToday(date) {
            return date.formatted(date: .omitted, time: time)
        }
        return date.formatted(date: .numeric, time: time)
    }
}

extension View {
    /// 情報のまとまりを載せる面。
    func cardSurface() -> some View {
        padding()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 20))
    }
}

/// 項目名と値の1行。
struct ValueRow: View {
    let title: String
    let value: String
    var systemImage: String?

    var body: some View {
        LabeledContent {
            Text(value)
                .foregroundStyle(.primary)
                .multilineTextAlignment(.trailing)
        } label: {
            if let systemImage {
                Label(title, systemImage: systemImage)
            } else {
                Text(title)
            }
        }
        .foregroundStyle(.secondary)
    }
}

/// 問題と対処をまとめて伝える面。
struct NoticeCard: View {
    let title: String
    let message: String
    var systemImage = "exclamationmark.triangle.fill"
    var tint = Color.orange

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: systemImage)
                .font(.headline)
                .foregroundStyle(tint)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .cardSurface()
        .accessibilityElement(children: .combine)
    }
}
