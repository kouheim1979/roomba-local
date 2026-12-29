import Foundation
import Network

/// 登録時だけに使う、本体との短いやりとり。
///
/// ここでは証明書を「調べるだけ」の方針で接続します。
/// 認証情報や操作指令を送ることはありません。
public enum RobotEnrollment {
    public struct Inspection: Sendable, Equatable {
        public let certificate: CertificateSummary
        public let tls: TLSDetails
    }

    public struct PasswordResult: Sendable {
        public let password: String
        public let certificate: CertificateSummary
    }

    public enum Failure: Error, Sendable, Equatable {
        /// 本体が受け渡しモードになっていない。
        case notInPairingMode
        case connection(ConnectionFailure)
    }

    /// 証明書だけを読み取って、すぐに切断する。
    public static func inspect(
        _ endpoint: RobotEndpoint,
        timeout: TimeInterval = 30
    ) async throws -> Inspection {
        let session = SecureExchange(endpoint: endpoint, request: nil, timeout: timeout)
        let outcome = try await session.run()
        return Inspection(certificate: outcome.certificate, tls: outcome.tls)
    }

    /// HOMEボタン長押しのあとに、本体からパスワードを受け取る。
    public static func requestPassword(
        from endpoint: RobotEndpoint,
        timeout: TimeInterval = 30
    ) async throws -> PasswordResult {
        let session = SecureExchange(
            endpoint: endpoint,
            request: PasswordExchange.request,
            timeout: timeout
        )
        let outcome = try await session.run()
        guard let password = outcome.password else { throw Failure.notInPairingMode }
        return PasswordResult(password: password, certificate: outcome.certificate)
    }
}

/// TLSでつなぎ、必要なら電文を1つ送って返事を待つ。1回で使い捨てる。
private final class SecureExchange: @unchecked Sendable {
    struct Outcome {
        var certificate: CertificateSummary
        var tls: TLSDetails
        var password: String?
    }

    private let queue: DispatchQueue
    private let inspector: TLSInspector
    private let connection: NWConnection?
    private let request: Data?
    private let timeout: TimeInterval
    private var received: [UInt8] = []
    private var waiter: CheckedContinuation<Outcome, any Error>?
    private var details: TLSDetails?
    private var isWaitingForPermission = false

    init(endpoint: RobotEndpoint, request: Data?, timeout: TimeInterval) {
        let queue = DispatchQueue(label: "RoombaLocal.enrollment", qos: .userInitiated)
        let inspector = TLSInspector(policy: .inspection)
        self.queue = queue
        self.inspector = inspector
        self.request = request
        self.timeout = timeout
        connection = NWEndpoint.robot(host: endpoint.host, port: endpoint.port).map {
            NWConnection(to: $0, using: inspector.makeParameters(queue: queue))
        }
    }

    func run() async throws -> Outcome {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async { [self] in
                    waiter = continuation
                    begin()
                }
            }
        } onCancel: {
            queue.async { [self] in fail(CancellationError()) }
        }
    }

    private func begin() {
        guard let connection else {
            fail(RobotEnrollment.Failure.connection(.noResponse))
            return
        }
        connection.stateUpdateHandler = { [self] state in changed(to: state) }
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + timeout) { [self] in timeUp() }
    }

    private func timeUp() {
        guard waiter != nil else { return }
        if details != nil {
            // 暗号化通信はできたのに返事がない。受け渡しモードでない機種は黙っている。
            fail(RobotEnrollment.Failure.notInPairingMode)
        } else if isWaitingForPermission {
            fail(RobotEnrollment.Failure.connection(.localNetworkDenied))
        } else {
            fail(RobotEnrollment.Failure.connection(
                inspector.certificate == nil ? .noResponse : .tlsStalled
            ))
        }
    }

    private func changed(to state: NWConnection.State) {
        switch state {
        case .waiting(let error):
            if connection?.currentPath?.unsatisfiedReason == .localNetworkDenied {
                isWaitingForPermission = true
            } else {
                fail(RobotEnrollment.Failure.connection(inspector.explain(error)))
            }
        case .failed(let error):
            fail(RobotEnrollment.Failure.connection(inspector.explain(error)))
        case .ready:
            secured()
        default:
            break
        }
    }

    private func secured() {
        guard let connection, let details = inspector.details(of: connection),
              let certificate = details.certificate
        else {
            fail(RobotEnrollment.Failure.connection(.certificateRejected(.unreadable)))
            return
        }
        self.details = details
        guard let request else {
            succeed(Outcome(certificate: certificate, tls: details, password: nil))
            return
        }
        connection.send(content: request, completion: .contentProcessed { [self] error in
            if let error {
                fail(RobotEnrollment.Failure.connection(ConnectionFailure(error)))
            }
        })
        receive(certificate: certificate, details: details)
    }

    private func receive(certificate: CertificateSummary, details: TLSDetails) {
        connection?.receive(minimumIncompleteLength: 1, maximumLength: 1024) {
            [self] data, _, isComplete, error in
            guard waiter != nil else { return }
            received.append(contentsOf: data ?? Data())
            switch PasswordExchange.parse(received) {
            case .password(let password):
                succeed(Outcome(certificate: certificate, tls: details, password: password))
            case .unavailable:
                fail(RobotEnrollment.Failure.notInPairingMode)
            case .malformed:
                fail(RobotEnrollment.Failure.connection(.malformedData))
            case .incomplete:
                if error != nil || isComplete {
                    fail(RobotEnrollment.Failure.notInPairingMode)
                } else {
                    receive(certificate: certificate, details: details)
                }
            }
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
        connection?.stateUpdateHandler = nil
        connection?.cancel()
    }
}
