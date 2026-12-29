import Foundation
import Network
import Security

/// 成立した暗号化通信の内容。
public struct TLSDetails: Sendable, Equatable {
    public let protocolName: String
    public let cipherName: String
    public let certificate: CertificateSummary?
    /// 期限切れを、利用者の許可のもとで通したか。
    public let usedExpiredCertificate: Bool
}

/// TLSの設定を作り、証明書を方針に照らして判定する。
///
/// 判定は必ず `queue` 上で行われます。インスタンスは1回の接続ごとに作ってください。
final class TLSInspector: @unchecked Sendable {
    private let policy: CertificatePolicy
    private(set) var certificate: CertificateSummary?
    private(set) var decision: CertificatePolicy.Decision?

    init(policy: CertificatePolicy) {
        self.policy = policy
    }

    /// 960が受け付けるのは、RSA鍵交換の古い暗号方式だけ
    /// （dorita980 の既定値 `AES128-SHA256` と、同プロジェクトの issue #191 で確認）。
    /// より強い方式を先に並べ、本体が対応していればそちらが選ばれるようにする。
    private static let cipherSuites: [tls_ciphersuite_t] = [
        .ECDHE_RSA_WITH_AES_256_GCM_SHA384,
        .ECDHE_RSA_WITH_AES_128_GCM_SHA256,
        .RSA_WITH_AES_256_GCM_SHA384,
        .RSA_WITH_AES_128_GCM_SHA256,
        .RSA_WITH_AES_256_CBC_SHA256,
        .RSA_WITH_AES_128_CBC_SHA256,
        .RSA_WITH_AES_256_CBC_SHA,
        .RSA_WITH_AES_128_CBC_SHA
    ]

    func makeParameters(queue: DispatchQueue) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        // 960はTLS 1.2まで。1.3の新しい拡張を送らないことで、挨拶文も小さく保つ。
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)
        for suite in Self.cipherSuites {
            sec_protocol_options_append_tls_ciphersuite(options, suite)
        }
        // 前回の結果を使い回さず、毎回かならず証明書を確かめる。
        sec_protocol_options_set_tls_resumption_enabled(options, false)
        sec_protocol_options_set_tls_tickets_enabled(options, false)
        sec_protocol_options_set_verify_block(options, { [self] _, trust, complete in
            complete(verify(sec_trust_copy_ref(trust).takeRetainedValue()))
        }, queue)

        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = 10
        tcp.noDelay = true

        let parameters = NWParameters(tls: tls, tcp: tcp)
        // 自宅の外（モバイル通信やプロキシ）へ出ないようにする。
        parameters.prohibitedInterfaceTypes = [.cellular]
        parameters.preferNoProxies = true
        return parameters
    }

    private func verify(_ trust: SecTrust) -> Bool {
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first,
              let summary = try? CertificateSummary(der: SecCertificateCopyData(leaf) as Data)
        else {
            decision = .rejected(.unreadable)
            return false
        }
        certificate = summary
        let result = policy.evaluate(summary)
        decision = result
        switch result {
        case .accepted, .acceptedExpired: return true
        case .rejected: return false
        }
    }

    /// 接続が成立したあとの内容。判定を通っていなければ nil。
    func details(of connection: NWConnection) -> TLSDetails? {
        guard let decision, decision == .accepted || decision == .acceptedExpired,
              let metadata = connection.metadata(definition: NWProtocolTLS.definition)
                as? NWProtocolTLS.Metadata
        else { return nil }
        let security = metadata.securityProtocolMetadata
        let version = sec_protocol_metadata_get_negotiated_tls_protocol_version(security)
        let suite = sec_protocol_metadata_get_negotiated_tls_ciphersuite(security)
        return TLSDetails(
            protocolName: Self.name(of: version),
            cipherName: Self.name(of: suite),
            certificate: certificate,
            usedExpiredCertificate: decision == .acceptedExpired
        )
    }

    /// 接続エラーを、証明書の判定結果と合わせて解釈する。
    func explain(_ error: NWError) -> ConnectionFailure {
        if case .rejected(let reason) = decision { return .certificateRejected(reason) }
        return ConnectionFailure(error)
    }

    private static func name(of version: tls_protocol_version_t) -> String {
        switch version {
        case .TLSv12: "TLS 1.2"
        case .TLSv13: "TLS 1.3"
        default: "0x" + String(version.rawValue, radix: 16)
        }
    }

    private static func name(of suite: tls_ciphersuite_t) -> String {
        switch suite {
        case .ECDHE_RSA_WITH_AES_256_GCM_SHA384: "ECDHE_RSA_WITH_AES_256_GCM_SHA384"
        case .ECDHE_RSA_WITH_AES_128_GCM_SHA256: "ECDHE_RSA_WITH_AES_128_GCM_SHA256"
        case .RSA_WITH_AES_256_GCM_SHA384: "RSA_WITH_AES_256_GCM_SHA384"
        case .RSA_WITH_AES_128_GCM_SHA256: "RSA_WITH_AES_128_GCM_SHA256"
        case .RSA_WITH_AES_256_CBC_SHA256: "RSA_WITH_AES_256_CBC_SHA256"
        case .RSA_WITH_AES_128_CBC_SHA256: "RSA_WITH_AES_128_CBC_SHA256"
        case .RSA_WITH_AES_256_CBC_SHA: "RSA_WITH_AES_256_CBC_SHA"
        case .RSA_WITH_AES_128_CBC_SHA: "RSA_WITH_AES_128_CBC_SHA"
        default: "0x" + String(suite.rawValue, radix: 16)
        }
    }
}

public extension NWEndpoint {
    static func robot(host: String, port: UInt16) -> NWEndpoint? {
        guard let port = NWEndpoint.Port(rawValue: port), !host.isEmpty else { return nil }
        return .hostPort(host: NWEndpoint.Host(host), port: port)
    }
}
