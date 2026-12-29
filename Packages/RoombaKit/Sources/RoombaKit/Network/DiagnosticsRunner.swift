import Foundation

/// 通信診断の項目。上から順に、手前の段階から確かめる。
public enum DiagnosticCheck: String, CaseIterable, Sendable, Identifiable {
    case wifi
    case localNetwork
    case reachability
    case tcp
    case tls
    case certificate
    case login
    case status
    case command
    case conflict

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .wifi: "iPhoneのWi-Fi接続"
        case .localNetwork: "ローカルネットワークの許可"
        case .reachability: "ルンバの応答"
        case .tcp: "接続口（TCP 8883番）"
        case .tls: "暗号化通信（TLS）"
        case .certificate: "証明書の有効期限"
        case .login: "認証（MQTT）"
        case .status: "状態データの受信"
        case .command: "操作指令への反応"
        case .conflict: "ほかのアプリとの競合"
        }
    }
}

public struct DiagnosticResult: Sendable, Equatable, Identifiable {
    public enum Status: Sendable, Equatable {
        case passed
        case warning
        case failed
        /// 手前の問題などで、確かめられなかった。
        case notChecked
    }

    public let check: DiagnosticCheck
    public let status: Status
    /// 結果をひとことで。
    public let summary: String
    /// 原因と対処。問題がなければ nil。
    public let advice: String?
    /// 詳しい人向けの補足。
    public let detail: String?

    public var id: String { check.id }

    public init(
        _ check: DiagnosticCheck,
        _ status: Status,
        _ summary: String,
        advice: String? = nil,
        detail: String? = nil
    ) {
        self.check = check
        self.status = status
        self.summary = summary
        self.advice = advice
        self.detail = detail
    }
}

/// 接続の各段階を1つずつ確かめる。
///
/// 本体は同時に1台しか接続を受け付けないため、呼び出す前に通常の接続を切ってください。
public struct DiagnosticsRunner: Sendable {
    public struct Target: Sendable {
        public var endpoint: RobotEndpoint
        public var credentials: RobotCredentials
        public var fingerprint: String
        public var allowsExpiredCertificate: Bool
        /// 直前に行った操作の結果。診断のために本体を動かすことはしない。
        public var lastCommand: CommandRecord?

        public init(
            endpoint: RobotEndpoint,
            credentials: RobotCredentials,
            fingerprint: String,
            allowsExpiredCertificate: Bool,
            lastCommand: CommandRecord?
        ) {
            self.endpoint = endpoint
            self.credentials = credentials
            self.fingerprint = fingerprint
            self.allowsExpiredCertificate = allowsExpiredCertificate
            self.lastCommand = lastCommand
        }
    }

    private let target: Target
    /// 960では接続から状態が届くまで17秒ほどかかった記録がある。
    private let statusTimeout: TimeInterval

    public init(target: Target, statusTimeout: TimeInterval = 40) {
        self.target = target
        self.statusTimeout = statusTimeout
    }

    public func run() -> AsyncStream<DiagnosticResult> {
        AsyncStream { continuation in
            let task = Task {
                await perform { continuation.yield($0) }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func perform(report: (DiagnosticResult) -> Void) async {
        report(commandResult())

        // 1. Wi-Fi
        switch await LocalLink.current() {
        case .wifi:
            report(.init(.wifi, .passed, "Wi-Fiにつながっています"))
        case .wired:
            report(.init(.wifi, .passed, "有線のネットワークにつながっています"))
        case .none:
            let failure = ConnectionFailure.wifiUnavailable
            report(.init(.wifi, .failed, failure.title, advice: failure.advice))
            skip([.localNetwork, .reachability, .tcp, .tls, .certificate, .login, .status, .conflict],
                 because: "Wi-Fiにつながっていないため、確かめていません", report: report)
            return
        }

        // 2. TCPと、ローカルネットワークの許可
        async let introduction = LocalNetworkScanner.query(host: target.endpoint.host)
        let tcpFailure = await TCPProbe.connect(to: target.endpoint, timeout: 12)
        let robot = await introduction

        report(permissionResult(tcpFailure: tcpFailure, robotAnswered: robot != nil))
        report(reachabilityResult(robot: robot, tcpFailure: tcpFailure))
        if let tcpFailure {
            report(.init(.tcp, .failed, tcpFailure.title, advice: tcpFailure.advice))
            skip([.tls, .certificate, .login, .status],
                 because: "手前の段階で止まったため、確かめていません", report: report)
            report(conflictResult(evidence: tcpFailure, robotAnswered: robot != nil))
            return
        }
        report(.init(.tcp, .passed, "接続口は開いています"))
        await settle()
        if Task.isCancelled { return }

        // 3. TLSと証明書
        let inspection: RobotEnrollment.Inspection
        do {
            inspection = try await RobotEnrollment.inspect(target.endpoint)
        } catch {
            let failure = Self.connectionFailure(from: error)
            report(.init(.tls, .failed, failure.title, advice: failure.advice))
            skip([.certificate, .login, .status],
                 because: "手前の段階で止まったため、確かめていません", report: report)
            report(conflictResult(evidence: failure, robotAnswered: robot != nil))
            return
        }
        report(.init(
            .tls, .passed, "暗号化通信を確立できました",
            detail: "\(inspection.tls.protocolName) / \(inspection.tls.cipherName)"
        ))
        let verdict = certificateResult(for: inspection.certificate)
        report(verdict)
        guard verdict.status != .failed else {
            skip([.login, .status],
                 because: "証明書に問題があるため、安全のため認証へ進んでいません", report: report)
            report(conflictResult(evidence: nil, robotAnswered: robot != nil))
            return
        }
        await settle()
        if Task.isCancelled { return }

        // 4. 認証と状態の受信
        let session = await login()
        if session.loggedIn {
            report(.init(.login, .passed, "認証を通りました"))
        } else {
            let failure = session.failure ?? .loginUnanswered
            report(.init(.login, .failed, failure.title, advice: failure.advice))
        }
        report(statusResult(session))
        report(conflictResult(evidence: session.failure, robotAnswered: robot != nil))
    }

    // MARK: 各項目の判定

    private func permissionResult(
        tcpFailure: ConnectionFailure?,
        robotAnswered: Bool
    ) -> DiagnosticResult {
        switch tcpFailure {
        case .localNetworkDenied:
            let failure = ConnectionFailure.localNetworkDenied
            return .init(.localNetwork, .failed, failure.title, advice: failure.advice)
        case .noResponse where !robotAnswered:
            return .init(
                .localNetwork, .warning, "許可されているか判定できません",
                advice: "ルンバから返事がないため区別できません。「設定」→「プライバシーとセキュリティ」→「ローカルネットワーク」で、このアプリがオンか確かめてください。"
            )
        default:
            return .init(.localNetwork, .passed, "許可されています")
        }
    }

    private func reachabilityResult(
        robot: DiscoveredRobot?,
        tcpFailure: ConnectionFailure?
    ) -> DiagnosticResult {
        if let robot {
            guard robot.blid.caseInsensitiveCompare(target.credentials.blid) == .orderedSame else {
                return .init(
                    .reachability, .warning, "別のルンバが応答しました",
                    advice: "このアドレスにいるのは、登録した本体ではありません。「設定」でIPアドレスを確かめてください。"
                )
            }
            let parts = [robot.sku, robot.firmware].compactMap(\.self)
            return .init(
                .reachability, .passed, "登録した本体が応答しました",
                detail: parts.isEmpty ? nil : parts.joined(separator: " / ")
            )
        }
        switch tcpFailure {
        case nil, .connectionRefused:
            return .init(
                .reachability, .passed, "ルンバに届いています",
                detail: "自己紹介（UDP 5678番）の応答はありませんでした"
            )
        default:
            let failure = ConnectionFailure.noResponse
            return .init(.reachability, .failed, failure.title, advice: failure.advice)
        }
    }

    private func certificateResult(for certificate: CertificateSummary) -> DiagnosticResult {
        let period = [certificate.notBefore, certificate.notAfter]
            .map { $0.formatted(date: .numeric, time: .omitted) }
            .joined(separator: " 〜 ")
        let policy = CertificatePolicy(mode: .pinned(
            fingerprint: target.fingerprint,
            allowsExpired: target.allowsExpiredCertificate
        ))
        switch policy.evaluate(certificate) {
        case .accepted:
            return .init(.certificate, .passed, "有効期限内で、登録した本体と一致します", detail: period)
        case .acceptedExpired:
            return .init(
                .certificate, .warning, "期限切れですが、許可済みのため接続します",
                advice: "登録時と同じ証明書であることは確認しています。",
                detail: period
            )
        case .rejected(let reason):
            return .init(.certificate, .failed, reason.title, advice: reason.advice, detail: period)
        }
    }

    private func statusResult(_ session: LoginSession) -> DiagnosticResult {
        guard session.loggedIn else {
            return .init(.status, .notChecked, "認証を通っていないため、確かめていません")
        }
        if let percent = session.state.batteryPercent {
            return .init(
                .status, .passed, "電池残量 \(percent)% を受信しました",
                detail: session.state.activity.title
            )
        }
        if session.messageCount > 0 {
            return .init(
                .status, .warning, "通信はありますが、電池残量が届きません",
                advice: "本体の準備に時間がかかっている可能性があります。1分ほど待って、もう一度診断してください。"
            )
        }
        return .init(
            .status, .failed, "状態データが届きません",
            advice: "本体を再起動してください（CLEANボタンを約10秒長押し）。"
        )
    }

    private func commandResult() -> DiagnosticResult {
        guard let record = target.lastCommand else {
            return .init(
                .command, .notChecked, "まだ操作していません",
                advice: "診断のために本体を動かすことはしません。ホーム画面で操作すると、ここに結果が出ます。"
            )
        }
        let time = record.issuedAt.formatted(date: .omitted, time: .standard)
        switch record.stage {
        case .confirmed:
            return .init(.command, .passed, "直前の操作が動作に反映されました", detail: "\(record.command.title) \(time)")
        case .sending, .sent, .accepted:
            return .init(.command, .notChecked, "直前の操作の結果を待っています", detail: "\(record.command.title) \(time)")
        case .refused(let problem):
            return .init(.command, .warning, problem.title, advice: problem.advice, detail: "\(record.command.title) \(time)")
        case .unconfirmed, .interrupted, .failedToSend:
            return .init(
                .command, .failed, record.statusText,
                advice: "本体のCLEANボタンで動くか確かめてください。動く場合は、通信の状態を確認してからもう一度操作してください。",
                detail: "\(record.command.title) \(time)"
            )
        }
    }

    /// iPhoneから、ほかの機器の接続を直接知る方法はない。起きた現象から推定する。
    private func conflictResult(
        evidence: ConnectionFailure?,
        robotAnswered: Bool
    ) -> DiagnosticResult {
        guard let evidence else {
            return .init(.conflict, .passed, "競合の兆候はありません", detail: "接続できたことからの推定です")
        }
        guard evidence.suggestsConflict else {
            return .init(.conflict, .notChecked, "競合とは別の問題のため、判定していません")
        }
        let isLikely = evidence == .connectionRefused && robotAnswered
        return .init(
            .conflict, .warning,
            isLikely ? "ほかのアプリが接続中の可能性が高いです" : "ほかのアプリが接続中かもしれません",
            advice: "ルンバが受け付ける接続は1台だけです。純正アプリを（ほかの家族の端末も含めて）完全に終了し、30秒ほど待ってから診断し直してください。",
            detail: "現象からの推定です"
        )
    }

    // MARK: 認証

    private struct LoginSession {
        var loggedIn = false
        var failure: ConnectionFailure?
        var state = RobotState()
        var messageCount = 0
    }

    private func login() async -> LoginSession {
        var session = LoginSession()
        let connection = RobotConnection(
            endpoint: target.endpoint,
            credentials: target.credentials,
            policy: CertificatePolicy(mode: .pinned(
                fingerprint: target.fingerprint,
                allowsExpired: target.allowsExpiredCertificate
            ))
        )
        let watchdog = Task { [statusTimeout] in
            try await Task.sleep(for: .seconds(statusTimeout))
            await connection.disconnect()
        }
        defer { watchdog.cancel() }

        connection.start()
        for await event in connection.events {
            switch event {
            case .loggedIn:
                session.loggedIn = true
            case .received(_, let payload):
                session.messageCount += 1
                session.state.apply(payload)
                if session.state.hasCoreStatus { await connection.disconnect() }
            case .closed(let failure):
                session.failure = failure
            case .waitingForPermission, .secured:
                break
            }
        }
        return session
    }

    // MARK: 補助

    /// 本体が接続枠を空けるまで少し待つ。
    private func settle() async {
        try? await Task.sleep(for: .seconds(1.5))
    }

    private func skip(
        _ checks: [DiagnosticCheck],
        because reason: String,
        report: (DiagnosticResult) -> Void
    ) {
        for check in checks { report(.init(check, .notChecked, reason)) }
    }

    private static func connectionFailure(from error: any Error) -> ConnectionFailure {
        if case .connection(let failure) = error as? RobotEnrollment.Failure { return failure }
        return .other("診断")
    }
}
