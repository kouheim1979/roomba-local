import Foundation
import Security
import Testing
@testable import RoombaKit

@Suite("証明書の読み取りと判定")
struct CertificateTests {
    private let certificate: CertificateSummary

    init() throws {
        certificate = try CertificateSummary(der: TestData.expiredCertificate)
    }

    @Test("名前・期限・指紋を読み取る")
    func summary() {
        #expect(certificate.subject == "Roomba-0123456789ABCDEF")
        #expect(certificate.issuer == "Fake Roomba CA")
        #expect(certificate.fingerprint == TestData.expiredCertificateFingerprint)
        #expect(certificate.notBefore == Date(timeIntervalSince1970: 1_433_116_800))
        #expect(certificate.notAfter == Date(timeIntervalSince1970: 1_748_736_000))
    }

    @Test("画面に出す指紋は、4文字ずつ・8組ごとに改行する")
    func fingerprintLayout() {
        let lines = certificate.formattedFingerprint.split(separator: "\n")
        #expect(lines.count == 2)
        #expect(lines.allSatisfy { $0.split(separator: " ").map(\.count) == Array(repeating: 4, count: 8) })
        #expect(
            certificate.formattedFingerprint.filter(\.isHexDigit).lowercased() == TestData.expiredCertificateFingerprint
        )
    }

    @Test("期限の読み取りがiOS標準の機能と一致する")
    func matchesSecurityFramework() throws {
        let native = try #require(
            SecCertificateCreateWithData(nil, TestData.expiredCertificate as CFData)
        )
        let nativeStart = SecCertificateCopyNotValidBeforeDate(native) as Date?
        let nativeEnd = SecCertificateCopyNotValidAfterDate(native) as Date?
        #expect(certificate.notBefore == nativeStart)
        #expect(certificate.notAfter == nativeEnd)
    }

    @Test("途中で切れた証明書は読み取らない", arguments: [0, 1, 10, 200])
    func truncated(length: Int) {
        #expect(throws: X509ReadError.self) {
            try CertificateSummary(der: TestData.expiredCertificate.prefix(length))
        }
    }

    @Test("証明書の名前がBLIDと合うかを確かめる")
    func ownership() {
        #expect(certificate.belongs(to: "0123456789abcdef"))
        #expect(!certificate.belongs(to: "FFFFFFFFFFFFFFFF"))
        #expect(!certificate.belongs(to: ""))
    }

    private let duringValidity = Date(timeIntervalSince1970: 1_600_000_000)
    private let afterExpiry = Date(timeIntervalSince1970: 1_790_000_000)

    private func pinned(_ fingerprint: String, allowsExpired: Bool = false) -> CertificatePolicy {
        CertificatePolicy(mode: .pinned(fingerprint: fingerprint, allowsExpired: allowsExpired))
    }

    @Test("指紋が一致し、期限内なら通す")
    func accepts() {
        let policy = pinned(TestData.expiredCertificateFingerprint)
        #expect(policy.evaluate(certificate, at: duringValidity) == .accepted)
    }

    @Test("期限切れは既定で拒否し、許可があるときだけ通す")
    func expiry() {
        #expect(
            pinned(TestData.expiredCertificateFingerprint).evaluate(certificate, at: afterExpiry)
                == .rejected(.expired(since: certificate.notAfter))
        )
        #expect(
            pinned(TestData.expiredCertificateFingerprint, allowsExpired: true)
                .evaluate(certificate, at: afterExpiry) == .acceptedExpired
        )
    }

    @Test("指紋が違えば、期限切れを許可していても拒否する")
    func mismatchAlwaysRejected() {
        let policy = pinned(String(repeating: "0", count: 64), allowsExpired: true)
        #expect(policy.evaluate(certificate, at: duringValidity) == .rejected(.fingerprintMismatch))
        #expect(policy.evaluate(certificate, at: afterExpiry) == .rejected(.fingerprintMismatch))
    }

    @Test("有効になる前の証明書は拒否する")
    func notYetValid() {
        let policy = pinned(certificate.fingerprint, allowsExpired: true)
        #expect(
            policy.evaluate(certificate, at: Date(timeIntervalSince1970: 0))
                == .rejected(.notYetValid(until: certificate.notBefore))
        )
    }
}

@Suite("機密情報の扱い")
struct ConfidentialityTests {
    @Test("認証情報を文字列にしても中身が出ない")
    func credentialsAreRedacted() {
        let credentials = RobotCredentials(blid: TestData.blid, password: TestData.password)
        var dumped = ""
        dump(credentials, to: &dumped)
        for text in ["\(credentials)", String(reflecting: credentials), String(describing: credentials), dumped] {
            #expect(!text.contains(TestData.blid))
            #expect(!text.contains("DummyPassword"))
        }
    }

    @Test("識別番号とアドレスを伏せ字にする")
    func masking() {
        #expect(Masking.identifier(TestData.blid) == "••••CDEF")
        #expect(Masking.identifier("AB") == "••••")
        #expect(Masking.address("192.0.2.45") == "x.x.x.45")
    }

    @Test("入力の誤りを日本語で知らせる")
    func validation() {
        #expect(RobotCredentials.validationMessage(blid: TestData.blid, password: "x") == nil)
        #expect(RobotCredentials.validationMessage(blid: "", password: "x") != nil)
        #expect(RobotCredentials.validationMessage(blid: "XYZ", password: "x") != nil)
        #expect(RobotCredentials.validationMessage(blid: "0123", password: "x") != nil)
        #expect(RobotCredentials.validationMessage(blid: TestData.blid, password: " ") != nil)
    }
}
