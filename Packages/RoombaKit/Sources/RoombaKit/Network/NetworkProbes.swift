import Foundation
import Network

/// iPhoneが家庭内のネットワークにつながっているか。
public enum LocalLink: Sendable, Equatable {
    case wifi
    case wired
    case none

    /// いまの状態を1回だけ調べる。
    public static func current() async -> LocalLink {
        for await link in changes() { return link }
        return .none
    }

    /// つながるまで待つ。すでにつながっていれば、すぐに戻る。
    public static func waitUntilAvailable() async {
        for await link in changes() where link != .none { return }
    }

    /// いったん切れてから、つながり直すまで待つ。
    public static func waitForRecovery() async {
        var wasLost = false
        for await link in changes() {
            if link == .none {
                wasLost = true
            } else if wasLost {
                return
            }
        }
    }

    /// 最初にいまの状態が、以後は変わるたびに新しい状態が届く。
    private static func changes() -> AsyncStream<LocalLink> {
        AsyncStream { continuation in
            let monitor = NWPathMonitor(prohibitedInterfaceTypes: [.cellular, .loopback])
            monitor.pathUpdateHandler = { path in
                guard path.status == .satisfied else {
                    continuation.yield(.none)
                    return
                }
                continuation.yield(path.usesInterfaceType(.wifi) ? .wifi : .wired)
            }
            continuation.onTermination = { _ in monitor.cancel() }
            monitor.start(queue: DispatchQueue(label: "RoombaLocal.path"))
        }
    }
}
