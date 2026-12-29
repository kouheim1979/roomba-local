import Foundation
import Network
import Security

/// 成立した暗号化通信の内容。
public struct TLSDetails: Sendable, Equatable {
    public let engine: TLSEngine
    public let protocolName: String
    public let cipherName: String
    public let certificate: CertificateSummary
    /// 期限切れを、利用者の許可のもとで通したか。
    public let usedExpiredCertificate: Bool
}

/// 本体の証明書を、方針に照らして判定する。
///
/// 判定は必ず `queue` 上で行われます。インスタンスは1回の接続ごとに作ってください。
final class TLSInspector: @unchecked Sendable {
    private let policy: CertificatePolicy
    private(set) var certificate: CertificateSummary?
    private(set) var decision: CertificatePolicy.Decision?
    /// 証明書を読み取ったときに呼ばれる。判定の結果は含まない。
    var onCertificate: ((CertificateSummary) -> Void)?

    init(policy: CertificatePolicy) {
        self.policy = policy
    }

    var rejection: CertificatePolicy.Rejection? {
        guard case .rejected(let reason) = decision else { return nil }
        return reason
    }

    /// 接続を続けてよいか。
    func verify(_ trust: SecTrust) -> Bool {
        // 発行元の証明書を探しに、外のネットワークへ出ないようにする。
        SecTrustSetNetworkFetchAllowed(trust, false)
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first,
              let summary = try? CertificateSummary(der: SecCertificateCopyData(leaf) as Data)
        else {
            decision = .rejected(.unreadable)
            return false
        }
        certificate = summary
        onCertificate?(summary)
        let result = policy.evaluate(summary)
        decision = result
        switch result {
        case .accepted, .acceptedExpired: return true
        case .rejected: return false
        }
    }

    /// 成立した通信の内容。証明書の判定を通っていなければ nil。
    func details(engine: TLSEngine, protocolName: String, cipherSuite: UInt16) -> TLSDetails? {
        guard let certificate, let decision, decision == .accepted || decision == .acceptedExpired
        else { return nil }
        return TLSDetails(
            engine: engine,
            protocolName: protocolName,
            cipherName: CipherSuites.name(of: cipherSuite),
            certificate: certificate,
            usedExpiredCertificate: decision == .acceptedExpired
        )
    }

    /// Network.framework 用のTLSの設定。
    func makeTLSOptions(queue: DispatchQueue) -> NWProtocolTLS.Options {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        // 960はTLS 1.2まで。1.3の新しい拡張を送らないことで、挨拶文も小さく保つ。
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)
        for suite in CipherSuites.offered {
            sec_protocol_options_append_tls_ciphersuite(options, suite)
        }
        // 前回の結果を使い回さず、毎回かならず証明書を確かめる。
        sec_protocol_options_set_tls_resumption_enabled(options, false)
        sec_protocol_options_set_tls_tickets_enabled(options, false)
        sec_protocol_options_set_verify_block(options, { [self] _, trust, complete in
            complete(verify(sec_trust_copy_ref(trust).takeRetainedValue()))
        }, queue)
        return tls
    }
}
