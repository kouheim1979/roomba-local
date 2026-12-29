import Foundation
import Testing
@testable import RoombaKit

@Suite("つなぎ直しの判断")
struct ReconnectPolicyTests {
    private func plan(_ decision: ReconnectPolicy.Decision) -> ReconnectPolicy.Plan? {
        guard case .retry(let plan) = decision else { return nil }
        return plan
    }

    @Test("待ち時間は倍々に延び、60秒で頭打ちになる")
    func backoff() {
        var policy = ReconnectPolicy()
        let delays = (0..<8).map { _ in
            plan(policy.next(after: .silent, secondsOnline: nil, jitter: 0.5))?.delay
        }
        #expect(delays == [2, 4, 8, 16, 32, 60, 60, 60])
    }

    @Test("待ち時間を2割の範囲でずらす")
    func jitter() throws {
        var early = ReconnectPolicy(), late = ReconnectPolicy()
        let first = try #require(plan(early.next(after: .silent, secondsOnline: nil, jitter: 0)))
        let last = try #require(plan(late.next(after: .silent, secondsOnline: nil, jitter: 1)))
        #expect(abs(first.delay - 1.6) < 0.001)
        #expect(abs(last.delay - 2.4) < 0.001)
    }

    @Test("長く続いた接続のあとは、待ち時間を最初に戻す")
    func resetAfterStableSession() {
        var policy = ReconnectPolicy()
        for _ in 0..<5 { _ = policy.next(after: .silent, secondsOnline: nil, jitter: 0.5) }
        #expect(plan(policy.next(after: .silent, secondsOnline: 600, jitter: 0.5))?.delay == 2)
    }

    @Test("切断直後の拒否は、2回まで静かに待つ")
    func refusalAfterDisconnect() {
        var policy = ReconnectPolicy()
        let plans = (0..<3).map { _ in
            plan(policy.next(after: .connectionRefused, secondsOnline: nil, jitter: 0.5))
        }
        #expect(plans.map { $0?.isQuiet } == [true, true, false])
        #expect(plans[0]?.delay == ReconnectPolicy.slotRelease)
    }

    @Test("ログインの拒否5番は純正アプリとの競合もあるため、2回だけやり直す")
    func notAuthorized() {
        var policy = ReconnectPolicy()
        let failure = ConnectionFailure.loginRejected(code: 5)
        #expect(plan(policy.next(after: failure, secondsOnline: nil))?.delay == 15)
        #expect(plan(policy.next(after: failure, secondsOnline: nil))?.delay == 15)
        #expect(policy.next(after: failure, secondsOnline: nil) == .stop(failure))
    }

    @Test("待っても直らない問題では、つなぎ直さない", arguments: [
        ConnectionFailure.loginRejected(code: 4),
        .localNetworkDenied,
        .certificateRejected(.fingerprintMismatch),
        .certificateRejected(.expired(since: .distantPast))
    ])
    func permanentFailures(failure: ConnectionFailure) {
        var policy = ReconnectPolicy()
        #expect(policy.next(after: failure, secondsOnline: nil) == .stop(failure))
    }

    @Test("暗号方式が合わなければ、もう一方の仕組みを1回だけ試す")
    func engineFallback() {
        var policy = ReconnectPolicy()
        let failure = ConnectionFailure.tlsHandshakeFailed(code: -9824)
        #expect(plan(policy.next(after: failure, secondsOnline: nil))?.switchesEngine == true)
        #expect(policy.next(after: failure, secondsOnline: nil) == .stop(failure))
    }

    @Test("暗号化の途中で切られるか黙り込まれたら、仕組みを替えながら続ける", arguments: [
        ConnectionFailure.closedDuringHandshake, .tlsStalled
    ])
    func engineAlternation(failure: ConnectionFailure) {
        var policy = ReconnectPolicy()
        let plans = (0..<3).map { _ in plan(policy.next(after: failure, secondsOnline: nil, jitter: 0.5)) }
        #expect(plans.map { $0?.switchesEngine } == [true, true, true])
        #expect(plans.map { $0?.isQuiet } == [true, false, false])
        #expect(plans.map { $0?.delay } == [ReconnectPolicy.slotRelease, 2, 4])
    }

    @Test("ログインしてもすぐ切られることが3回続いたら、取り合いとみなして止める")
    func contention() {
        var policy = ReconnectPolicy()
        #expect(plan(policy.next(after: .closedByRobot, secondsOnline: 5)) != nil)
        #expect(plan(policy.next(after: .closedByRobot, secondsOnline: 8)) != nil)
        #expect(policy.next(after: .closedByRobot, secondsOnline: 3) == .stop(.contention))
    }

    @Test("返事がない状態が続いたら、アドレスの変更を疑って探し直す")
    func addressLookup() {
        var policy = ReconnectPolicy()
        let lookups = (0..<6).map { _ in
            plan(policy.next(after: .noResponse, secondsOnline: nil))?.looksUpAddress
        }
        #expect(lookups == [false, true, false, false, true, false])
    }

    @Test("Wi-Fiがなければ、つながるまで待つ")
    func noWiFi() {
        var policy = ReconnectPolicy()
        #expect(policy.next(after: .wifiUnavailable, secondsOnline: 30) == .waitForNetwork)
    }
}
