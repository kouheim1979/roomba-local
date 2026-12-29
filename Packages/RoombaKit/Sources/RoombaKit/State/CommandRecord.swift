import Foundation

/// 送った指令1件の経過。
///
/// 「送信できた」ことと「本体が動いた」ことを分けて記録します。
public struct CommandRecord: Sendable, Equatable, Identifiable {
    public enum Stage: Sendable, Equatable {
        case sending
        /// iPhoneからの送信は完了。本体の反応はまだ。
        case sent
        /// 本体が指令を受け付けた（`lastCommand` に同じ指令と時刻が載った）。
        case accepted
        /// 本体の動作が、指令どおりに変わった。
        case confirmed
        /// 本体が動けない理由を返した。
        case refused(RobotProblem)
        /// 時間内に動作の変化を確認できなかった。
        case unconfirmed
        /// 途中で通信が切れた。実行されたかどうかは不明。
        case interrupted
        case failedToSend
    }

    public let id: UUID
    public let command: RoombaCommand
    public let issuedAt: Date
    /// 指令に載せた時刻（UNIX秒）。
    public let timestamp: Int
    public private(set) var stage: Stage = .sending
    public private(set) var finishedAt: Date?

    private let phaseBefore: String?
    private let cycleBefore: String?

    public init(command: RoombaCommand, state: RobotState, now: Date = .now) {
        id = UUID()
        self.command = command
        issuedAt = now
        timestamp = Int(now.timeIntervalSince1970)
        phaseBefore = state.mission?.phase
        cycleBefore = state.mission?.cycle
    }

    public var isFinished: Bool {
        switch stage {
        case .sending, .sent, .accepted: false
        default: true
        }
    }

    /// 本体の反応を待つ上限（秒）。
    public var patience: TimeInterval {
        switch command {
        case .start, .resume, .dock: 30
        case .stop, .pause: 20
        case .find: 10
        }
    }

    // MARK: 経過の更新

    public mutating func markSent() {
        if stage == .sending { stage = .sent }
    }

    public mutating func markFailedToSend(at date: Date = .now) {
        finish(.failedToSend, at: date)
    }

    /// 通信が切れたとき。再送はしない。
    public mutating func markInterrupted(at date: Date = .now) {
        if !isFinished { finish(.interrupted, at: date) }
    }

    /// 待ち時間を過ぎていれば打ち切る。再送はしない。
    public mutating func expireIfNeeded(state: RobotState, at date: Date = .now) {
        guard !isFinished, date.timeIntervalSince(issuedAt) >= patience else { return }
        if command == .find, stage == .accepted {
            // 音を鳴らす指令は状態に変化が出ないため、受付まで確認できれば完了とする。
            finish(.confirmed, at: date)
        } else if let problem = reasonForInaction(state.mission) {
            finish(.refused(problem), at: date)
        } else {
            finish(.unconfirmed, at: date)
        }
    }

    /// 受信した状態と照らし合わせる。
    public mutating func observe(_ state: RobotState, updatedKeys: Set<String>, at date: Date = .now) {
        guard stage == .sent || stage == .accepted else { return }

        if updatedKeys.contains("lastCommand"),
           let echo = state.lastCommand,
           echo.command == command.rawValue,
           echo.timestamp == timestamp {
            stage = .accepted
        }
        guard updatedKeys.contains("cleanMissionStatus"), let mission = state.mission else { return }

        let changed = mission.phase != phaseBefore || mission.cycle != cycleBefore
        if isSatisfied(by: mission), changed || stage == .accepted {
            finish(.confirmed, at: date)
            return
        }
        // 前回の清掃のエラーが残っているだけの場合があるため、
        // 受付を確認したあとか、5秒以上たっても動かないときだけ「できない理由」とみなす。
        let hasSettled = stage == .accepted || date.timeIntervalSince(issuedAt) >= 5
        if hasSettled, !ErrorCatalog.isMomentary(mission.notReadyCode),
           let problem = reasonForInaction(mission) {
            finish(.refused(problem), at: date)
        }
    }

    /// 本体が動かない理由。本体が理由を報告していなければ nil。
    private func reasonForInaction(_ mission: MissionStatus?) -> RobotProblem? {
        guard let mission else { return nil }
        switch command {
        case .start, .resume:
            return ErrorCatalog.startBlocker(for: mission.notReadyCode)
                ?? ErrorCatalog.problem(for: mission.errorCode)
        case .dock where mission.notReadyCode == ErrorCatalog.lowBattery:
            // 残量が少ないと、開始だけでなく帰還も受け付けないことがある。
            return ErrorCatalog.startBlocker(for: mission.notReadyCode)
        default:
            return nil
        }
    }

    private func isSatisfied(by mission: MissionStatus) -> Bool {
        switch command {
        case .start, .resume:
            mission.phase == "run"
        case .pause:
            mission.phase == "pause" || mission.phase == "stop"
        case .stop:
            mission.phase == "stop" || mission.phase == "charge"
        case .dock:
            ["hmUsrDock", "hmPostMsn", "hmMidMsn", "charge"].contains(mission.phase)
        case .find:
            false
        }
    }

    private mutating func finish(_ result: Stage, at date: Date) {
        stage = result
        finishedAt = date
    }
}

public extension CommandRecord {
    /// 画面に出す短い説明。
    var statusText: String {
        switch stage {
        case .sending:
            "\(command.title)：送信しています"
        case .sent:
            "\(command.title)：送信済み。本体の反応を待っています"
        case .accepted:
            "\(command.title)：本体が受け付けました。動作を確認しています"
        case .confirmed:
            command == .find
                ? "\(command.title)：本体が受け付けました"
                : "\(command.title)：動作を確認しました"
        case .refused(let problem):
            "\(command.title)：できませんでした。\(problem.title)"
        case .unconfirmed:
            "\(command.title)：送信しましたが、動作を確認できませんでした。自動での再送はしていません"
        case .interrupted:
            "\(command.title)：通信が切れたため、結果がわかりません。自動での再送はしていません"
        case .failedToSend:
            "\(command.title)：送信できませんでした"
        }
    }

    var isSuccess: Bool { stage == .confirmed }

    var needsAttention: Bool {
        switch stage {
        case .refused, .unconfirmed, .interrupted, .failedToSend: true
        default: false
        }
    }
}
