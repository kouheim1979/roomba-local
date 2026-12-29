import RoombaKit
import SwiftUI

/// 証明書の内容。登録画面と設定画面で共通に使う。
struct CertificateDetails: View {
    let certificate: CertificateSummary
    /// 名前に含まれるBLIDを隠して表示するか。
    var masksSubject = true

    private var subject: String {
        guard let subject = certificate.subject else { return "記載なし" }
        guard masksSubject, let dash = subject.lastIndex(of: "-") else { return subject }
        return String(subject[...dash]) + Masking.identifier(String(subject[subject.index(after: dash)...]))
    }

    var body: some View {
        LabeledContent("持ち主", value: subject)
        LabeledContent("発行者", value: certificate.issuer ?? "記載なし")
        LabeledContent("開始日", value: certificate.notBefore.formatted(date: .numeric, time: .omitted))
        LabeledContent("有効期限") {
            Text(certificate.notAfter.formatted(date: .numeric, time: .omitted))
                .foregroundStyle(certificate.validity() == .valid ? Color.secondary : Color.red)
        }
        VStack(alignment: .leading, spacing: 4) {
            Text("指紋（SHA-256）")
            Text(certificate.formattedFingerprint)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .minimumScaleFactor(0.6)
                .lineLimit(2)
                .textSelection(.enabled)
        }
    }
}

/// 登録済みの本体の証明書と、期限切れを許可するかの設定。
struct CertificateView: View {
    @Environment(AppModel.self) private var app

    let profileID: UUID
    @State private var secret: RobotSecret
    @State private var message: String?
    @State private var isConfirming = false
    private let onChange: (RobotSecret) -> Void

    init(profileID: UUID, secret: RobotSecret, onChange: @escaping (RobotSecret) -> Void) {
        self.profileID = profileID
        _secret = State(initialValue: secret)
        self.onChange = onChange
    }

    var body: some View {
        Form {
            Section {
                CertificateDetails(certificate: secret.certificate)
            } footer: {
                Text("登録時に確認した証明書です。接続のたびに指紋を照合し、1文字でも違えば接続しません。")
            }

            Section {
                Toggle("期限切れでも接続を許可する", isOn: Binding(
                    get: { secret.allowsExpiredCertificate },
                    set: { isOn in
                        if isOn { isConfirming = true } else { apply(false) }
                    }
                ))
            } footer: {
                Text("期限切れの証明書は本体側では更新できません。許可しても、指紋の照合と通信の暗号化は続けます。別の機器に対しては働きません。")
            }

            if let message {
                Section { Text(message).foregroundStyle(.orange) }
            }
        }
        .navigationTitle("この本体の証明書")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("期限切れでも接続を許可しますか？", isPresented: $isConfirming, titleVisibility: .visible) {
            Button("この本体に限り許可する") { apply(true) }
        } message: {
            Text("対象は、上に表示している指紋の証明書だけです。")
        }
    }

    private func apply(_ allows: Bool) {
        var updated = secret
        updated.allowsExpiredCertificate = allows
        Task {
            do {
                try await app.replaceSecret(updated, for: profileID)
                secret = updated
                onChange(updated)
                message = nil
            } catch {
                message = error.localizedDescription
            }
        }
    }
}
