import Foundation

/// 本体に接続するための認証情報。保存先はKeychainだけ。
///
/// うっかりログや画面に出ないよう、文字列化しても中身は表示しません。
public struct RobotCredentials: Codable, Sendable, Equatable {
    /// 本体識別番号。MQTTのユーザー名とクライアントIDを兼ねる。
    public let blid: String
    public let password: String

    public init(blid: String, password: String) {
        self.blid = blid
        self.password = password
    }

    /// 入力された値の形式を確かめる。問題があれば日本語で返す。
    public static func validationMessage(blid: String, password: String) -> String? {
        let blid = blid.trimmingCharacters(in: .whitespacesAndNewlines)
        let password = password.trimmingCharacters(in: .whitespacesAndNewlines)
        if blid.isEmpty { return "BLIDを入力してください。" }
        guard blid.allSatisfy(\.isHexDigit) else {
            return "BLIDは0〜9とA〜Fだけでできています。入力を確かめてください。"
        }
        guard blid.count == 16 || blid.count == 32 else {
            return "BLIDは16文字（機種により32文字）です。いまは\(blid.count)文字です。"
        }
        if password.isEmpty { return "パスワードを入力してください。" }
        return nil
    }
}

extension RobotCredentials: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "RobotCredentials(非表示)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

public enum Masking {
    /// 識別番号の末尾4文字だけを残す。
    public static func identifier(_ value: String) -> String {
        guard value.count > 4 else { return "••••" }
        return "••••" + value.suffix(4)
    }

    /// 端末のアドレスの一部だけを残す（診断結果を共有するとき用）。
    public static func address(_ value: String) -> String {
        let parts = value.split(separator: ".")
        guard parts.count == 4 else { return "（非表示）" }
        return "x.x.x.\(parts[3])"
    }
}
