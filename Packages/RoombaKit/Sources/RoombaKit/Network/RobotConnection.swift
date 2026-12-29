import Foundation
import Network

/// 接続先。
public struct RobotEndpoint: Sendable, Equatable, Hashable, Codable {
    public static let defaultPort: UInt16 = 8883

    public var host: String
    public var port: UInt16

    public init(host: String, port: UInt16 = RobotEndpoint.defaultPort) {
        self.host = host
        self.port = port
    }
}

/// 本体1台との MQTT over TLS 接続1本。
///
/// 1回つないで切れたら使い捨てます。つなぎ直しは呼び出し側が新しく作ります。
/// 内部の状態はすべて `queue` 上でだけ触るため、`@unchecked Sendable` にしています。
public final class RobotConnection: @unchecked Sendable {
    public enum Event: Sendable {
        /// ローカルネットワークの許可を待っている。
        case waitingForPermission
        /// 証明書を確認し、暗号化通信が成立した。
        case secured(TLSDetails)
        /// 認証を通り、指令を送れる状態になった。
        case loggedIn
        case received(topic: String, payload: Data)
        /// 終了。正常に切断した場合は nil。
        case closed(ConnectionFailure?)
    }

    private enum Phase {
        case idle, connecting, loggingIn, online, closing, closed
    }

    /// 接続の経過。`.closed` を最後に終わる。
    public let events: AsyncStream<Event>

    private let eventSink: AsyncStream<Event>.Continuation
    private let queue: DispatchQueue
    private let credentials: RobotCredentials
    private let inspector: TLSInspector
    private let connection: NWConnection?

    private var phase = Phase.idle
    private var decoder = MQTTStreamDecoder()
    private var deadline: DispatchWorkItem?
    private var keepAliveTimer: (any DispatchSourceTimer)?
    private var lastInboundAt = DispatchTime.now()

    // 960は暗号化の準備だけで数秒かかるため、長めに待つ。
    private static let secureTimeout: TimeInterval = 30
    private static let permissionTimeout: TimeInterval = 90
    private static let loginTimeout: TimeInterval = 20
    private static let keepAliveSeconds: UInt16 = 60
    private static let pingInterval: TimeInterval = 30
    private static let silenceLimit: TimeInterval = 100

    public init(endpoint: RobotEndpoint, credentials: RobotCredentials, policy: CertificatePolicy) {
        let queue = DispatchQueue(label: "RoombaLocal.connection", qos: .userInitiated)
        let inspector = TLSInspector(policy: policy)
        let (stream, continuation) = AsyncStream<Event>.makeStream()

        self.credentials = credentials
        self.queue = queue
        self.inspector = inspector
        events = stream
        eventSink = continuation
        connection = NWEndpoint.robot(host: endpoint.host, port: endpoint.port).map {
            NWConnection(to: $0, using: inspector.makeParameters(queue: queue))
        }
    }

    deinit {
        connection?.cancel()
        eventSink.finish()
    }

    // MARK: 開始と終了

    public func start() {
        queue.async { [self] in
            guard phase == .idle else { return }
            guard let connection else {
                finish(.noResponse)
                return
            }
            phase = .connecting
            arm(after: Self.secureTimeout) { $0.inspector.certificate == nil ? .noResponse : .tlsStalled }
            connection.stateUpdateHandler = { [weak self] state in
                self?.connectionChanged(to: state)
            }
            connection.start(queue: queue)
        }
    }

    /// 切断の電文を送ってから閉じる。閉じ終わるまで待つ。
    ///
    /// 本体の接続枠は1つだけなので、黙って閉じずに必ず明け渡します。
    public func disconnect() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                guard let connection, phase == .loggingIn || phase == .online else {
                    finish(nil)
                    done.resume()
                    return
                }
                phase = .closing
                connection.send(
                    content: MQTTEncoder.disconnect(),
                    contentContext: .finalMessage,
                    isComplete: true,
                    completion: .contentProcessed { [self] _ in
                        // 送り出しが終わる前に閉じないよう、少しだけ待つ。
                        queue.asyncAfter(deadline: .now() + 0.2) { [self] in
                            finish(nil)
                            done.resume()
                        }
                    }
                )
            }
        }
    }

    // MARK: 送信

    /// 指令を送る。戻ってきた時点では「iPhoneから送り出した」だけで、
    /// 本体が実行したかどうかは含みません。
    public func send(_ command: RoombaCommand, timestamp: Int) async throws {
        try await publish(topic: RoombaCommand.topic, payload: command.payload(timestamp: timestamp))
    }

    public func send(settings: [String: JSONValue]) async throws {
        try await publish(topic: RoombaSettings.topic, payload: RoombaSettings.payload(settings))
    }

    private func publish(topic: String, payload: Data) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            queue.async { [self] in
                guard let connection, phase == .online else {
                    done.resume(throwing: ConnectionFailure.notConnected)
                    return
                }
                connection.send(
                    content: MQTTEncoder.publish(topic: topic, payload: payload),
                    completion: .contentProcessed { error in
                        if let error {
                            done.resume(throwing: ConnectionFailure(error))
                        } else {
                            done.resume()
                        }
                    }
                )
            }
        }
    }

    // MARK: 接続の経過

    private func connectionChanged(to state: NWConnection.State) {
        guard phase != .closed else { return }
        switch state {
        case .waiting(let error):
            if connection?.currentPath?.unsatisfiedReason == .localNetworkDenied {
                // 初回は許可の確認画面が出ている。許可されると自動でつながる。
                eventSink.yield(.waitingForPermission)
                arm(after: Self.permissionTimeout) { _ in .localNetworkDenied }
            } else {
                finish(inspector.explain(error))
            }
        case .failed(let error):
            finish(inspector.explain(error))
        case .ready:
            beginLogin()
        case .cancelled:
            finish(nil)
        default:
            break
        }
    }

    private func beginLogin() {
        guard phase == .connecting, let connection else { return }
        guard let details = inspector.details(of: connection) else {
            // 証明書の確認を通らずに成立した通信は使わない。
            finish(.certificateRejected(.unreadable))
            return
        }
        phase = .loggingIn
        eventSink.yield(.secured(details))
        arm(after: Self.loginTimeout) { _ in .loginUnanswered }
        receiveNext()
        transmit(
            MQTTEncoder.connect(
                clientID: credentials.blid,
                username: credentials.blid,
                password: credentials.password,
                keepAliveSeconds: Self.keepAliveSeconds
            )
        )
    }

    private func receiveNext() {
        connection?.receive(minimumIncompleteLength: 1, maximumLength: 65_536) {
            [weak self] data, _, isComplete, error in
            guard let self, phase != .closed else { return }
            if let data, !data.isEmpty {
                lastInboundAt = .now()
                decoder.append(data)
                handleBufferedPackets()
            }
            if let error {
                finish(phase == .loggingIn ? .loginUnanswered : inspector.explain(error))
            } else if isComplete {
                finish(phase == .loggingIn ? .loginUnanswered : .closedByRobot)
            } else {
                receiveNext()
            }
        }
    }

    private func handleBufferedPackets() {
        do {
            while phase != .closed, let packet = try decoder.nextPacket() {
                handle(packet)
            }
        } catch {
            finish(.malformedData)
        }
    }

    private func handle(_ packet: MQTTIncomingPacket) {
        switch packet {
        case .connack(let code):
            guard phase == .loggingIn else { return }
            guard code == 0 else {
                finish(.loginRejected(code: code))
                return
            }
            phase = .online
            deadline?.cancel()
            // SUBACKを返さない個体があるため、返事は待たない（roombapy の対応に合わせる）。
            transmit(MQTTEncoder.subscribe(topicFilter: "#", packetID: 1))
            startKeepAlive()
            eventSink.yield(.loggedIn)
        case .publish(let message):
            if message.qos == 1, let packetID = message.packetID {
                transmit(MQTTEncoder.puback(packetID: packetID))
            }
            eventSink.yield(.received(topic: message.topic, payload: message.payload))
        case .suback, .pingresp, .unhandled:
            break
        }
    }

    private func transmit(_ data: Data) {
        connection?.send(content: data, completion: .contentProcessed { [weak self] error in
            guard let self, let error, phase != .closing else { return }
            finish(phase == .loggingIn ? .loginUnanswered : ConnectionFailure(error))
        })
    }

    private func startKeepAlive() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + Self.pingInterval, repeating: Self.pingInterval)
        timer.setEventHandler { [weak self] in
            guard let self, phase == .online else { return }
            let quiet = Double(DispatchTime.now().uptimeNanoseconds - lastInboundAt.uptimeNanoseconds) / 1e9
            if quiet > Self.silenceLimit {
                finish(.silent)
            } else {
                transmit(MQTTEncoder.pingreq())
            }
        }
        timer.resume()
        keepAliveTimer = timer
    }

    // MARK: 後始末

    private func arm(
        after seconds: TimeInterval,
        failure: @escaping @Sendable (RobotConnection) -> ConnectionFailure
    ) {
        deadline?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, phase != .closed, phase != .closing else { return }
            finish(failure(self))
        }
        deadline = item
        queue.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    private func finish(_ failure: ConnectionFailure?) {
        guard phase != .closed else { return }
        let wasClosing = phase == .closing
        phase = .closed
        deadline?.cancel()
        deadline = nil
        keepAliveTimer?.cancel()
        keepAliveTimer = nil
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        eventSink.yield(.closed(wasClosing ? nil : failure))
        eventSink.finish()
    }
}
