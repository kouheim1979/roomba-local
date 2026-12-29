import Foundation
import Testing
@testable import RoombaKit

/// 試験の相手。環境変数で渡した基準ポートから順に並んでいる。
enum FakeRobot {
    static let basePort = ProcessInfo.processInfo.environment["FAKE_ROOMBA_PORT"].flatMap { UInt16($0) }
    static var isAvailable: Bool { basePort != nil }

    /// 通常の本体。
    static var main: RobotEndpoint { endpoint(0) }
    /// 証明書が期限切れの本体。
    static var expired: RobotEndpoint { endpoint(1) }
    /// HOMEボタンを押していない本体。
    static var notPairing: RobotEndpoint { endpoint(2) }
    /// 接続から数秒で回線を切る本体。
    static var dropping: RobotEndpoint { endpoint(3) }
    /// 指令を無視し、SUBACKも返さない本体。
    static var unresponsive: RobotEndpoint { endpoint(4) }
    /// 0x003C（AES128-SHA256）だけを受け付ける本体。
    static var onlySHA256: RobotEndpoint { endpoint(5) }
    /// 切断のあと、3秒ほど次の接続を断る本体。
    static var slowRelease: RobotEndpoint { endpoint(6) }
    /// AES128-SHA256だけを受け付け、合わない相手には何も答えない本体。
    static var silentOnMismatch: RobotEndpoint { endpoint(7) }
    /// 何も待ち受けていない口。
    static var closed: RobotEndpoint { endpoint(9) }

    private static func endpoint(_ offset: UInt16) -> RobotEndpoint {
        RobotEndpoint(host: "127.0.0.1", port: (basePort ?? 0) + offset)
    }
}

/// 疑似ルンバ（Tools/fake_roomba.py）を相手にした通信試験。
///
/// 相手は模擬です。ここに合格しても、実機での動作を保証するものではありません。
/// 環境変数 `FAKE_ROOMBA_PORT` があるときだけ実行します。
/// Tools/run_kit_tests.sh が、疑似ルンバの起動から試験までをまとめて行います。
@Suite("疑似ルンバとの通信", .serialized, .enabled(if: FakeRobot.isAvailable))
struct FakeRobotTests {
    private let credentials = RobotCredentials(blid: TestData.blid, password: TestData.password)

    /// 相手が前の接続を片づけ、次を受け付けるようになるのを待つ。
    private func settle() async throws {
        try await Task.sleep(for: .milliseconds(1500))
    }

    private func pinnedPolicy(
        for endpoint: RobotEndpoint,
        allowsExpired: Bool = false
    ) async throws -> CertificatePolicy {
        let fingerprint = try await RobotEnrollment.inspect(endpoint).certificate.fingerprint
        try await settle()
        return CertificatePolicy(mode: .pinned(fingerprint: fingerprint, allowsExpired: allowsExpired))
    }

    @Test("RSA鍵交換だけの古い相手と、どちらの仕組みでも暗号化通信ができる", arguments: TLSEngine.allCases)
    func legacyRobot(engine: TLSEngine) async throws {
        let inspection = try await RobotEnrollment.inspect(FakeRobot.main, engine: engine)
        #expect(inspection.tls.engine == engine)
        #expect(inspection.tls.protocolName == "TLS 1.2")
        #expect(inspection.tls.cipherName.hasPrefix("RSA_WITH_AES_"))
        #expect(inspection.certificate.belongs(to: TestData.blid))
        #expect(inspection.certificate.issuer == "Fake Roomba CA")
        #expect(inspection.certificate.validity() == .valid)
        print("暗号方式（\(engine.title)）: \(inspection.tls.cipherName)")
        try await settle()
    }

    /// 0x003C は、dorita980 が960に使う既定の方式。
    @Test("AES128-SHA256だけの相手には、仕組みを切り替えてつなぐ")
    func engineFallback() async throws {
        let inspection = try await RobotEnrollment.inspect(FakeRobot.onlySHA256)
        #expect(inspection.tls.cipherName == "RSA_WITH_AES_128_CBC_SHA256")
        print("AES128-SHA256だけの相手: \(inspection.tls.engine.title)でつながった")
        try await settle()
    }

    @Test("暗号方式が合わないと黙り込む相手にも、見切りをつけて切り替える")
    func engineFallbackAfterSilence() async throws {
        let inspection = try await RobotEnrollment.inspect(FakeRobot.silentOnMismatch)
        #expect(inspection.tls.cipherName == "RSA_WITH_AES_128_CBC_SHA256")
        try await settle()
    }

    @Test("切断直後に断られても、少し待ってつなぎ直す")
    func slowRelease() async throws {
        _ = try await RobotEnrollment.inspect(FakeRobot.slowRelease)
        let second = try await RobotEnrollment.inspect(FakeRobot.slowRelease)
        #expect(second.certificate.belongs(to: TestData.blid))
    }

    @Test("HOMEボタンを押した本体から認証情報を受け取る", arguments: TLSEngine.allCases)
    func passwordRetrieval(engine: TLSEngine) async throws {
        let result = try await RobotEnrollment.requestPassword(from: FakeRobot.main, engine: engine)
        #expect(result.password == TestData.password)
        #expect(result.certificate.belongs(to: TestData.blid))
        #expect(result.tls.engine == engine)
        try await settle()
    }

    @Test("HOMEボタンを押していなければ、そう伝える")
    func passwordUnavailable() async throws {
        await #expect(throws: RobotEnrollment.Failure.notInPairingMode) {
            try await RobotEnrollment.requestPassword(from: FakeRobot.notPairing)
        }
        try await settle()
    }

    @Test("接続から状態の受信、開始、一時停止、再開、帰還まで通す", arguments: TLSEngine.allCases)
    func fullSession(engine: TLSEngine) async throws {
        let policy = try await pinnedPolicy(for: FakeRobot.main)
        let connection = RobotConnection(
            endpoint: FakeRobot.main, credentials: credentials, policy: policy, engine: engine
        )
        var state = RobotState()
        var events: [String] = []
        var record: CommandRecord?
        var remaining: [RoombaCommand] = [.start, .pause, .resume, .pause, .dock]
        var confirmed: [RoombaCommand] = []

        connection.start()
        for await event in connection.events {
            switch event {
            case .waitingForPermission:
                events.append("permission")
            case .certificate(let certificate):
                events.append("certificate")
                #expect(certificate.belongs(to: TestData.blid))
            case .secured(let details):
                events.append("secured")
                #expect(details.engine == engine)
                #expect(!details.usedExpiredCertificate)
            case .loggedIn:
                events.append("loggedIn")
            case .received(_, let payload):
                let keys = state.apply(payload)
                record?.observe(state, updatedKeys: keys)
                if let current = record, current.isFinished {
                    #expect(current.stage == .confirmed, "\(current.command)")
                    confirmed.append(current.command)
                    record = nil
                }
                guard state.hasCoreStatus, record == nil else { continue }
                if remaining.isEmpty {
                    await connection.disconnect()
                } else {
                    var next = CommandRecord(command: remaining.removeFirst(), state: state)
                    try await connection.send(next.command, timestamp: next.timestamp)
                    next.markSent()
                    record = next
                }
            case .closed(let failure):
                events.append("closed")
                #expect(failure == nil)
            }
        }
        #expect(events == ["certificate", "secured", "loggedIn", "closed"])
        #expect(confirmed == [.start, .pause, .resume, .pause, .dock])
        #expect(state.batteryPercent != nil)
        #expect(state.lastCommand?.initiator == "localApp")
        try await settle()
    }

    @Test("予定を書き込み、本体から読み返せる")
    func scheduleRoundTrip() async throws {
        let policy = try await pinnedPolicy(for: FakeRobot.main)
        let connection = RobotConnection(
            endpoint: FakeRobot.main, credentials: credentials, policy: policy
        )
        let day = CleanSchedule.Day(isEnabled: true, hour: 8, minute: 15)
        let wanted = try #require(CleanSchedule(days: Array(repeating: day, count: 7)))
        var state = RobotState()
        var hasWritten = false

        connection.start()
        for await event in connection.events {
            guard case .received(_, let payload) = event else { continue }
            state.apply(payload)
            if !hasWritten, state.schedule != nil {
                hasWritten = true
                try await connection.send(settings: ["cleanSchedule": wanted.json])
            } else if state.schedule == wanted {
                await connection.disconnect()
            }
        }
        #expect(state.schedule == wanted)
        try await settle()
    }

    /// 接続が終わった理由と、ログインまで進んだかを返す。
    private func outcome(
        of endpoint: RobotEndpoint,
        credentials: RobotCredentials,
        policy: CertificatePolicy,
        engine: TLSEngine = .modern,
        disconnectAfterLogin: Bool = true
    ) async -> (failure: ConnectionFailure?, stages: [String]) {
        let connection = RobotConnection(
            endpoint: endpoint, credentials: credentials, policy: policy, engine: engine
        )
        var failure: ConnectionFailure?
        var stages: [String] = []
        connection.start()
        for await event in connection.events {
            switch event {
            case .secured: stages.append("secured")
            case .loggedIn:
                stages.append("loggedIn")
                if disconnectAfterLogin { await connection.disconnect() }
            case .closed(let reason): failure = reason
            case .waitingForPermission, .certificate, .received: break
            }
        }
        return (failure, stages)
    }

    @Test("パスワード違いを、認証の失敗として伝える")
    func wrongPassword() async throws {
        let policy = try await pinnedPolicy(for: FakeRobot.main)
        let result = await outcome(
            of: FakeRobot.main,
            credentials: RobotCredentials(blid: TestData.blid, password: "wrong"),
            policy: policy
        )
        #expect(result.failure == .loginRejected(code: 4))
        #expect(result.stages == ["secured"])
        try await settle()
    }

    @Test("登録と違う証明書の相手には、認証情報を送らない", arguments: TLSEngine.allCases)
    func pinMismatch(engine: TLSEngine) async throws {
        let policy = CertificatePolicy(mode: .pinned(
            fingerprint: String(repeating: "0", count: 64), allowsExpired: true
        ))
        let result = await outcome(
            of: FakeRobot.main, credentials: credentials, policy: policy, engine: engine
        )
        #expect(result.failure == .certificateRejected(.fingerprintMismatch))
        #expect(result.stages.isEmpty, "暗号化通信が成立する前に止まる")
        try await settle()
    }

    @Test("期限切れの証明書は、許可がなければ止める", arguments: TLSEngine.allCases)
    func expiredRejected(engine: TLSEngine) async throws {
        let policy = try await pinnedPolicy(for: FakeRobot.expired)
        let result = await outcome(
            of: FakeRobot.expired, credentials: credentials, policy: policy, engine: engine
        )
        guard case .certificateRejected(.expired) = result.failure else {
            Issue.record("期限切れとして扱われていない: \(String(describing: result.failure))")
            return
        }
        #expect(result.stages.isEmpty)
        try await settle()
    }

    @Test("期限切れでも、指紋の一致を条件に許可すればつながる", arguments: TLSEngine.allCases)
    func expiredAllowed(engine: TLSEngine) async throws {
        let policy = try await pinnedPolicy(for: FakeRobot.expired, allowsExpired: true)
        let result = await outcome(
            of: FakeRobot.expired, credentials: credentials, policy: policy, engine: engine
        )
        #expect(result.failure == nil)
        #expect(result.stages == ["secured", "loggedIn"])
        try await settle()
    }

    @Test("ほかの接続があるときは、接続拒否として検知する")
    func connectionConflict() async throws {
        let policy = try await pinnedPolicy(for: FakeRobot.main)
        let first = RobotConnection(
            endpoint: FakeRobot.main, credentials: credentials, policy: policy
        )
        first.start()
        for await event in first.events {
            if case .loggedIn = event {
                let second = await outcome(of: FakeRobot.main, credentials: credentials, policy: policy)
                #expect(second.failure == .connectionRefused)
                #expect(second.failure?.suggestsConflict == true)
                await first.disconnect()
            }
        }
        try await settle()
    }

    @Test("何も待ち受けていない相手")
    func nothingListening() async {
        let policy = CertificatePolicy(mode: .pinned(fingerprint: "", allowsExpired: false))
        let result = await outcome(of: FakeRobot.closed, credentials: credentials, policy: policy)
        #expect(result.failure == .connectionRefused)
    }

    /// 192.0.2.0/24 は文書用のアドレスで、どこにも存在しない。
    @Test("どこにもいない相手は「返事がない」とし、暗号化の問題と取り違えない", arguments: TLSEngine.allCases)
    func nobodyThere(engine: TLSEngine) async {
        let policy = CertificatePolicy(mode: .pinned(fingerprint: "", allowsExpired: false))
        let result = await outcome(
            of: RobotEndpoint(host: "192.0.2.1"), credentials: credentials, policy: policy, engine: engine
        )
        #expect(result.failure == .noResponse)
    }

    @Test("突然切れたら、切断として伝える")
    func suddenDrop() async throws {
        let policy = try await pinnedPolicy(for: FakeRobot.dropping)
        let result = await outcome(
            of: FakeRobot.dropping, credentials: credentials, policy: policy,
            disconnectAfterLogin: false
        )
        #expect(result.failure == .closedByRobot)
        #expect(result.stages == ["secured", "loggedIn"])
        try await settle()
    }

    @Test("SUBACKを返さない本体でもログインでき、無反応の指令は未確認で終わる")
    func unresponsiveRobot() async throws {
        let policy = try await pinnedPolicy(for: FakeRobot.unresponsive)
        let connection = RobotConnection(
            endpoint: FakeRobot.unresponsive, credentials: credentials, policy: policy
        )
        var state = RobotState()
        var record: CommandRecord?
        connection.start()
        for await event in connection.events {
            guard case .received(_, let payload) = event else { continue }
            let keys = state.apply(payload)
            record?.observe(state, updatedKeys: keys)
            if state.hasCoreStatus, record == nil {
                var next = CommandRecord(command: .start, state: state)
                try await connection.send(.start, timestamp: next.timestamp)
                next.markSent()
                record = next
                try await Task.sleep(for: .seconds(2))
                await connection.disconnect()
            }
        }
        var finished = try #require(record)
        #expect(finished.stage == .sent, "送信はできても、動作は確認できていない")
        finished.expireIfNeeded(state: state, at: finished.issuedAt + finished.patience)
        #expect(finished.stage == .unconfirmed)
        try await settle()
    }

    @Test("本体を1台ずつの問い合わせで見つける")
    func discovery() async throws {
        let robot = try #require(await LocalNetworkScanner.query(host: "127.0.0.1"))
        #expect(robot.blid == TestData.blid)
        #expect(robot.address == "127.0.0.1")
        #expect(robot.speaksMQTT)
    }

    @Test("通信診断が、つながる本体を正しく判定する")
    func diagnostics() async throws {
        let fingerprint = try await RobotEnrollment.inspect(FakeRobot.main).certificate.fingerprint
        try await settle()
        let runner = DiagnosticsRunner(target: .init(
            endpoint: FakeRobot.main,
            credentials: credentials,
            fingerprint: fingerprint,
            allowsExpiredCertificate: false,
            lastCommand: nil
        ))
        var results: [DiagnosticCheck: DiagnosticResult] = [:]
        for await result in runner.run() { results[result.check] = result }
        #expect(Set(results.keys) == Set(DiagnosticCheck.allCases))
        for check in [DiagnosticCheck.wifi, .localNetwork, .reachability, .tcp, .tls,
                      .certificate, .login, .status, .conflict] {
            #expect(results[check]?.status == .passed, "\(check.title): \(results[check]?.summary ?? "なし")")
        }
        #expect(results[.command]?.status == .notChecked)
        try await settle()
    }

    @Test("通信診断が、期限切れの証明書で認証に進まない")
    func diagnosticsWithExpiredCertificate() async throws {
        let fingerprint = try await RobotEnrollment.inspect(FakeRobot.expired).certificate.fingerprint
        try await settle()
        let runner = DiagnosticsRunner(target: .init(
            endpoint: FakeRobot.expired,
            credentials: credentials,
            fingerprint: fingerprint,
            allowsExpiredCertificate: false,
            lastCommand: nil
        ))
        var results: [DiagnosticCheck: DiagnosticResult] = [:]
        for await result in runner.run() { results[result.check] = result }
        #expect(results[.tls]?.status == .passed)
        #expect(results[.certificate]?.status == .failed)
        #expect(results[.login]?.status == .notChecked)
        try await settle()
    }

    @Test("通信診断が、接続拒否から競合を推定する")
    func diagnosticsWithConflict() async throws {
        let runner = DiagnosticsRunner(target: .init(
            endpoint: FakeRobot.closed,
            credentials: credentials,
            fingerprint: "",
            allowsExpiredCertificate: false,
            lastCommand: nil
        ))
        var results: [DiagnosticCheck: DiagnosticResult] = [:]
        for await result in runner.run() { results[result.check] = result }
        #expect(results[.tcp]?.status == .failed)
        #expect(results[.conflict]?.status == .warning)
        #expect(results[.login]?.status == .notChecked)
    }
}
