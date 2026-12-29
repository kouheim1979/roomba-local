import Foundation

/// 登録時だけに使う、本体との短いやりとり。
///
/// ここでは証明書を「調べるだけ」の方針で接続します。
/// 認証情報や操作指令を送ることはありません。
public enum RobotEnrollment {
    public struct Inspection: Sendable, Equatable {
        public let tls: TLSDetails

        public var certificate: CertificateSummary { tls.certificate }
    }

    public struct PasswordResult: Sendable {
        public let password: String
        public let tls: TLSDetails

        public var certificate: CertificateSummary { tls.certificate }
    }

    public enum Failure: Error, Sendable, Equatable {
        /// 本体が受け渡しモードになっていない。
        case notInPairingMode
        case connection(ConnectionFailure)
    }

    /// 証明書だけを読み取って、すぐに切断する。
    ///
    /// - Parameter engine: nil なら、標準方式・互換方式の順に試し、つながったほうを返す。
    public static func inspect(
        _ endpoint: RobotEndpoint,
        engine: TLSEngine? = nil,
        timeout: TimeInterval = 30
    ) async throws -> Inspection {
        let outcome = try await exchange(endpoint, engine: engine, request: nil, timeout: timeout)
        return Inspection(tls: outcome.tls)
    }

    /// HOMEボタン長押しのあとに、本体からパスワードを受け取る。
    public static func requestPassword(
        from endpoint: RobotEndpoint,
        engine: TLSEngine? = nil,
        timeout: TimeInterval = 30
    ) async throws -> PasswordResult {
        let outcome = try await exchange(
            endpoint, engine: engine, request: PasswordExchange.request, timeout: timeout
        )
        guard let password = outcome.password else { throw Failure.notInPairingMode }
        return PasswordResult(password: password, tls: outcome.tls)
    }

    /// 1回やりとりする。すぐに直る見込みのある失敗だけ、少し待ってやり直す。
    private static func exchange(
        _ endpoint: RobotEndpoint,
        engine: TLSEngine?,
        request: Data?,
        timeout: TimeInterval
    ) async throws -> SecureExchange.Outcome {
        var remaining = engine.map { [$0] } ?? TLSEngine.allCases
        var refusals = 0
        while true {
            do {
                return try await SecureExchange(
                    endpoint: endpoint, engine: remaining[0], request: request, timeout: timeout
                ).run()
            } catch Failure.connection(.connectionRefused) where refusals < 2 {
                // 前の接続を本体が片づけるまで、断られることがある。
                refusals += 1
            } catch Failure.connection(let failure) where remaining.count > 1 && failure.mayBeCipherMismatch {
                remaining.removeFirst()
            }
            try await Task.sleep(for: .seconds(ReconnectPolicy.slotRelease))
        }
    }
}

extension ConnectionFailure {
    /// 暗号方式が合わないときにも起きうる失敗か。
    ///
    /// 断る合図を送らずに切る本体や、黙ったままの本体も考えられるため、それらも含める。
    var mayBeCipherMismatch: Bool {
        switch self {
        case .tlsHandshakeFailed, .closedDuringHandshake, .tlsStalled: true
        default: false
        }
    }
}

/// TLSでつなぎ、必要なら電文を1つ送って返事を待つ。1回で使い捨てる。
private final class SecureExchange: @unchecked Sendable {
    struct Outcome: Sendable {
        var tls: TLSDetails
        var password: String?
    }

    private let queue: DispatchQueue
    private let channel: SecureChannel
    private let request: Data?
    private let timeout: TimeInterval
    private var received: [UInt8] = []
    private var waiter: CheckedContinuation<Outcome, any Error>?
    private var details: TLSDetails?
    private var hasCertificate = false
    private var isWaitingForPermission = false

    init(endpoint: RobotEndpoint, engine: TLSEngine, request: Data?, timeout: TimeInterval) {
        let queue = DispatchQueue(label: "RoombaLocal.enrollment", qos: .userInitiated)
        self.queue = queue
        self.request = request
        self.timeout = timeout
        channel = SecureChannel(endpoint: endpoint, engine: engine, policy: .inspection, queue: queue)
    }

    func run() async throws -> Outcome {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async { [self] in
                    waiter = continuation
                    channel.start { [self] in handle($0) }
                    queue.asyncAfter(deadline: .now() + SecureChannel.certificateTimeout) { [self] in
                        if !hasCertificate, !isWaitingForPermission { timeUp() }
                    }
                    queue.asyncAfter(deadline: .now() + timeout) { [self] in timeUp() }
                }
            }
        } onCancel: {
            queue.async { [self] in fail(CancellationError()) }
        }
    }

    private func handle(_ event: SecureChannel.Event) {
        guard waiter != nil else { return }
        switch event {
        case .waitingForPermission:
            isWaitingForPermission = true
        case .certificate:
            hasCertificate = true
        case .secured(let details):
            secured(details)
        case .received(let data):
            accept(data)
        case .linkUsable:
            break
        case .closed(let failure):
            // 暗号化通信はできたのに返事をせずに切るのは、受け渡しモードでないとき。
            fail(details != nil && failure == .closedByRobot
                ? RobotEnrollment.Failure.notInPairingMode
                : RobotEnrollment.Failure.connection(failure))
        }
    }

    private func timeUp() {
        guard waiter != nil else { return }
        if details != nil {
            // 受け渡しモードでない機種には、黙っているものがある。
            fail(RobotEnrollment.Failure.notInPairingMode)
        } else if isWaitingForPermission, !hasCertificate {
            fail(RobotEnrollment.Failure.connection(.localNetworkDenied))
        } else {
            fail(RobotEnrollment.Failure.connection(.tlsStalled))
        }
    }

    private func secured(_ details: TLSDetails) {
        self.details = details
        guard let request else {
            succeed(Outcome(tls: details, password: nil))
            return
        }
        channel.send(request) { [self] failure in
            if let failure { fail(RobotEnrollment.Failure.connection(failure)) }
        }
    }

    private func accept(_ data: Data) {
        guard let details else { return }
        received.append(contentsOf: data)
        switch PasswordExchange.parse(received) {
        case .password(let password):
            succeed(Outcome(tls: details, password: password))
        case .unavailable:
            fail(RobotEnrollment.Failure.notInPairingMode)
        case .malformed:
            fail(RobotEnrollment.Failure.connection(.malformedData))
        case .incomplete:
            break
        }
    }

    private func succeed(_ outcome: Outcome) {
        waiter?.resume(returning: outcome)
        close()
    }

    private func fail(_ error: any Error) {
        waiter?.resume(throwing: error)
        close()
    }

    private func close() {
        waiter = nil
        channel.cancel()
    }
}
