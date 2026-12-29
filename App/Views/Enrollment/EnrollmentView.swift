import RoombaKit
import SwiftUI

/// ルンバを登録する画面。探す → 認証情報 → 証明書の確認 → 接続テスト の順に進む。
struct EnrollmentView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var model = EnrollmentModel()

    var body: some View {
        NavigationStack {
            Form {
                StepIndicator(step: model.step)
                switch model.step {
                case .find: FindStep(model: model)
                case .credentials: CredentialsStep(model: model)
                case .certificate: CertificateStep(model: model)
                case .test: TestStep(model: model) { finish() }
                }
                if let problem = model.problem {
                    Section {
                        VStack(alignment: .leading, spacing: 6) {
                            Label(problem.title, systemImage: "exclamationmark.triangle.fill")
                                .font(.headline)
                                .foregroundStyle(.orange)
                            Text(problem.advice).font(.subheadline)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("enrollmentProblem")
                    }
                }
            }
            .animation(.default, value: model.step)
            .navigationTitle("ルンバの登録")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("閉じる") { dismiss() }
                }
                if model.step != .find {
                    ToolbarItem(placement: .primaryAction) {
                        Button("戻る") { model.goBack() }.disabled(model.isWorking)
                    }
                }
            }
        }
        .interactiveDismissDisabled(model.isWorking)
        .task { await app.pauseConnection() }
        .onDisappear {
            model.close()
            app.resumeConnection()
        }
    }

    private func finish() {
        Task {
            if await model.finish(in: app) {
                app.selectedTab = .home
                dismiss()
            }
        }
    }
}

private struct StepIndicator: View {
    let step: EnrollmentModel.Step

    private static let titles = ["探す", "認証情報", "証明書", "テスト"]

    var body: some View {
        Section {
            HStack(spacing: 6) {
                ForEach(EnrollmentModel.Step.allCases, id: \.rawValue) { item in
                    VStack(spacing: 6) {
                        Capsule()
                            .fill(item.rawValue <= step.rawValue ? Color(.brand) : Color(.tertiarySystemFill))
                            .frame(height: 5)
                        Text(Self.titles[item.rawValue])
                            .font(.caption.weight(item == step ? .semibold : .regular))
                            .foregroundStyle(item == step ? .primary : .secondary)
                    }
                }
            }
            .listRowBackground(Color.clear)
            .listRowInsets(.init(top: 0, leading: 4, bottom: 0, trailing: 4))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("手順\(step.rawValue + 1)、全\(EnrollmentModel.Step.allCases.count)手順。\(Self.titles[step.rawValue])")
    }
}

// MARK: - 1. 探す

private struct FindStep: View {
    @Bindable var model: EnrollmentModel

    var body: some View {
        Section {
            Label("ルンバを充電台に置く", systemImage: "1.circle.fill")
            Label("iPhoneをルンバと同じWi-Fiにつなぐ", systemImage: "2.circle.fill")
            Label("純正のiRobotアプリを終了する（家族の端末も）", systemImage: "3.circle.fill")
        } header: {
            Text("準備")
        } footer: {
            Text("ルンバの初期化やWi-Fiの再設定は必要ありません。いまの設定はそのまま残ります。")
        }

        Section("見つかったルンバ") {
            ForEach(model.found) { robot in
                Button {
                    model.choose(robot)
                } label: {
                    LabeledContent {
                        Image(systemName: "chevron.right").foregroundStyle(.secondary)
                    } label: {
                        Text(robot.name ?? "ルンバ").font(.headline)
                        Text([robot.sku, robot.address].compactMap(\.self).joined(separator: "・"))
                    }
                }
                .tint(.primary)
            }
            Button {
                model.startScan()
            } label: {
                HStack {
                    Label(model.isScanning ? "探しています…" : "Wi-Fiの中から探す", systemImage: "magnifyingglass")
                    Spacer()
                    if model.isScanning { ProgressView() }
                }
            }
            .disabled(model.isScanning || model.isWorking)
            .accessibilityIdentifier("scan")
        }

        Section {
            TextField("例: 192.168.x.x", text: $model.manualHost)
                .keyboardType(.decimalPad)
                .accessibilityIdentifier("manualHost")
            Button {
                Task { await model.chooseManualHost() }
            } label: {
                HStack {
                    Text("このアドレスを使う")
                    Spacer()
                    if model.isWorking { ProgressView() }
                }
            }
            .disabled(model.manualHost.isEmpty || model.isWorking)
            .accessibilityIdentifier("useManualHost")
        } header: {
            Text("IPアドレスがわかっている場合")
        } footer: {
            Text("純正アプリの、ルンバのWi-Fiの詳細を表示する画面か、ルーターの接続機器一覧で確認できます。")
        }
    }
}

// MARK: - 2. 認証情報

private struct CredentialsStep: View {
    @Bindable var model: EnrollmentModel

    var body: some View {
        Section {
            Picker("方法", selection: $model.method) {
                ForEach(EnrollmentModel.Method.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
        }

        if model.isPreparing {
            Section {
                HStack {
                    Text("本体につながるか確かめています…")
                    Spacer()
                    ProgressView()
                }
            } footer: {
                Text("終わるまで、HOMEボタンを押さずにお待ちください。")
            }
        }

        switch model.method {
        case .homeButton:
            Section {
                Label("充電台の上で、本体のHOMEボタン（家のマーク）を約2秒、音が鳴るまで押し続ける", systemImage: "1.circle.fill")
                Label("Wi-Fiランプが点滅したら、30秒以内に「読み取る」を押す", systemImage: "2.circle.fill")
                action("読み取る", id: "readFromRobot") { await model.readFromRobot() }
            } header: {
                Text("本体のボタンで受け取る")
            } footer: {
                Text("本体のボタンを押せる人だけが受け取れる、ルンバ標準の手順です。CLEANボタンと間違えないようにしてください。受け取った情報は、このiPhoneのKeychainにだけ保存します。")
            }
        case .manual:
            Section {
                TextField("BLID（16文字）", text: $model.manualBLID)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("manualBLID")
                SecureField("パスワード（:1: で始まる文字列）", text: $model.manualPassword)
                    .textContentType(.oneTimeCode)
                    .accessibilityIdentifier("manualPassword")
                action("次へ", id: "useManualCredentials") { await model.useManualCredentials() }
            } header: {
                Text("手で入力する")
            } footer: {
                Text("ご自身のルンバについて、dorita980などの公開ツールで正当に取得した値を入力してください。iRobotアカウントのパスワードではありません。")
            }
        }
    }

    private func action(_ title: String, id: String, perform: @escaping @MainActor () async -> Void) -> some View {
        Button {
            Task { await perform() }
        } label: {
            HStack {
                Text(model.isWorking ? "本体と通信しています…" : title).font(.headline)
                Spacer()
                if model.isWorking { ProgressView() }
            }
        }
        .disabled(model.isWorking || model.isPreparing)
        .accessibilityIdentifier(id)
    }
}

// MARK: - 3. 証明書

private struct CertificateStep: View {
    @Bindable var model: EnrollmentModel

    var body: some View {
        if let certificate = model.certificate {
            Section {
                CertificateDetails(certificate: certificate)
            } header: {
                Text("この本体の証明書")
            } footer: {
                Text("ルンバの証明書はメーカー独自のもので、iPhoneの標準の仕組みでは確かめられません。代わりに、いま表示している指紋を登録し、次からは同じ指紋の相手にだけ接続します。")
            }
            if certificate.validity() == .expired {
                Section {
                    Label("有効期限が切れています", systemImage: "exclamationmark.triangle.fill")
                        .font(.headline)
                        .foregroundStyle(.red)
                    Toggle("この本体に限り、期限切れでも接続を許可する", isOn: $model.allowsExpiredCertificate)
                        .accessibilityIdentifier("allowExpired")
                } footer: {
                    Text("期限切れの証明書は、本体側では更新できません。許可しても、指紋の照合と通信の暗号化は続けます。許可しない場合、このアプリからは操作できません。")
                }
            }
            if certificate.validity() == .notYetValid {
                Section {
                    Label("証明書の開始日が未来になっています。iPhoneの日付と時刻を確かめてください", systemImage: "calendar.badge.exclamationmark")
                        .foregroundStyle(.red)
                }
            }
            Section {
                Button("この本体を信頼して、接続を試す") {
                    Task { await model.acceptCertificate() }
                }
                .font(.headline)
                .disabled(!model.canAcceptCertificate)
                .accessibilityIdentifier("trustRobot")
            }
        }
    }
}

// MARK: - 4. 接続テスト

private struct TestStep: View {
    @Bindable var model: EnrollmentModel
    let onFinish: () -> Void

    var body: some View {
        Section("接続テスト") {
            if model.isWorking {
                HStack {
                    Text("接続して、電池残量が届くのを待っています…")
                    Spacer()
                    ProgressView()
                }
                Text("ルンバの準備に、20秒ほどかかることがあります。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else if let state = model.testState, let percent = state.batteryPercent {
                Label("接続できました", systemImage: "checkmark.circle.fill")
                    .font(.headline)
                    .foregroundStyle(.green)
                    .accessibilityIdentifier("testPassed")
                LabeledContent("電池残量", value: "\(percent)%")
                LabeledContent("状態", value: state.activity.title)
                LabeledContent("型番", value: state.sku ?? "不明")
                LabeledContent("ファームウェア", value: state.firmware ?? "不明")
            } else {
                Button("もう一度試す") {
                    Task { await model.runTest() }
                }
            }
        }
        if model.hasPassedTest, !model.isWorking {
            Section {
                TextField("名前", text: $model.displayName)
                    .accessibilityIdentifier("robotName")
                Button("登録する", action: onFinish)
                    .font(.headline)
                    .accessibilityIdentifier("finishEnrollment")
            } header: {
                Text("ホーム画面に出す名前")
            } footer: {
                Text("名前はこのiPhoneの中だけで使います。")
            }
        }
    }
}
