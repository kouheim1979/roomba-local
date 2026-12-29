import Foundation

/// 本体の証明書をどう扱うか。
///
/// ルンバの証明書はメーカー独自の認証局が署名しており、iPhoneが標準で信頼する
/// 認証局の一覧には入っていません。公開実装（dorita980・roombapy）は検証を
/// 無効にして接続していますが、このアプリでは無効にせず「証明書の固定」を使います。
///
/// 1. 登録時に証明書の内容を画面に出し、利用者が確認した指紋を保存する
/// 2. 以後は、指紋が完全に一致する相手にだけ接続する
/// 3. 期限切れは既定で拒否する。利用者がその証明書に限って許可したときだけ通す
public struct CertificatePolicy: Sendable, Equatable {
    public enum Mode: Sendable, Equatable {
        /// 登録済みの本体への接続。
        case pinned(fingerprint: String, allowsExpired: Bool)
        /// 登録作業中。証明書の内容を読み取るだけで、操作指令には使わない。
        case inspection
    }

    public var mode: Mode

    public init(mode: Mode) {
        self.mode = mode
    }

    public static let inspection = CertificatePolicy(mode: .inspection)

    public enum Decision: Sendable, Equatable {
        case accepted
        /// 期限切れだが、利用者の許可があるため通した。
        case acceptedExpired
        case rejected(Rejection)
    }

    public enum Rejection: Sendable, Equatable {
        /// 登録時と違う証明書。別の機器か、なりすましの可能性がある。
        case fingerprintMismatch
        case expired(since: Date)
        case notYetValid(until: Date)
        case unreadable
    }

    public func evaluate(_ certificate: CertificateSummary, at date: Date = .now) -> Decision {
        switch mode {
        case .inspection:
            return .accepted
        case .pinned(let fingerprint, let allowsExpired):
            // 期限より先に指紋を見る。別の機器なら、期限を許可していても必ず拒否する。
            guard certificate.fingerprint == fingerprint else {
                return .rejected(.fingerprintMismatch)
            }
            switch certificate.validity(at: date) {
            case .valid:
                return .accepted
            case .expired:
                return allowsExpired
                    ? .acceptedExpired
                    : .rejected(.expired(since: certificate.notAfter))
            case .notYetValid:
                return .rejected(.notYetValid(until: certificate.notBefore))
            }
        }
    }
}
