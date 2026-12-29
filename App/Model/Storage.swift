import Foundation
import RoombaKit

/// 電池残量の記録1点。
struct BatterySample: Codable, Sendable, Equatable, Identifiable {
    var date: Date
    var percent: Int
    var isCharging: Bool

    var id: Date { date }
}

/// 本体ごとに端末へ保存する記録。秘密の情報は含めない。
struct RobotArchive: Codable, Sendable {
    var missions: [MissionRecord] = []
    var battery: [BatterySample] = []
    var tracker = MissionTracker()
    var counters: LifetimeCounters?
    var countersAt: Date?
    var snapshot: StatusSnapshot?
}

/// 端末内のファイル置き場。外部へは送信しない。
enum Storage {
    private static var directory: URL {
        let base = URL.applicationSupportDirectory.appending(path: "RoombaLocal", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    static func load<Value: Decodable>(_ type: Value.Type, from name: String) -> Value? {
        guard let data = try? Data(contentsOf: directory.appending(path: name)) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    static func save(_ value: some Encodable, to name: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(
            to: directory.appending(path: name),
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        )
    }

    static func remove(_ name: String) {
        try? FileManager.default.removeItem(at: directory.appending(path: name))
    }

    static let profilesFile = "robots.json"

    static func archiveFile(for id: UUID) -> String { "archive-\(id.uuidString).json" }
}
