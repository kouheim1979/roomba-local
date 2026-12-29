import Foundation
import Network
import Security

/// 接続できない・続けられない理由。
public enum ConnectionFailure: Error, Sendable, Equatable {
    case wifiUnavailable
    case localNetworkDenied
    /// 宛先から返事がない。電源オフ、アドレス違い、別のネットワークなど。
    case noResponse
    /// 8883番への接続を断られた。ほかの機器が接続中か、前の接続の片づけが終わっていない。
    case connectionRefused
    /// 暗号化の準備の途中で切られた。証明書や暗号方式の話に進む前後のどちらもありうる。
    case closedDuringHandshake
    case tlsHandshakeFailed(code: Int32)
    /// 証明書は届いたが、暗号化通信の準備が終わらない。
    case tlsStalled
    case certificateRejected(CertificatePolicy.Rejection)
    /// CONNACK のエラーコード。
    case loginRejected(code: UInt8)
    /// ログイン要求に返事がない、または返事の前に切られた。
    case loginUnanswered
    /// 本体側から切断された。
    case closedByRobot
    /// ログインできても、すぐに切られることが続いている。
    case contention
    /// つながったまま、長い間なにも届かない。
    case silent
    case malformedData
    case notConnected
    case other(String)

    init(_ error: NWError) {
        switch error {
        case .posix(let code):
            switch code {
            case .ECONNREFUSED:
                self = .connectionRefused
            case .ETIMEDOUT, .EHOSTUNREACH, .EHOSTDOWN, .ENETUNREACH, .EADDRNOTAVAIL:
                self = .noResponse
            case .ENETDOWN:
                self = .wifiUnavailable
            case .ECONNRESET, .EPIPE, .ENOTCONN, .ECONNABORTED:
                self = .closedByRobot
            default:
                self = .other("POSIX \(code.rawValue)")
            }
        case .tls(let status):
            switch status {
            case errSSLClosedGraceful, errSSLClosedAbort, errSSLClosedNoNotify:
                self = .closedByRobot
            default:
                self = .tlsHandshakeFailed(code: status)
            }
        case .dns(let code):
            // -65570 は「ローカルネットワークの利用が許可されていない」。
            self = Int(code) == -65570 ? .localNetworkDenied : .noResponse
        default:
            self = .other("Network")
        }
    }
}

public extension ConnectionFailure {
    var title: String {
        switch self {
        case .wifiUnavailable: "iPhoneがWi-Fiにつながっていません"
        case .localNetworkDenied: "ローカルネットワークの利用が許可されていません"
        case .noResponse: "ルンバから返事がありません"
        case .connectionRefused: "ルンバに接続を断られました"
        case .closedDuringHandshake: "暗号化の準備中に、ルンバ側から切られました"
        case .tlsHandshakeFailed: "暗号化通信を始められませんでした"
        case .tlsStalled: "暗号化通信の準備が途中で止まりました"
        case .certificateRejected(let reason): reason.title
        case .loginRejected(code: 4): "認証情報が受け付けられませんでした"
        case .loginRejected(code: 5): "ルンバがログインを許可しませんでした"
        case .loginRejected: "ルンバがログインを断りました"
        case .loginUnanswered: "ログインの返事がありません"
        case .closedByRobot: "ルンバ側から通信が切られました"
        case .contention: "ほかのアプリと接続を取り合っています"
        case .silent: "ルンバからの通信が途絶えました"
        case .malformedData: "ルンバから読み取れないデータが届きました"
        case .notConnected: "ルンバに接続していません"
        case .other: "通信エラーが起きました"
        }
    }

    var advice: String {
        switch self {
        case .wifiUnavailable:
            "コントロールセンターでWi-Fiをオンにし、ルンバと同じ自宅のWi-Fiにつないでください。つながると、自動で接続し直します。"
        case .localNetworkDenied:
            "iPhoneの「設定」→「プライバシーとセキュリティ」→「ローカルネットワーク」で、このアプリをオンにしてください。"
        case .noResponse:
            "ルンバの電源、IPアドレス、iPhoneとルンバが同じWi-Fiにいるかを確かめてください。VPNを使っている場合は切ってください。"
        case .connectionRefused:
            "ルンバが同時に受け付ける接続は1台だけです。純正アプリ（ほかの家族の端末も）を完全に終了し、30秒ほど待ってください。それでも断られるときは、CLEANボタンを約10秒押して本体を再起動してください。"
        case .closedDuringHandshake:
            "ほかのアプリが接続中か、暗号方式が合っていない可能性があります。純正アプリを完全に終了してください。続くようなら「通信診断」を実行してください。"
        case .tlsHandshakeFailed(let code):
            "iPhoneとルンバが対応する暗号方式が合わない可能性があります（コード \(code)）。「通信診断」の結果を確認してください。"
        case .tlsStalled:
            "ルンバの処理が追いついていない可能性があります。1分ほど待ち、続くようなら本体を再起動してください。"
        case .certificateRejected(let reason):
            reason.advice
        case .loginRejected(code: 4):
            "保存しているBLIDかパスワードが本体と合っていません。「設定」から認証情報を取り直してください。"
        case .loginRejected(code: 5):
            "純正アプリが接続中のときにも、この返答になることがあります。純正アプリを完全に終了してください。続くようなら、BLIDかパスワードが合っていません。「設定」から認証情報を取り直してください。"
        case .loginRejected(let code):
            "本体の返答コードは \(code) です。ほかのアプリを終了し、続くようなら本体を再起動してください。"
        case .loginUnanswered:
            "ほかのアプリが接続中か、本体の処理が止まっている可能性があります。純正アプリを終了し、続くようなら本体を再起動してください。"
        case .closedByRobot:
            "ほかのアプリが接続した可能性があります。純正アプリを終了してください。自動でつなぎ直します。"
        case .contention:
            "つながってもすぐに切られることが続いたため、自動での再接続を止めました。純正アプリやスマートホームの連携を終了してから、「つなぎ直す」を押してください。"
        case .silent:
            "Wi-Fiの電波が弱い可能性があります。自動でつなぎ直します。"
        case .malformedData:
            "一時的な乱れの可能性があります。続くようなら本体を再起動してください。"
        case .notConnected:
            "接続が完了してから操作してください。"
        case .other(let detail):
            "しばらく待ってからやり直してください（\(detail)）。"
        }
    }

    /// 待てば直る見込みがあるか。
    ///
    /// 認証や証明書の問題は、待っても直らないため利用者の判断を待ちます。
    /// 実際にいつ・何回つなぎ直すかは `ReconnectPolicy` が決めます。
    var isTemporary: Bool {
        switch self {
        case .certificateRejected, .loginRejected, .localNetworkDenied, .tlsHandshakeFailed, .contention:
            false
        default:
            true
        }
    }

    /// ほかのアプリとの接続競合が疑われるか。
    var suggestsConflict: Bool {
        switch self {
        case .connectionRefused, .closedDuringHandshake, .loginRejected(code: 5), .loginUnanswered,
             .closedByRobot, .contention:
            true
        default:
            false
        }
    }

    /// 本体の8883番までは届いていた、と言える失敗か。
    var reachedRobot: Bool {
        switch self {
        case .closedDuringHandshake, .tlsHandshakeFailed, .tlsStalled, .certificateRejected,
             .loginRejected, .loginUnanswered, .closedByRobot, .contention, .silent, .malformedData:
            true
        case .wifiUnavailable, .localNetworkDenied, .noResponse, .connectionRefused, .notConnected, .other:
            false
        }
    }
}

public extension CertificatePolicy.Rejection {
    var title: String {
        switch self {
        case .fingerprintMismatch: "登録した本体と証明書が一致しません"
        case .expired: "本体の証明書の有効期限が切れています"
        case .notYetValid: "本体の証明書がまだ有効になっていません"
        case .unreadable: "本体の証明書を読み取れませんでした"
        }
    }

    var advice: String {
        switch self {
        case .fingerprintMismatch:
            "同じアドレスに別の機器がいるか、本体の証明書が変わっています。安全のため操作を止めました。心当たりがなければ接続しないでください。"
        case .expired(let date):
            "\(date.formatted(date: .numeric, time: .omitted)) に期限が切れています。安全のため操作を止めました。期限切れは本体側では直せません。指紋が登録時と一致する場合に限って接続を許可するには、「設定」→「この本体の証明書」を開いてください。"
        case .notYetValid(let date):
            "有効になるのは \(date.formatted(date: .numeric, time: .omitted)) です。iPhoneの日付と時刻が正しいか確かめてください。"
        case .unreadable:
            "証明書の形式が想定と異なります。安全のため操作を止めました。"
        }
    }
}
