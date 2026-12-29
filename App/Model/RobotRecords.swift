import Foundation
import Observation
import RoombaKit

/// 清掃履歴と電池の記録。本体が報告した値だけを、この端末に残す。
@MainActor
@Observable
final class RobotRecords {
    private(set) var archive: RobotArchive

    private let robotID: UUID
    /// デモの記録は端末に残さず、実機の記録と混ざらないようにする。
    private let isPersistent: Bool
    private var pendingSave: Task<Void, Never>?

    private static let maximumMissions = 1000
    private static let batteryRetention: TimeInterval = 90 * 24 * 60 * 60
    /// 残量が変わらなくても、この間隔で記録する（秒）。
    private static let batteryInterval: TimeInterval = 10 * 60

    init(robotID: UUID, isPersistent: Bool) {
        self.robotID = robotID
        self.isPersistent = isPersistent
        archive = isPersistent
            ? Storage.load(RobotArchive.self, from: Storage.archiveFile(for: robotID)) ?? RobotArchive()
            : RobotArchive()
    }

    // MARK: 接続に合わせた記録

    func connectionOpened() {
        archive.tracker.connectionOpened()
    }

    func connectionClosed() {
        saveNow()
    }

    func record(_ state: RobotState, robotName: String, isDemo: Bool, at date: Date = .now) {
        add(archive.tracker.observe(state, now: date))
        if let counters = state.counters, counters != archive.counters {
            archive.counters = counters
            archive.countersAt = date
        } else if state.counters != nil {
            archive.countersAt = date
        }
        recordBattery(state, at: date)
        if state.hasCoreStatus {
            archive.snapshot = StatusSnapshot(
                robotName: robotName, state: state, receivedAt: date, isDemo: isDemo
            )
        }
        scheduleSave()
    }

    private func recordBattery(_ state: RobotState, at date: Date) {
        guard let percent = state.batteryPercent, state.mission != nil else { return }
        let isCharging = state.activity == .charging || state.activity == .rechargingMidMission
        if let last = archive.battery.last,
           last.percent == percent, last.isCharging == isCharging,
           date.timeIntervalSince(last.date) < Self.batteryInterval {
            return
        }
        archive.battery.append(BatterySample(date: date, percent: percent, isCharging: isCharging))
        let limit = date.addingTimeInterval(-Self.batteryRetention)
        if let first = archive.battery.first, first.date < limit {
            archive.battery.removeAll { $0.date < limit }
        }
    }

    /// 記録を加える。あとから結果がわかった記録は、同じ記録を置き換える。
    private func add(_ records: [MissionRecord]) {
        guard !records.isEmpty else { return }
        for record in records {
            if let index = archive.missions.firstIndex(where: { $0.id == record.id }) {
                archive.missions[index] = record
            } else {
                archive.missions.append(record)
            }
        }
        archive.missions.sort { $0.sortDate > $1.sortDate }
        if archive.missions.count > Self.maximumMissions {
            archive.missions.removeLast(archive.missions.count - Self.maximumMissions)
        }
    }

    // MARK: 編集

    func deleteMissions(_ ids: Set<MissionRecord.ID>) {
        archive.missions.removeAll { ids.contains($0.id) }
        saveNow()
    }

    func deleteAllHistory() {
        archive.missions.removeAll()
        archive.battery.removeAll()
        saveNow()
    }

    /// デモ画面用の模擬データを入れる。
    func loadSamples(missions: [MissionRecord], battery: [BatterySample]) {
        guard !isPersistent else { return }
        archive.missions = missions
        archive.battery = battery
    }

    // MARK: 保存

    private func scheduleSave() {
        guard isPersistent, pendingSave == nil else { return }
        pendingSave = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    private func saveNow() {
        pendingSave?.cancel()
        pendingSave = nil
        guard isPersistent else { return }
        Storage.save(archive, to: Storage.archiveFile(for: robotID))
    }
}
