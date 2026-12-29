import Foundation

/// 通信が切れたあと、いつ・どうつなぎ直すかの判断。
///
/// 計算だけを行い、通信には触れません。もとにした公開情報：
///
/// * 切断の直後は、次の接続が断られ、3〜5秒後にはつながる
///   （i7で6回中6回。asnowfix/home-automation の実測）
/// * 純正アプリが接続中だと、接続の拒否か、ログインの拒否（5番）になる
///   （L4DK/Roomba-900-Local-Connect）
/// * 本体につなぐアプリはどれも同じ名前（BLID）を名乗るため、後から来たほうが
///   先の接続を切る形の取り合いになりうる（MQTT 3.1.1 の 3.1.4）
/// * 待ち時間は倍々に延ばし、少しずらす（roombapy）
public struct ReconnectPolicy: Sendable, Equatable {
    public struct Plan: Sendable, Equatable {
        public var delay: TimeInterval
        /// よくある短い待ちなので、画面では「失敗」ではなく「準備中」として扱う。
        public var isQuiet = false
        /// 暗号化の仕組みを、もう一方に切り替える。
        public var switchesEngine = false
        /// 本体のIPアドレスが変わっていないか探す。
        public var looksUpAddress = false
    }

    public enum Decision: Sendable, Equatable {
        case retry(Plan)
        /// Wi-Fiが使えるようになるまで待ってから、つなぎ直す。
        case waitForNetwork
        /// 自動ではつなぎ直さず、利用者の判断を待つ。
        case stop(ConnectionFailure)
    }

    /// 切断のあと、本体が接続枠を空けるまでの目安（秒）。
    public static let slotRelease: TimeInterval = 4
    /// これより短く切れた接続は、取り合いを疑う（秒）。
    static let shortSession: TimeInterval = 60
    /// これより長く続いた接続のあとは、待ち時間を最初に戻す（秒）。
    static let stableSession: TimeInterval = 120

    private var failures = 0
    private var refusals = 0
    private var loginRefusals = 0
    private var shortSessions = 0
    private var unanswered = 0
    private var hasSwitchedEngine = false

    public init() {}

    /// 切れたとき、つながらなかったときに呼ぶ。
    ///
    /// - Parameters:
    ///   - secondsOnline: ログインしてから切れるまでの秒数。ログインできていなければ nil。
    ///   - jitter: 0〜1。待ち時間をずらす量。
    public mutating func next(
        after failure: ConnectionFailure,
        secondsOnline: TimeInterval?,
        jitter: Double = .random(in: 0...1)
    ) -> Decision {
        if let secondsOnline {
            refusals = 0
            loginRefusals = 0
            unanswered = 0
            hasSwitchedEngine = false
            if secondsOnline >= Self.stableSession {
                failures = 0
                shortSessions = 0
            }
        }

        switch failure {
        case .wifiUnavailable:
            return .waitForNetwork

        case .connectionRefused:
            refusals += 1
            if refusals <= 2 { return .retry(Plan(delay: Self.slotRelease, isQuiet: true)) }

        case .loginRejected(code: 5):
            loginRefusals += 1
            guard loginRefusals < 3 else { return .stop(failure) }
            return .retry(Plan(delay: 15))

        case .tlsHandshakeFailed:
            guard !hasSwitchedEngine else { return .stop(failure) }
            hasSwitchedEngine = true
            return .retry(Plan(delay: Self.slotRelease, isQuiet: true, switchesEngine: true))

        case .closedDuringHandshake, .tlsStalled:
            // 競合や本体の遅れと、暗号方式の不一致の、どれもありうる。仕組みを替えながら続ける。
            let isFirst = !hasSwitchedEngine
            hasSwitchedEngine = true
            var plan = isFirst ? Plan(delay: Self.slotRelease, isQuiet: true) : backoff(jitter)
            plan.switchesEngine = true
            return .retry(plan)

        case .closedByRobot:
            if let secondsOnline, secondsOnline < Self.shortSession {
                shortSessions += 1
                if shortSessions >= 3 { return .stop(.contention) }
            }

        case .noResponse:
            unanswered += 1
            var plan = backoff(jitter)
            plan.looksUpAddress = unanswered % 3 == 2
            return .retry(plan)

        default:
            guard failure.isTemporary else { return .stop(failure) }
        }
        return .retry(backoff(jitter))
    }

    /// 2秒から始め、失敗のたびに倍にする。上限は60秒。
    private mutating func backoff(_ jitter: Double) -> Plan {
        failures += 1
        let base = min(60, pow(2, Double(min(failures, 6))))
        return Plan(delay: base * (0.8 + 0.4 * min(1, max(0, jitter))))
    }
}
