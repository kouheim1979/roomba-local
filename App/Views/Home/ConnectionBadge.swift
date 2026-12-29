import SwiftUI

/// 接続状態を、緑・黄・赤の丸印と文字で示す。
struct ConnectionBadge: View {
    let session: RobotSession

    private var color: Color {
        switch session.health {
        case .good: .green
        case .pending: .yellow
        case .bad: .red
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(color)
                .frame(width: 10, height: 10)
                .overlay {
                    // 接続中は、つながる途中だとわかるよう輪を広げる。
                    if session.health == .pending { PulseRing(color: color) }
                }
            Text(session.linkTitle)
                .font(.subheadline.weight(.semibold))
            if let date = session.lastReceivedAt {
                Text("最終通信 \(Formatting.moment(date, includesSeconds: true))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color(.secondarySystemGroupedBackground), in: .capsule)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("connectionBadge")
    }
}

private struct PulseRing: View {
    let color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isExpanded = false

    var body: some View {
        Circle()
            .stroke(color, lineWidth: 2)
            .scaleEffect(isExpanded ? 2.2 : 1)
            .opacity(isExpanded ? 0 : 0.8)
            .animation(
                reduceMotion ? nil : .easeOut(duration: 1.2).repeatForever(autoreverses: false),
                value: isExpanded
            )
            .onAppear { isExpanded = true }
    }
}
