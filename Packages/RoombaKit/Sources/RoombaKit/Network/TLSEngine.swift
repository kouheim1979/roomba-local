import Foundation
import LegacyTLS
import Network
import Security

/// 暗号化通信に使う、iOS標準の仕組み。
///
/// iOS 26.5 と macOS 26.7 で実測したところ（2026年12月）、Network.framework は
/// AES-CBC-SHA256 の暗号方式（0x003C・0x003D）を指定しても相手に伝えませんでした。
/// 0x003C は、dorita980 が960との接続に使う既定の方式です。
/// ほかの方式でつながらない本体に備え、0x003C を扱える旧来の仕組みも用意しています。
///
/// どちらを使っても、証明書の確認は同じ手順（`CertificatePolicy`）で行います。
public enum TLSEngine: String, Codable, Sendable, CaseIterable {
    /// Network.framework
    case modern
    /// SecureTransport
    case legacy

    public var alternative: TLSEngine { self == .modern ? .legacy : .modern }

    public var title: String {
        switch self {
        case .modern: "標準方式"
        case .legacy: "互換方式"
        }
    }
}

/// 本体に提案する暗号方式。強いものから順に並べる。
///
/// 960が受け付けるのはRSA鍵交換の方式だけです（dorita980 issue #191）。
/// ECDHEは、対応する本体なら前方秘匿性のある方式が選ばれるように入れています。
enum CipherSuites {
    static let offered: [tls_ciphersuite_t] = [
        .ECDHE_RSA_WITH_AES_256_GCM_SHA384,
        .ECDHE_RSA_WITH_AES_128_GCM_SHA256,
        .RSA_WITH_AES_256_GCM_SHA384,
        .RSA_WITH_AES_128_GCM_SHA256,
        .RSA_WITH_AES_256_CBC_SHA256,
        .RSA_WITH_AES_128_CBC_SHA256,
        .RSA_WITH_AES_256_CBC_SHA,
        .RSA_WITH_AES_128_CBC_SHA
    ]

    static func name(of code: UInt16) -> String {
        switch code {
        case 0xC030: "ECDHE_RSA_WITH_AES_256_GCM_SHA384"
        case 0xC02F: "ECDHE_RSA_WITH_AES_128_GCM_SHA256"
        case 0x009D: "RSA_WITH_AES_256_GCM_SHA384"
        case 0x009C: "RSA_WITH_AES_128_GCM_SHA256"
        case 0x003D: "RSA_WITH_AES_256_CBC_SHA256"
        case 0x003C: "RSA_WITH_AES_128_CBC_SHA256"
        case 0x0035: "RSA_WITH_AES_256_CBC_SHA"
        case 0x002F: "RSA_WITH_AES_128_CBC_SHA"
        default: "0x" + String(code, radix: 16, uppercase: true)
        }
    }
}

/// C で書いた `LegacyTLS` を、Swiftから安全に使うための入れ物。
///
/// 通信はしません。暗号文を受け取って平文にし、平文を受け取って暗号文にするだけです。
final class LegacyTLSContext {
    enum Step {
        case needsData
        /// 本体の証明書が届いた。確かめて問題がなければ、もう一度 `handshake()` を呼ぶ。
        case checkCertificate(SecTrust)
        case finished
        case failed(OSStatus)
    }

    enum Output {
        case plaintext(Data)
        /// 相手が閉じた。閉じる前に届いていた分を含む。
        case closed(Data)
        case failed(OSStatus)
    }

    private let session: OpaquePointer

    init?(cipherSuites: [UInt16]) {
        guard let session = LegacyTLSSessionCreate(cipherSuites, cipherSuites.count) else {
            return nil
        }
        self.session = session
    }

    deinit {
        LegacyTLSSessionDestroy(session)
    }

    var cipherSuite: UInt16 { LegacyTLSSessionCipherSuite(session) }

    /// 本体から届いた暗号文を渡す。
    func feed(_ data: Data) -> Bool {
        let bytes = [UInt8](data)
        return LegacyTLSSessionFeed(session, bytes, bytes.count)
    }

    func handshake() -> Step {
        var status: OSStatus = 0
        switch LegacyTLSSessionHandshake(session, &status) {
        case .needsData:
            return .needsData
        case .checkCertificate:
            guard let trust = LegacyTLSSessionCopyTrust(session) else { return .failed(errSSLBadCert) }
            return .checkCertificate(trust)
        case .finished:
            return .finished
        case .failed:
            return .failed(status)
        }
    }

    /// 本体へ送るべき暗号文を取り出す。
    func takeOutput() -> Data {
        let length = LegacyTLSSessionOutputLength(session)
        guard length > 0 else { return Data() }
        var bytes = [UInt8](repeating: 0, count: length)
        let count = LegacyTLSSessionTakeOutput(session, &bytes, length)
        return Data(bytes.prefix(count))
    }

    func encrypt(_ data: Data) -> Data? {
        let bytes = [UInt8](data)
        guard LegacyTLSSessionWrite(session, bytes, bytes.count) == errSecSuccess else { return nil }
        return takeOutput()
    }

    func decrypt() -> Output {
        var plaintext = Data()
        var chunk = [UInt8](repeating: 0, count: 16_384)
        while true {
            var count = 0
            var status: OSStatus = 0
            switch LegacyTLSSessionRead(session, &chunk, chunk.count, &count, &status) {
            case .available:
                plaintext.append(contentsOf: chunk.prefix(count))
            case .needsData:
                return .plaintext(plaintext)
            case .closed:
                return .closed(plaintext)
            case .failed:
                return .failed(status)
            }
        }
    }

    /// 閉じる合図の暗号文。
    func closeNotify() -> Data {
        LegacyTLSSessionClose(session)
        return takeOutput()
    }
}
