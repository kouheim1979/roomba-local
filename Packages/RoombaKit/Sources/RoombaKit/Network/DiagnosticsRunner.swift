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

    init(_ check: DiagnosticCheck, failure: ConnectionFailure) {
        self.init(check, .failed, failure.title, advice: failure.advice)
    }
}

/// 接続の各段階を確かめる。
///
/// 本体は同時に1台しか接続を受け付けず、切断の直後は次の接続を断ることもあります。
/// そのため段階ごとにつなぎ直さず、1回の接続がどこまで進んだかで判定します。
/// 呼び出す前に、通常の接続を切ってください。
public struct DiagnosticsRunner: Sendable {
    public struct Target: Sendable {
        public var endpoint: RobotEndpoint
        public var credentials: RobotCredentials
        public var fingerprint: String
        public var allowsExpiredCertificate: Bool
        public var engine: TLSEngine
        /// 直前に行った操作の結果。診断のために本体を動かすことはしない。
        public var lastCommand: CommandRecord?

        public init(
            endpoint: RobotEndpoint,
            credentials: RobotCredentials,
            fingerprint: String,
            allowsExpiredCertificate: Bool,
            engine: TLSEngine = .modern,
            lastCommand: CommandRecord?
        ) {
            self.endpoint = endpoint
            self.credentials = credentials
            self.fingerprint = fingerprint
            self.allowsExpiredCertificate = allowsExpiredCertificate
            self.engine = engine
            self.lastCommand = lastCommand
        }

        var policy: CertificatePolicy {
            CertificatePolicy(mode: .pinned(
                fingerprint: fingerprint, allowsExpired: allowsExpiredCertificate
            ))
        }
    }

    /// 1回の接続の記録。
    struct Attempt: Sendable {
        var engine: TLSEngine
        var certificate: CertificateSummary?
        var tls: TLSDetails?
        var isLoggedIn = false
        var state = RobotState()
        var messageCount = 0
        var failure: ConnectionFailure?

        /// 本体の接続口まで届いたか。
        var reachedRobot: Bool {
            certificate != nil || tls != nil || (failure?.reachedRobot ?? false)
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

        switch await LocalLink.current() {
        case .wifi:
            report(.init(.wifi, .passed, "Wi-Fiにつながっています"))
        case .wired:
            report(.init(.wifi, .passed, "有線のネットワークにつながっています"))
        case .none:
            report(.init(.wifi, failure: .wifiUnavailable))
            for check in DiagnosticCheck.allCases where check != .wifi && check != .command {
                report(.init(check, .notChecked, "Wi-Fiにつながっていないため、確かめていません"))
            }
            return
        }

        async let introduction = LocalNetworkScanner.query(host: target.endpoint.host)
        let attempt = await connect()
        let robot = await introduction
        if Task.isCancelled { return }

        report(permissionResult(attempt, robotAnswered: robot != nil))
        report(reachabilityResult(attempt, robot: robot))
        report(tcpResult(attempt))
        report(tlsResult(attempt))
        report(certificateResult(attempt))
        report(loginResult(attempt))
        report(statusResult(attempt))
        report(conflictResult(attempt, robotAnswered: robot != nil))
    }

    // MARK: 接続

    /// 状態が届くまで接続する。すぐに直る見込みのある失敗だけ、少し待ってやり直す。
    private func connect() async -> Attempt {
        var engine = target.engine
        var refusals = 0
        while true {
            let attempt = await connectOnce(engine: engine)
            if attempt.failure == .connectionRefused, refusals < 2 {
                refusals += 1
            } else if engine == target.engine, attempt.certificate == nil,
                      attempt.failure?.mayBeCipherMismatch == true {
                engine = engine.alternative
            } else {
                return attempt
            }
            guard (try? await Task.sleep(for: .seconds(ReconnectPolicy.slotRelease))) != nil else {
                return attempt
            }
        }
    }

    private func connectOnce(engine: TLSEngine) async -> Attempt {
        var attempt = Attempt(engine: engine)
        let connection = RobotConnection(
            endpoint: target.endpoint,
            credentials: target.credentials,
            policy: target.policy,
            engine: engine
        )
        let watchdog = Task { [statusTimeout] in
            try await Task.sleep(for: .seconds(statusTimeout))
            await connection.disconnect()
        }
        defer { watchdog.cancel() }

        connection.start()
        for await event in connection.events {
            switch event {
            case .waitingForPermission:
                break
            case .certificate(let certificate):
                attempt.certificate = certificate
            case .secured(let details):
                attempt.tls = details
            case .loggedIn:
                attempt.isLoggedIn = true
            case .received(_, let payload):
                attempt.messageCount += 1
                attempt.state.apply(payload)
                if attempt.state.hasCoreStatus { await connection.disconnect() }
            case .closed(let failure):
                attempt.failure = failure
            }
        }
        return attempt
    }

    // MARK: 各項目の判定

    private func permissionResult(_ attempt: Attempt, robotAnswered: Bool) -> DiagnosticResult {
        switch attempt.failure {
        case .localNetworkDenied:
            return .init(.localNetwork, failure: .localNetworkDenied)
        case .noResponse where !robotAnswered:
            return .init(
                .localNetwork, .warning, "許可されているか判定できません",
                advice: "ルンバから返事がないため区別できません。「設定」→「プライバシーとセキュリティ」→「ローカルネットワーク」で、このアプリがオンか確かめてください。"
            )
        default:
            return .init(.localNetwork, .passed, "許可されています")
        }
    }

    private func reachabilityResult(_ attempt: Attempt, robot: DiscoveredRobot?) -> DiagnosticResult {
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
        if attempt.reachedRobot || attempt.failure == .connectionRefused {
            return .init(
                .reachability, .passed, "ルンバに届いています",
                detail: "自己紹介（UDP 5678番）の応答はありませんでした"
            )
        }
        return .init(.reachability, failure: .noResponse)
    }

    private func tcpResult(_ attempt: Attempt) -> DiagnosticResult {
        attempt.reachedRobot
            ? .init(.tcp, .passed, "接続口は開いています")
            : .init(.tcp, failure: attempt.failure ?? .noResponse)
    }

    private func tlsResult(_ attempt: Attempt) -> DiagnosticResult {
        guard attempt.reachedRobot else { return blocked(.tls) }
        if let tls = attempt.tls {
            return .init(
                .tls, .passed, "暗号化通信を確立できました",
                detail: "\(tls.protocolName) / \(tls.cipherName)（\(tls.engine.title)）"
            )
        }
        if case .certificateRejected = attempt.failure {
            return .init(
                .tls, .passed, "暗号方式は合っています",
                detail: "証明書の確認で止めたため、暗号化通信は始めていません（\(attempt.engine.title)）"
            )
        }
        return .init(.tls, failure: attempt.failure ?? .tlsStalled)
    }

    private func certificateResult(_ attempt: Attempt) -> DiagnosticResult {
        guard let certificate = attempt.certificate else { return blocked(.certificate) }
        let period = [certificate.notBefore, certificate.notAfter]
            .map { $0.formatted(date: .numeric, time: .omitted) }
            .joined(separator: " 〜 ")
        switch target.policy.evaluate(certificate) {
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

    private func loginResult(_ attempt: Attempt) -> DiagnosticResult {
        if attempt.isLoggedIn { return .init(.login, .passed, "認証を通りました") }
        guard attempt.tls != nil else {
            if case .certificateRejected = attempt.failure {
                return .init(.login, .notChecked, "証明書に問題があるため、安全のため認証へ進んでいません")
            }
            return blocked(.login)
        }
        return .init(.login, failure: attempt.failure ?? .loginUnanswered)
    }

    private func statusResult(_ attempt: Attempt) -> DiagnosticResult {
        guard attempt.isLoggedIn else {
            return .init(.status, .notChecked, "認証を通っていないため、確かめていません")
        }
        if let percent = attempt.state.batteryPercent {
            return .init(
                .status, .passed, "電池残量 \(percent)% を受信しました",
                detail: attempt.state.activity.title
            )
        }
        if attempt.messageCount > 0 {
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
    private func conflictResult(_ attempt: Attempt, robotAnswered: Bool) -> DiagnosticResult {
        guard let failure = attempt.failure else {
            return .init(.conflict, .passed, "競合の兆候はありません", detail: "接続できたことからの推定です")
        }
        guard failure.suggestsConflict else {
            return .init(.conflict, .notChecked, "競合とは別の問題のため、判定していません")
        }
        let isLikely = failure == .connectionRefused && robotAnswered
        return .init(
            .conflict, .warning,
            isLikely ? "ほかのアプリが接続中の可能性が高いです" : "ほかのアプリが接続中かもしれません",
            advice: "ルンバが受け付ける接続は1台だけです。純正アプリを（ほかの家族の端末も含めて）完全に終了し、30秒ほど待ってから診断し直してください。",
            detail: "現象からの推定です"
        )
    }

    private func blocked(_ check: DiagnosticCheck) -> DiagnosticResult {
        .init(check, .notChecked, "手前の段階で止まったため、確かめていません")
    }
}
