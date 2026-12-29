import CryptoKit
import Foundation

/// 本体が提示したサーバー証明書の要点。
public struct CertificateSummary: Codable, Sendable, Equatable {
    /// 証明書の持ち主の名前（CN）。960では `Roomba-<BLID>`。
    public let subject: String?
    /// 発行者の名前（CN）。
    public let issuer: String?
    public let notBefore: Date
    public let notAfter: Date
    /// 証明書全体のSHA-256。登録した本体かどうかの照合に使う。
    public let fingerprint: String

    public init(
        subject: String?,
        issuer: String?,
        notBefore: Date,
        notAfter: Date,
        fingerprint: String
    ) {
        self.subject = subject
        self.issuer = issuer
        self.notBefore = notBefore
        self.notAfter = notAfter
        self.fingerprint = fingerprint
    }

    /// DER形式の証明書から読み取る。
    public init(der: Data) throws {
        let fields = try X509Reader.read(der)
        subject = fields.subject
        issuer = fields.issuer
        notBefore = fields.notBefore
        notAfter = fields.notAfter
        fingerprint = SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
    }

    public enum Validity: Sendable, Equatable {
        case valid
        case expired
        case notYetValid
    }

    public func validity(at date: Date = .now) -> Validity {
        if date < notBefore { return .notYetValid }
        if date > notAfter { return .expired }
        return .valid
    }

    /// 画面表示用に4文字ずつ区切った指紋。
    public var formattedFingerprint: String {
        let groups = fingerprint.uppercased().chunked(into: 4)
        return groups.map { String($0) }.chunked(into: 8)
            .map { $0.joined(separator: " ") }
            .joined(separator: "\n")
    }

    /// 証明書の名前に、この本体のBLIDが入っているか。
    public func belongs(to blid: String) -> Bool {
        guard let subject, !blid.isEmpty else { return false }
        return subject.uppercased().hasSuffix("-" + blid.uppercased())
    }
}

// MARK: - DERの読み取り

public enum X509ReadError: Error, Equatable, Sendable {
    case truncated
    case unexpectedStructure
    case unreadableDate
}

/// X.509証明書のうち、名前と有効期間だけを読むための最小限のDERリーダー。
///
/// 検証はしません。表示と照合の材料を取り出すだけです。
enum X509Reader {
    struct Fields {
        var subject: String?
        var issuer: String?
        var notBefore: Date
        var notAfter: Date
    }

    struct Element {
        var tag: UInt8
        var content: ArraySlice<UInt8>
    }

    static func read(_ der: Data) throws -> Fields {
        var outer = [UInt8](der)[...]
        var certificate = try take(&outer, tag: 0x30).content
        var body = try take(&certificate, tag: 0x30).content

        // version は [0] で囲まれた省略可能な項目。
        if body.first == 0xA0 { _ = try take(&body) }
        _ = try take(&body, tag: 0x02) // serialNumber
        _ = try take(&body, tag: 0x30) // signature
        let issuer = try take(&body, tag: 0x30).content
        var validity = try take(&body, tag: 0x30).content
        let subject = try take(&body, tag: 0x30).content

        return Fields(
            subject: try commonName(in: subject),
            issuer: try commonName(in: issuer),
            notBefore: try date(from: take(&validity)),
            notAfter: try date(from: take(&validity))
        )
    }

    static func take(_ bytes: inout ArraySlice<UInt8>, tag expected: UInt8? = nil) throws -> Element {
        guard bytes.count >= 2 else { throw X509ReadError.truncated }
        let tag = bytes.removeFirst()
        if let expected, tag != expected { throw X509ReadError.unexpectedStructure }

        var length = Int(bytes.removeFirst())
        if length & 0x80 != 0 {
            let count = length & 0x7F
            guard (1...4).contains(count) else { throw X509ReadError.unexpectedStructure }
            guard bytes.count >= count else { throw X509ReadError.truncated }
            length = 0
            for _ in 0..<count { length = length << 8 | Int(bytes.removeFirst()) }
        }
        guard bytes.count >= length else { throw X509ReadError.truncated }
        let content = bytes.prefix(length)
        bytes = bytes.dropFirst(length)
        return Element(tag: tag, content: content)
    }

    /// Name の中から CN（OID 2.5.4.3）を探す。
    static func commonName(in name: ArraySlice<UInt8>) throws -> String? {
        var rest = name
        while !rest.isEmpty {
            var group = try take(&rest, tag: 0x31).content
            while !group.isEmpty {
                var pair = try take(&group, tag: 0x30).content
                let identifier = try take(&pair, tag: 0x06).content
                let value = try take(&pair)
                if Array(identifier) == [0x55, 0x04, 0x03] {
                    if value.tag == 0x1E { // BMPString（UTF-16）
                        return String(bytes: value.content, encoding: .utf16BigEndian)
                    }
                    return String(decoding: value.content, as: UTF8.self)
                }
            }
        }
        return nil
    }

    static func date(from element: Element) throws -> Date {
        let text = String(decoding: element.content, as: UTF8.self)
        let digits = text.hasSuffix("Z") ? String(text.dropLast()) : ""
        guard digits.allSatisfy(\.isASCII), digits.allSatisfy(\.isNumber) else {
            throw X509ReadError.unreadableDate
        }

        let full: String
        switch (element.tag, digits.count) {
        case (0x17, 12):
            // UTCTime は年が2桁。50未満は2000年代（RFC 5280）。
            let year = Int(digits.prefix(2)) ?? 0
            full = (year < 50 ? "20" : "19") + digits
        case (0x18, 14):
            full = digits
        default:
            throw X509ReadError.unreadableDate
        }

        let numbers = Array(full).compactMap(\.wholeNumberValue)
        func value(_ start: Int, _ length: Int) -> Int {
            numbers[start..<(start + length)].reduce(0) { $0 * 10 + $1 }
        }
        var components = DateComponents()
        components.year = value(0, 4)
        components.month = value(4, 2)
        components.day = value(6, 2)
        components.hour = value(8, 2)
        components.minute = value(10, 2)
        components.second = value(12, 2)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        guard components.isValidDate(in: calendar), let date = calendar.date(from: components) else {
            throw X509ReadError.unreadableDate
        }
        return date
    }
}

private extension Collection {
    /// 先頭から決まった数ずつに分ける。
    func chunked(into size: Int) -> [SubSequence] {
        var chunks: [SubSequence] = []
        var start = startIndex
        while start != endIndex {
            let end = index(start, offsetBy: size, limitedBy: endIndex) ?? endIndex
            chunks.append(self[start..<end])
            start = end
        }
        return chunks
    }
}
