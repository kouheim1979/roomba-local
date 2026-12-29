import Foundation
import Network
import os

/// iPhoneが家庭内のネットワークにつながっているか。
public enum LocalLink: Sendable, Equatable {
    case wifi
    case wired
    case none

    /// いまの状態を1回だけ調べる。
    public static func current() async -> LocalLink {
        let monitor = NWPathMonitor(prohibitedInterfaceTypes: [.cellular, .loopback])
        let queue = DispatchQueue(label: "RoombaLocal.path")
        return await withCheckedContinuation { continuation in
            let hasAnswered = OSAllocatedUnfairLock(initialState: false)
            monitor.pathUpdateHandler = { path in
                let isFirst = hasAnswered.withLock { answered in
                    defer { answered = true }
                    return !answered
                }
                guard isFirst else { return }
                monitor.cancel()
                guard path.status == .satisfied else {
                    continuation.resume(returning: .none)
                    return
                }
                continuation.resume(returning: path.usesInterfaceType(.wifi) ? .wifi : .wired)
            }
            monitor.start(queue: queue)
        }
    }
}

/// 暗号化の前の段階（TCP）だけを確かめる。
enum TCPProbe {
    /// つながれば nil。つながらなければ理由。
    static func connect(to endpoint: RobotEndpoint, timeout: TimeInterval) async -> ConnectionFailure? {
        guard let destination = NWEndpoint.robot(host: endpoint.host, port: endpoint.port) else {
            return .noResponse
        }
        let parameters = NWParameters.tcp
        parameters.prohibitedInterfaceTypes = [.cellular]
        parameters.preferNoProxies = true
        let connection = NWConnection(to: destination, using: parameters)
        let queue = DispatchQueue(label: "RoombaLocal.tcp")

        return await withCheckedContinuation { continuation in
            let hasAnswered = OSAllocatedUnfairLock(initialState: false)
            let answer: @Sendable (ConnectionFailure?) -> Void = { result in
                let isFirst = hasAnswered.withLock { answered in
                    defer { answered = true }
                    return !answered
                }
                guard isFirst else { return }
                connection.cancel()
                continuation.resume(returning: result)
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    answer(nil)
                case .failed(let error):
                    answer(ConnectionFailure(error))
                case .waiting(let error):
                    // 許可待ちのときは、時間いっぱいまで待つ。
                    if connection.currentPath?.unsatisfiedReason != .localNetworkDenied {
                        answer(ConnectionFailure(error))
                    }
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) {
                let isDenied = connection.currentPath?.unsatisfiedReason == .localNetworkDenied
                answer(isDenied ? .localNetworkDenied : .noResponse)
            }
        }
    }
}
