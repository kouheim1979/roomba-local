import RoombaKit
import SwiftUI

struct DiagnosticsView: View {
    @Environment(AppModel.self) private var app
    @State private var model = DiagnosticsModel()

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        Task { await model.run(in: app) }
                    } label: {
                        HStack {
                            Label(model.isRunning ? "診断しています…" : "診断を始める", systemImage: "stethoscope")
                                .font(.headline)
                            Spacer()
                            if model.isRunning { ProgressView() }
                        }
                    }
                    .disabled(model.isRunning)
                    .accessibilityIdentifier("runDiagnostics")
                    if let message = model.message {
                        Text(message).foregroundStyle(.orange)
                    }
                } footer: {
                    Text("診断には1分ほどかかります。その間、通常の接続をいったん切ります。診断のためにルンバを動かすことはありません。")
                }

                Section("結果") {
                    ForEach(DiagnosticCheck.allCases) { check in
                        DiagnosticRow(check: check, result: model.results[check], isRunning: model.isRunning)
                    }
                }

                if let session = app.session, !session.profile.isDemo {
                    ConnectionDetailSection(session: session)
                    if let finishedAt = model.finishedAt {
                        Section {
                            ShareLink(item: model.report(for: session.profile)) {
                                Label("診断結果を共有", systemImage: "square.and.arrow.up")
                            }
                        } footer: {
                            Text("\(Formatting.moment(finishedAt)) の結果です。共有する文章に、BLID・パスワード・IPアドレス・Wi-Fi名は入りません。")
                        }
                    }
                }
            }
            .navigationTitle("通信診断")
        }
    }
}

private struct DiagnosticRow: View {
    let check: DiagnosticCheck
    let result: DiagnosticResult?
    let isRunning: Bool

    private var symbol: (name: String, color: Color) {
        switch result?.status {
        case .passed: ("checkmark.circle.fill", .green)
        case .warning: ("exclamationmark.triangle.fill", .yellow)
        case .failed: ("xmark.octagon.fill", .red)
        case .notChecked: ("minus.circle", .secondary)
        case nil: ("circle.dotted", .secondary)
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol.name)
                .font(.title3)
                .foregroundStyle(symbol.color)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 4) {
                Text(check.title).font(.headline)
                Text(result?.summary ?? (isRunning ? "順番を待っています" : "まだ診断していません"))
                    .font(.subheadline)
                    .foregroundStyle(result == nil ? .secondary : .primary)
                if let advice = result?.advice {
                    Text(advice)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let detail = result?.detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("diagnostic-\(check.rawValue)")
    }
}

/// いまの通常接続の中身。
private struct ConnectionDetailSection: View {
    let session: RobotSession

    var body: some View {
        Section {
            LabeledContent("接続", value: session.linkTitle)
            LabeledContent("最終通信", value: session.lastReceivedAt.map { Formatting.moment($0, includesSeconds: true) } ?? "まだありません")
            if let tls = session.tls {
                LabeledContent("暗号化", value: "\(tls.protocolName)（\(tls.engine.title)）")
                VStack(alignment: .leading, spacing: 2) {
                    Text("暗号方式")
                    Text(tls.cipherName)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
                if tls.usedExpiredCertificate {
                    Label("期限切れの証明書を、許可に基づいて使用中です", systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            }
            if let code = session.state.cloudStatusCode {
                LabeledContent("本体のクラウド接続コード", value: "\(code)")
            }
        } header: {
            Text("現在の接続")
        } footer: {
            if session.state.cloudStatusCode != nil {
                Text("クラウド接続コードは本体が報告する値で、意味は公開されていません。参考として表示しています。")
            }
        }
    }
}
