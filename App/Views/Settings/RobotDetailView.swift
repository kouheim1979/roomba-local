import RoombaKit
import SwiftUI

/// 登録した本体1台の設定。
struct RobotDetailView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    let profile: RobotProfile
    @State private var name: String
    @State private var host: String
    @State private var secret: RobotSecret?
    @State private var message: String?
    @State private var isConfirmingRemoval = false

    init(profile: RobotProfile) {
        self.profile = profile
        _name = State(initialValue: profile.displayName)
        _host = State(initialValue: profile.host)
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespaces) }
    private var trimmedHost: String { host.trimmingCharacters(in: .whitespaces) }

    private var hasChanges: Bool {
        trimmedName != profile.displayName || trimmedHost != profile.host
    }

    private var canSave: Bool {
        hasChanges && !trimmedName.isEmpty && AddressCheck.isPrivateIPv4(trimmedHost)
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("名前") {
                    TextField("名前", text: $name)
                        .multilineTextAlignment(.trailing)
                }
                LabeledContent("IPアドレス") {
                    TextField("例: 192.168.x.x", text: $host)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                }
                if !trimmedHost.isEmpty, !AddressCheck.isPrivateIPv4(trimmedHost) {
                    Text("自宅のネットワークのアドレス（192.168.…、10.…、172.16〜31.…）を入力してください。")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
                Button("変更を保存") {
                    var updated = profile
                    updated.displayName = trimmedName
                    updated.host = trimmedHost
                    Task {
                        await app.update(updated)
                        dismiss()
                    }
                }
                .disabled(!canSave)
            } footer: {
                Text("ルンバのIPアドレスは、ルーターの再起動などで変わることがあります。ルーターの設定で固定しておくと確実です。")
            }

            if let secret {
                Section {
                    NavigationLink {
                        CertificateView(profileID: profile.id, secret: secret) { self.secret = $0 }
                    } label: {
                        LabeledContent("この本体の証明書", value: validityText(secret))
                    }
                    LabeledContent("BLID", value: Masking.identifier(secret.credentials.blid))
                    LabeledContent("パスワード", value: "保存済み（非表示）")
                } header: {
                    Text("認証情報")
                } footer: {
                    Text("このiPhoneのKeychainにだけ保存しています。iCloudやほかの端末には送りません。")
                }
            }

            Section("本体") {
                LabeledContent("型番", value: profile.sku ?? "不明")
                LabeledContent("ファームウェア", value: profile.firmware ?? "不明")
                LabeledContent("登録日", value: profile.addedAt.formatted(date: .numeric, time: .omitted))
            }

            if let message {
                Section { Text(message).foregroundStyle(.orange) }
            }

            Section {
                if profile.id != app.session?.profile.id {
                    Button("この本体に切り替える") {
                        Task {
                            await app.select(profile)
                            dismiss()
                        }
                    }
                }
                Button("清掃履歴と電池の記録を消す", role: .destructive) {
                    app.session?.records.deleteAllHistory()
                    message = "記録を消しました。"
                }
                .disabled(profile.id != app.session?.profile.id)
                Button("この本体の登録を削除", role: .destructive) { isConfirmingRemoval = true }
            }
        }
        .navigationTitle(profile.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .task { await loadSecret() }
        .confirmationDialog("登録を削除しますか？", isPresented: $isConfirmingRemoval, titleVisibility: .visible) {
            Button("削除する", role: .destructive) { remove() }
        } message: {
            Text("認証情報と記録をこのiPhoneから消します。ルンバ本体の設定は変わりません。")
        }
    }

    private func loadSecret() async {
        do {
            secret = try await KeychainStore.load(for: profile.id)
        } catch {
            message = error.localizedDescription
        }
    }

    private func validityText(_ secret: RobotSecret) -> String {
        switch secret.certificate.validity() {
        case .valid: "有効"
        case .expired: secret.allowsExpiredCertificate ? "期限切れ（許可済み）" : "期限切れ"
        case .notYetValid: "期間前"
        }
    }

    private func remove() {
        Task {
            do {
                try await app.remove(profile)
                dismiss()
            } catch {
                message = error.localizedDescription
            }
        }
    }
}

/// 入力されたアドレスが、家庭内のものかを確かめる。
///
/// 自宅の外にある相手へ認証情報を送らないよう、私的なアドレスだけを認める。
enum AddressCheck {
    static func isPrivateIPv4(_ text: String) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false).map { UInt8($0) }
        guard parts.count == 4, !parts.contains(nil) else { return false }
        let octets = parts.compactMap(\.self)
        switch (octets[0], octets[1]) {
        case (10, _), (192, 168), (172, 16...31): return true
        // 169.254 は、ルーターなしで直接つながる場合のアドレス。
        case (169, 254): return true
        #if targetEnvironment(simulator)
        // シミュレーターでは、同じMac上の疑似ルンバを相手に試験する。
        case (127, _): return true
        #endif
        default: return false
        }
    }
}
