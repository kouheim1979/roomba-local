import Foundation
import Network
import Security

/// 本体との、暗号化した通信路1本。1回つないで切れたら使い捨てる。
///
/// メソッドの呼び出しも通知も、すべて `queue` の上で行います。
/// 内部の状態もそこでだけ触るため、`@unchecked Sendable` にしています。
final class SecureChannel: @unchecked Sendable {
    enum Event: Sendable {
        /// ローカルネットワークの許可を待っている。
        case waitingForPermission
        /// 本体の証明書が届いた。使ってよいかは、まだ判定していない。
        case certificate(CertificateSummary)
        /// 証明書の判定を通り、暗号化通信が成立した。
        case secured(TLSDetails)
        case received(Data)
        /// iPhone側の通信経路が、使える状態かどうか。
        case linkUsable(Bool)
        /// つながらなかった、または切れた。このあとは何も届かない。
        case closed(ConnectionFailure)
    }

    /// TCPの接続を待つ時間（秒）。
    private static let connectTimeout = 10
    /// 本体の証明書が届くまで待つ時間（秒）。
    ///
    /// TCPの接続は先に見切りをつけるので、ここまで待って届かなければ
    /// 「つながったのに、暗号化の返事がない」と言える。
    static let certificateTimeout: TimeInterval = 15

    private let queue: DispatchQueue
    private let engine: TLSEngine
    private let inspector: TLSInspector
    private let connection: NWConnection?
    /// `.legacy` のときだけ使う。`.modern` では暗号化も `connection` が受け持つ。
    private let legacy: LegacyTLSContext?
    private var handler: ((Event) -> Void)?
    private var isSecured = false
    private var isClosed = false

    init(endpoint: RobotEndpoint, engine: TLSEngine, policy: CertificatePolicy, queue: DispatchQueue) {
        self.queue = queue
        self.engine = engine
        let inspector = TLSInspector(policy: policy)
        self.inspector = inspector

        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = Self.connectTimeout
        tcp.noDelay = true
        let parameters = switch engine {
        case .modern: NWParameters(tls: inspector.makeTLSOptions(queue: queue), tcp: tcp)
        case .legacy: NWParameters(tls: nil, tcp: tcp)
        }
        // 自宅の外（モバイル通信やプロキシ）へ出ないようにする。
        parameters.prohibitedInterfaceTypes = [.cellular]
        parameters.preferNoProxies = true

        legacy = engine == .legacy
            ? LegacyTLSContext(cipherSuites: CipherSuites.offered.map(\.rawValue))
            : nil
        connection = NWEndpoint.robot(host: endpoint.host, port: endpoint.port).map {
            NWConnection(to: $0, using: parameters)
        }
    }

    deinit {
        connection?.cancel()
    }

    // MARK: 開始と終了

    func start(_ handler: @escaping (Event) -> Void) {
        self.handler = handler
        guard let connection else {
            finish(.noResponse)
            return
        }
        guard engine == .modern || legacy != nil else {
            finish(.tlsHandshakeFailed(code: errSSLInternal))
            return
        }
        inspector.onCertificate = { [weak self] in self?.handler?(.certificate($0)) }
        connection.stateUpdateHandler = { [weak self] in self?.connectionChanged(to: $0) }
        connection.viabilityUpdateHandler = { [weak self] in self?.handler?(.linkUsable($0)) }
        connection.start(queue: queue)
    }

    /// `farewell` を送り終えてから閉じる。
    func close(sending farewell: Data, completion: @escaping @Sendable () -> Void) {
        guard let connection, isSecured, !isClosed else {
            cancel()
            completion()
            return
        }
        handler = nil
        var content = farewell
        if let legacy {
            content = (legacy.encrypt(farewell) ?? Data()) + legacy.closeNotify()
        }
        connection.send(
            content: content,
            contentContext: .finalMessage,
            isComplete: true,
            completion: .contentProcessed { [self] _ in
                // 送り出しが終わる前に閉じないよう、少しだけ待つ。
                queue.asyncAfter(deadline: .now() + 0.2) { [self] in
                    cancel()
                    completion()
                }
            }
        )
    }

    /// すぐに閉じる。
    ///
    /// 本体の接続枠は1つなので、途中で見限るときも残さず、その場で切ります
    /// （放置した接続が次の接続を妨げる不具合が roombapy で報告されています）。
    func cancel() {
        handler = nil
        isClosed = true
        connection?.stateUpdateHandler = nil
        connection?.viabilityUpdateHandler = nil
        connection?.forceCancel()
    }

    private func finish(_ failure: ConnectionFailure) {
        guard !isClosed else { return }
        let notify = handler
        cancel()
        notify?(.closed(failure))
    }

    // MARK: 送信

    func send(_ data: Data, completion: @escaping @Sendable (ConnectionFailure?) -> Void) {
        guard let connection, isSecured, !isClosed else {
            completion(.notConnected)
            return
        }
        var content = data
        if let legacy {
            guard let sealed = legacy.encrypt(data) else {
                completion(.other("暗号化"))
                return
            }
            content = sealed
        }
        connection.send(content: content, completion: .contentProcessed { error in
            completion(error.map { ConnectionFailure($0) })
        })
    }

    // MARK: 接続の経過

    private func connectionChanged(to state: NWConnection.State) {
        guard !isClosed else { return }
        switch state {
        case .waiting(let error):
            if connection?.currentPath?.unsatisfiedReason == .localNetworkDenied {
                // 初回は許可の確認画面が出ている。許可されると自動でつながる。
                handler?(.waitingForPermission)
            } else {
                finish(failure(for: error))
            }
        case .failed(let error):
            finish(failure(for: error))
        case .ready:
            switch engine {
            case .modern: finishModernHandshake()
            case .legacy: advanceLegacyHandshake()
            }
            receiveNext()
        case .cancelled:
            finish(.closedByRobot)
        default:
            break
        }
    }

    /// 通信のエラーを、証明書の判定や進み具合と合わせて解釈する。
    private func failure(for error: NWError) -> ConnectionFailure {
        if let rejection = inspector.rejection { return .certificateRejected(rejection) }
        let failure = ConnectionFailure(error)
        return !isSecured && failure == .closedByRobot ? .closedDuringHandshake : failure
    }

    private func finishModernHandshake() {
        guard let metadata = connection?.metadata(definition: NWProtocolTLS.definition)
            as? NWProtocolTLS.Metadata
        else {
            finish(.certificateRejected(.unreadable))
            return
        }
        let security = metadata.securityProtocolMetadata
        let version = sec_protocol_metadata_get_negotiated_tls_protocol_version(security)
        secure(
            protocolName: version == .TLSv12 ? "TLS 1.2" : "0x" + String(version.rawValue, radix: 16),
            cipherSuite: sec_protocol_metadata_get_negotiated_tls_ciphersuite(security).rawValue
        )
    }

    private func advanceLegacyHandshake() {
        guard let legacy else { return }
        while !isClosed {
            let step = legacy.handshake()
            let output = legacy.takeOutput()
            if !output.isEmpty {
                connection?.send(content: output, completion: .contentProcessed { _ in })
            }
            switch step {
            case .needsData:
                return
            case .checkCertificate(let trust):
                guard inspector.verify(trust) else {
                    finish(.certificateRejected(inspector.rejection ?? .unreadable))
                    return
                }
            case .finished:
                secure(protocolName: "TLS 1.2", cipherSuite: legacy.cipherSuite)
                return
            case .failed(let status):
                finish(failure(for: .tls(status)))
                return
            }
        }
    }

    private func secure(protocolName: String, cipherSuite: UInt16) {
        guard let details = inspector.details(
            engine: engine, protocolName: protocolName, cipherSuite: cipherSuite
        ) else {
            // 証明書の確認を通らずに成立した通信は使わない。
            finish(.certificateRejected(.unreadable))
            return
        }
        isSecured = true
        handler?(.secured(details))
    }

    // MARK: 受信

    private func receiveNext() {
        guard !isClosed else { return }
        connection?.receive(minimumIncompleteLength: 1, maximumLength: 65_536) {
            [weak self] data, _, isComplete, error in
            guard let self, !isClosed else { return }
            if let data, !data.isEmpty { accept(data) }
            if isClosed { return }
            if let error {
                finish(failure(for: error))
            } else if isComplete {
                finish(isSecured ? .closedByRobot : .closedDuringHandshake)
            } else {
                receiveNext()
            }
        }
    }

    private func accept(_ data: Data) {
        guard let legacy else {
            handler?(.received(data))
            return
        }
        guard legacy.feed(data) else {
            finish(.malformedData)
            return
        }
        if !isSecured { advanceLegacyHandshake() }
        guard isSecured, !isClosed else { return }
        switch legacy.decrypt() {
        case .plaintext(let plaintext):
            if !plaintext.isEmpty { handler?(.received(plaintext)) }
        case .closed(let plaintext):
            if !plaintext.isEmpty { handler?(.received(plaintext)) }
            finish(.closedByRobot)
        case .failed:
            finish(.malformedData)
        }
    }
}

public extension NWEndpoint {
    static func robot(host: String, port: UInt16) -> NWEndpoint? {
        guard let port = NWEndpoint.Port(rawValue: port), !host.isEmpty else { return nil }
        return .hostPort(host: NWEndpoint.Host(host), port: port)
    }
}
