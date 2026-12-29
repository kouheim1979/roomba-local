import Foundation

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
        /// 本体の証明書が届いた。使ってよいかは、まだ判定していない。
        case certificate(CertificateSummary)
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
    private let channel: SecureChannel

    private var phase = Phase.idle
    private var hasCertificate = false
    private var decoder = MQTTStreamDecoder()
    private var deadline: DispatchWorkItem?
    private var linkDeadline: DispatchWorkItem?
    private var keepAliveTimer: (any DispatchSourceTimer)?
    private var lastInboundAt = DispatchTime.now()

    // 960は暗号化の準備だけで数秒かかるため、長めに待つ。
    private static let secureTimeout: TimeInterval = 30
    private static let permissionTimeout: TimeInterval = 90
    private static let loginTimeout: TimeInterval = 20
    private static let keepAliveSeconds: UInt16 = 60
    /// 生存確認の間隔。960は状態も約22秒おきに送ってくる。
    private static let pingInterval: TimeInterval = 20
    /// 生存確認に3回続けて返事がなければ、切れたとみなす。
    private static let silenceLimit: TimeInterval = 65
    /// iPhone側の経路が失われたあと、戻るのを待つ時間。
    private static let linkGrace: TimeInterval = 8

    public init(
        endpoint: RobotEndpoint,
        credentials: RobotCredentials,
        policy: CertificatePolicy,
        engine: TLSEngine = .modern
    ) {
        let queue = DispatchQueue(label: "RoombaLocal.connection", qos: .userInitiated)
        let (stream, continuation) = AsyncStream<Event>.makeStream()
        self.credentials = credentials
        self.queue = queue
        events = stream
        eventSink = continuation
        channel = SecureChannel(endpoint: endpoint, engine: engine, policy: policy, queue: queue)
    }

    deinit {
        eventSink.finish()
    }

    // MARK: 開始と終了

    public func start() {
        queue.async { [self] in
            guard phase == .idle else { return }
            phase = .connecting
            arm(after: Self.secureTimeout) { $0.hasCertificate ? .tlsStalled : .noResponse }
            channel.start { [weak self] in self?.handle($0) }
        }
    }

    /// 切断の電文を送ってから閉じる。閉じ終わるまで待つ。
    ///
    /// 本体の接続枠は1つだけなので、黙って閉じずに必ず明け渡します。
    public func disconnect() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                guard phase == .loggingIn || phase == .online else {
                    finish(nil)
                    done.resume()
                    return
                }
                phase = .closing
                channel.close(sending: MQTTEncoder.disconnect()) { [self] in
                    finish(nil)
                    done.resume()
                }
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
                guard phase == .online else {
                    done.resume(throwing: ConnectionFailure.notConnected)
                    return
                }
                channel.send(MQTTEncoder.publish(topic: topic, payload: payload)) { failure in
                    if let failure {
                        done.resume(throwing: failure)
                    } else {
                        done.resume()
                    }
                }
            }
        }
    }

    // MARK: 接続の経過

    private func handle(_ event: SecureChannel.Event) {
        guard phase != .closed, phase != .closing else { return }
        switch event {
        case .waitingForPermission:
            eventSink.yield(.waitingForPermission)
            arm(after: Self.permissionTimeout) { _ in .localNetworkDenied }
        case .certificate(let certificate):
            hasCertificate = true
            eventSink.yield(.certificate(certificate))
        case .secured(let details):
            beginLogin(details)
        case .received(let data):
            lastInboundAt = .now()
            decoder.append(data)
            handleBufferedPackets()
        case .linkUsable(let isUsable):
            linkChanged(isUsable: isUsable)
        case .closed(let failure):
            finish(phase == .loggingIn && failure == .closedByRobot ? .loginUnanswered : failure)
        }
    }

    private func beginLogin(_ details: TLSDetails) {
        guard phase == .connecting else { return }
        phase = .loggingIn
        eventSink.yield(.secured(details))
        arm(after: Self.loginTimeout) { _ in .loginUnanswered }
        transmit(
            MQTTEncoder.connect(
                clientID: credentials.blid,
                username: credentials.blid,
                password: credentials.password,
                keepAliveSeconds: Self.keepAliveSeconds
            )
        )
    }

    /// Wi-Fiが切れたときは、返事が来なくなるのを待たずに見切りをつける。
    private func linkChanged(isUsable: Bool) {
        linkDeadline?.cancel()
        linkDeadline = nil
        guard !isUsable, phase == .loggingIn || phase == .online else { return }
        let item = DispatchWorkItem { [weak self] in self?.finish(.wifiUnavailable) }
        linkDeadline = item
        queue.asyncAfter(deadline: .now() + Self.linkGrace, execute: item)
    }

    private func handleBufferedPackets() {
        do {
            while phase == .loggingIn || phase == .online, let packet = try decoder.nextPacket() {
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
        channel.send(data) { [weak self] failure in
            guard let self, let failure, phase != .closing else { return }
            finish(phase == .loggingIn ? .loginUnanswered : failure)
        }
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
        linkDeadline?.cancel()
        linkDeadline = nil
        keepAliveTimer?.cancel()
        keepAliveTimer = nil
        channel.cancel()
        eventSink.yield(.closed(wasClosing ? nil : failure))
        eventSink.finish()
    }
}
