import RoombaKit
import SwiftUI

struct HomeView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        NavigationStack {
            Group {
                if let session = app.session {
                    RobotDashboard(session: session)
                        .navigationTitle(session.displayName)
                } else {
                    WelcomeView()
                }
            }
            .background(Color(.systemGroupedBackground))
            .toolbar {
                if app.profiles.count > 1 {
                    ToolbarItem(placement: .topBarTrailing) { RobotPicker() }
                }
            }
        }
    }
}

/// 登録した本体が複数あるときの切り替え。
private struct RobotPicker: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Menu {
            ForEach(app.profiles) { profile in
                Button {
                    Task { await app.select(profile) }
                } label: {
                    if profile.id == app.session?.profile.id {
                        Label(profile.displayName, systemImage: "checkmark")
                    } else {
                        Text(profile.displayName)
                    }
                }
            }
        } label: {
            Label("ルンバを切り替える", systemImage: "arrow.left.arrow.right")
        }
    }
}

/// まだ本体を登録していないときの案内。
private struct WelcomeView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        ContentUnavailableView {
            Label("ルンバを登録しましょう", systemImage: "circle.circle")
        } description: {
            Text("自宅のWi-Fiだけを使って、ルンバ960を直接操作します。\niRobotのアカウントやクラウドは使いません。")
        } actions: {
            Button("ルンバを登録する") { app.isEnrolling = true }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityIdentifier("startEnrollment")
            Button("デモで画面を試す") {
                Task { await app.startDemo() }
            }
            .accessibilityIdentifier("startDemo")
        }
        .navigationTitle("Roomba Local")
    }
}

/// 本体1台の状態と操作。
private struct RobotDashboard: View {
    let session: RobotSession

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                ConnectionBadge(session: session)
                BatteryReadout(session: session)
                CleanButton(session: session)
                ControlRow(session: session)
                CommandStatus(session: session)
                notices
                StatusCard(session: session)
            }
            .padding(.horizontal)
            .padding(.bottom, 24)
        }
        .sensoryFeedback(trigger: session.latestCommand?.stage) { _, stage in
            switch stage {
            case .confirmed: .success
            case .refused, .unconfirmed, .interrupted, .failedToSend: .warning
            default: nil
            }
        }
    }

    @ViewBuilder
    private var notices: some View {
        if let failure = session.failure {
            ConnectionProblemCard(session: session, failure: failure)
        }
        if session.didFollowAddressChange {
            NoticeCard(
                title: "IPアドレスの変更に合わせました",
                message: "ルンバのIPアドレスが変わっていたため、登録を書き換えました。証明書で同じ本体だと確かめています。ルーターの設定でアドレスを固定しておくと、次から探す手間がなくなります。",
                systemImage: "arrow.triangle.branch"
            )
        }
        if session.isOnline {
            if let mission = session.state.mission,
               let problem = ErrorCatalog.problem(for: mission.errorCode) {
                NoticeCard(
                    title: problem.title,
                    message: "\(problem.advice)（エラー \(problem.code)）",
                    systemImage: "exclamationmark.octagon.fill",
                    tint: .red
                )
            }
            if session.state.isBinFull == true {
                NoticeCard(
                    title: "ゴミ箱がいっぱいです",
                    message: "ゴミ箱を空にし、フィルターを付け直してから、奥まで差し込んでください。",
                    systemImage: "trash.fill"
                )
            }
        }
    }
}

/// つながらない理由と、次にすること。
private struct ConnectionProblemCard: View {
    @Environment(\.openURL) private var openURL
    let session: RobotSession
    let failure: ConnectionFailure

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(failure.title, systemImage: "wifi.exclamationmark")
                .font(.headline)
                .foregroundStyle(.red)
            Text(failure.advice)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("つなぎ直す") {
                    Task { await session.reconnect() }
                }
                .buttonStyle(.borderedProminent)
                if failure == .localNetworkDenied {
                    Button("設定を開く") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                    .buttonStyle(.bordered)
                }
                Spacer()
                if let retry = session.nextRetryAt {
                    Text("\(Text(retry, style: .relative))後に自動で再接続")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .cardSurface()
    }
}
