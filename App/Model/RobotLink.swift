import Foundation
import RoombaKit

/// 本体との通信路。実機とデモで入れ替える。
protocol RobotLink: Sendable {
    var events: AsyncStream<RobotConnection.Event> { get }
    func start()
    func disconnect() async
    func send(_ command: RoombaCommand, timestamp: Int) async throws
    func send(settings: [String: JSONValue]) async throws
}

extension RobotConnection: RobotLink {}
