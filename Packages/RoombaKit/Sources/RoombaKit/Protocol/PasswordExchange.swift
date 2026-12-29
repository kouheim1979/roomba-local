import Foundation

/// HOMEボタン長押しのあとに、本体から認証情報を受け取る手順の電文。
///
/// dorita980 と roombapy の公開実装で確認した仕様:
/// * 要求は `f0 05 ef cc 3b 29 00`（MQTTの予約パケット種別を使った独自電文）
/// * 応答は `f0 <長さ> ef cc 3b 29 00 <パスワード>`
/// * 受け渡しできない状態では `f0 05 ef cc 3b 29 03` が返る
public enum PasswordExchange {
    public static let request = Data([0xF0, 0x05, 0xEF, 0xCC, 0x3B, 0x29, 0x00])

    private static let magic: [UInt8] = [0xEF, 0xCC, 0x3B, 0x29]

    public enum Reply: Equatable, Sendable {
        /// まだ全部届いていない。
        case incomplete
        case password(String)
        /// 本体が受け渡しモードになっていない、または機種が対応していない。
        case unavailable
        case malformed
    }

    public static func parse(_ bytes: [UInt8]) -> Reply {
        guard let first = bytes.first else { return .incomplete }
        guard first == 0xF0 else { return .malformed }
        guard bytes.count >= 2 else { return .incomplete }
        let length = Int(bytes[1])
        guard length < 0x80 else { return .malformed }
        guard bytes.count >= 2 + length else { return .incomplete }

        let body = Array(bytes[2..<(2 + length)])
        guard body.count >= 5, Array(body[0..<4]) == magic else { return .malformed }
        guard body[4] == 0x00 else { return .unavailable }

        // 機種によっては末尾にNULが付く。
        var secret = Array(body[5...])
        while secret.last == 0 { secret.removeLast() }
        guard !secret.isEmpty else { return .unavailable }
        guard secret.allSatisfy({ (0x21...0x7E).contains($0) }) else { return .malformed }
        return .password(String(decoding: secret, as: UTF8.self))
    }
}
