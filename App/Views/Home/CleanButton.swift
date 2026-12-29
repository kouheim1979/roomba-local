import RoombaKit
import SwiftUI

/// 中央の大きなCLEANボタン。本体のCLEANボタンと同じ役割。
struct CleanButton: View {
    let session: RobotSession

    private var activity: RobotActivity {
        session.isOnline ? session.state.activity : .unknown
    }

    private var isEnabled: Bool {
        session.isOnline && !session.isBusy && activity.primaryCommand != nil
    }

    private var caption: String {
        guard session.isOnline else { return "接続すると使えます" }
        if session.isBusy { return "本体の反応を待っています" }
        return switch activity.primaryCommand {
        case .start: "掃除を始める"
        case .resume: "掃除を再開する"
        default: activity.title
        }
    }

    var body: some View {
        Button {
            Task { await session.performPrimary() }
        } label: {
            VStack(spacing: 6) {
                Text("CLEAN")
                    .font(.system(size: 34, weight: .bold, design: .rounded))
                    .tracking(1.5)
                Text(caption)
                    .font(.footnote.weight(.medium))
                    .multilineTextAlignment(.center)
                    .opacity(0.9)
            }
            .padding(.horizontal, 24)
        }
        .buttonStyle(CleanButtonStyle(isMoving: activity.isMoving))
        .disabled(!isEnabled)
        .sensoryFeedback(.impact, trigger: session.latestCommand?.id)
        .accessibilityLabel("CLEAN、\(caption)")
        .accessibilityIdentifier("cleanButton")
    }
}

private struct CleanButtonStyle: ButtonStyle {
    let isMoving: Bool
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isEnabled || isMoving ? Color.white : Color.secondary)
            .frame(width: 212, height: 212)
            .background {
                Circle().fill(
                    isEnabled || isMoving
                        ? AnyShapeStyle(Color.accentColor.gradient)
                        : AnyShapeStyle(Color(.tertiarySystemFill))
                )
            }
            .padding(12)
            .overlay { SweepRing(isMoving: isMoving) }
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.snappy(duration: 0.2), value: configuration.isPressed)
            .contentShape(.circle)
    }
}

/// 外周の輪。本体が動いている間だけ回る。
private struct SweepRing: View {
    let isMoving: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Circle().stroke(Color(.tertiarySystemFill), lineWidth: 5)
            if isMoving {
                TimelineView(.animation(paused: reduceMotion)) { context in
                    let turn = context.date.timeIntervalSinceReferenceDate
                        .truncatingRemainder(dividingBy: 2.4) / 2.4
                    Circle()
                        .trim(from: 0, to: 0.28)
                        .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                        .rotationEffect(.degrees(turn * 360))
                }
            }
        }
    }
}
