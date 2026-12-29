import Foundation
import RoombaKit

/// 登録した本体の情報のうち、秘密ではないもの。
///
/// BLID・パスワード・証明書は `RobotSecret` としてKeychainにだけ保存する。
struct RobotProfile: Codable, Identifiable, Hashable, Sendable {
    let id: UUID
    var displayName: String
    var host: String
    /// この本体とつながった暗号化の仕組み。まだつないでいなければ nil。
    var tlsEngine: TLSEngine?
    var sku: String?
    var firmware: String?
    var addedAt: Date
    /// 画面を試すための模擬の本体か。
    var isDemo: Bool

    init(
        id: UUID = UUID(),
        displayName: String,
        host: String,
        tlsEngine: TLSEngine? = nil,
        sku: String? = nil,
        firmware: String? = nil,
        addedAt: Date = .now,
        isDemo: Bool = false
    ) {
        self.id = id
        self.displayName = displayName
        self.host = host
        self.tlsEngine = tlsEngine
        self.sku = sku
        self.firmware = firmware
        self.addedAt = addedAt
        self.isDemo = isDemo
    }

    var endpoint: RobotEndpoint { RobotEndpoint(host: host) }

    static let demo = RobotProfile(
        id: UUID(uuidString: "00000000-0000-0000-0000-00000000DE30")!,
        displayName: "デモ用ルンバ",
        host: "",
        sku: "R960（模擬）",
        firmware: "模擬データ",
        addedAt: .distantPast,
        isDemo: true
    )
}

/// 接続に必要な秘密の情報。Keychainの外には保存しない。
struct RobotSecret: Codable, Sendable, Equatable {
    var credentials: RobotCredentials
    /// 登録時に利用者が確認した証明書。名前にBLIDを含むため、これも秘密として扱う。
    var certificate: CertificateSummary
    /// この証明書に限り、期限切れでも接続してよいと利用者が許可したか。
    var allowsExpiredCertificate: Bool

    var policy: CertificatePolicy {
        CertificatePolicy(mode: .pinned(
            fingerprint: certificate.fingerprint,
            allowsExpired: allowsExpiredCertificate
        ))
    }
}
