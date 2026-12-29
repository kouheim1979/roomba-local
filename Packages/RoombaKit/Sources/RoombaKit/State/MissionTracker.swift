import Foundation

/// 清掃履歴1件。すべて本体が報告した値だけで作る。
public struct MissionRecord: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        /// アプリの接続中に、進み具合を確認できた清掃。
        case observed
        /// アプリが接続していない間の清掃を、累積値の差から求めたもの。
        case whileDisconnected
    }

    public enum Outcome: String, Codable, Sendable {
        case completed
        case cancelled
        case failed
        case unknown
    }

    public var id: UUID
    public var kind: Kind
    /// この記録に含まれる清掃回数。
    public var count: Int
    public var missionNumber: Int?
    public var startedAt: Date?
    public var endedAt: Date?
    /// `whileDisconnected` の場合の、数え始めた時刻。
    public var periodStart: Date?
    public var recordedAt: Date
    public var minutes: Int?
    public var areaSquareFeet: Int?
    public var outcome: Outcome
    public var completedCount: Int?
    public var cancelledCount: Int?
    public var failedCount: Int?
    public var errorCode: Int?

    public init(
        id: UUID = UUID(),
        kind: Kind,
        count: Int = 1,
        missionNumber: Int? = nil,
        startedAt: Date? = nil,
        endedAt: Date? = nil,
        periodStart: Date? = nil,
        recordedAt: Date,
        minutes: Int? = nil,
        areaSquareFeet: Int? = nil,
        outcome: Outcome = .unknown,
        completedCount: Int? = nil,
        cancelledCount: Int? = nil,
        failedCount: Int? = nil,
        errorCode: Int? = nil
    ) {
        self.id = id
        self.kind = kind
        self.count = count
        self.missionNumber = missionNumber
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.periodStart = periodStart
        self.recordedAt = recordedAt
        self.minutes = minutes
        self.areaSquareFeet = areaSquareFeet
        self.outcome = outcome
        self.completedCount = completedCount
        self.cancelledCount = cancelledCount
        self.failedCount = failedCount
        self.errorCode = errorCode
    }

    public var areaSquareMeters: Double? {
        areaSquareFeet.map { AreaUnit.squareMeters(fromSquareFeet: Double($0)) }
    }

    /// 一覧の並べ替えに使う時刻。
    public var sortDate: Date { endedAt ?? recordedAt }
}

/// 受信した状態から清掃履歴を組み立てる。
///
/// 960はローカル通信で過去の履歴一覧を返しません。そのため、
/// 接続中は進み具合を追い、未接続の間は累積値の差から回数と合計を求めます。
///
/// 機種による違い（ha_roomba_plus が公開している実機の記録で確認）：
/// * 清掃の番号は、始まったときに増える機種（i7）と、終わったときに増える機種（600番台）がある
/// * 結果（完了・中止など）の累積値は、終わってすぐ届くことも、4分以上たって届くこともある
///
/// どちらでも二重に数えないよう、結果が届くまで `unsettled` に置いて待ちます。
public struct MissionTracker: Codable, Sendable, Equatable {
    struct Checkpoint: Codable, Sendable, Equatable {
        var counters: LifetimeCounters
        var at: Date
    }

    struct ActiveMission: Codable, Sendable, Equatable {
        var missionNumber: Int?
        var startedAt: Date?
        var minutes: Int?
        var areaSquareFeet: Int?
        var errorCode: Int?
        /// 終わる前に累積値へ反映された場合の結果。まだなら nil。
        var settledOutcome: MissionRecord.Outcome?
        /// 前回の接続中に見始めた清掃か。
        var isCarriedOver = false
    }

    /// 最後に確かめた累積値。
    private(set) var checkpoint: Checkpoint?
    private(set) var active: ActiveMission?
    /// 記録したが、累積値にまだ反映されていない清掃。古い順。
    private(set) var unsettled: [MissionRecord] = []

    /// 今回の接続で、清掃していない状態を見たことがあるか。開始時刻の判断に使う。
    private var sawIdleThisConnection = false
    /// 今回の接続で、累積値を1回でも比べたか。
    private var comparedThisConnection = false

    public init() {}

    /// 接続が確立するたびに呼ぶ。
    public mutating func connectionOpened() {
        sawIdleThisConnection = false
        comparedThisConnection = false
        active?.isCarriedOver = true
    }

    /// 受信した状態を取り込む。
    ///
    /// - Returns: 新しくできた記録と、結果がわかった記録。
    ///   同じ `id` の記録がすでにあれば、置き換えてください。
    public mutating func observe(_ state: RobotState, now: Date = .now) -> [MissionRecord] {
        // 累積値の意味は清掃中かどうかで変わるため、運転状態が届くまでは何もしない。
        guard let mission = state.mission else { return [] }
        var changes: [MissionRecord] = []

        if Self.isUnderway(mission) {
            track(mission, now: now)
        } else {
            if let record = closeActive(with: mission, now: now) { changes.append(record) }
            sawIdleThisConnection = true
        }
        if let counters = state.counters, counters.isComplete {
            for record in settle(with: counters, now: now) {
                if let index = changes.firstIndex(where: { $0.id == record.id }) {
                    changes[index] = record
                } else {
                    changes.append(record)
                }
            }
        }
        return changes
    }

    // MARK: 進行中の清掃

    private static func isUnderway(_ mission: MissionStatus) -> Bool {
        mission.isInProgress || ["run", "spot", "hmPostMsn", "hmMidMsn"].contains(mission.phase)
    }

    private static func larger(_ first: Int?, _ second: Int?) -> Int? {
        [first, second].compactMap(\.self).max()
    }

    private mutating func track(_ mission: MissionStatus, now: Date) {
        if let before = active?.missionNumber, let after = mission.missionNumber, before != after {
            // 見ていない間に別の清掃へ移った。前の分は累積値の差で数える。
            active = nil
        }
        var current = active ?? ActiveMission(
            missionNumber: mission.missionNumber,
            startedAt: sawIdleThisConnection ? now : nil
        )
        // 本体が開始時刻を報告していれば、そちらのほうが正確。
        // 900シリーズは途中充電をはさんでも同じ時刻を保ち、終わると0に戻す。
        current.startedAt = mission.startedAt ?? current.startedAt
        current.minutes = Self.larger(current.minutes, mission.minutes)
        current.areaSquareFeet = Self.larger(current.areaSquareFeet, mission.areaSquareFeet)
        if mission.errorCode != 0 { current.errorCode = mission.errorCode }
        // 続いているところを今回の接続で見たので、終わる瞬間もわかる。
        current.isCarriedOver = false
        active = current
    }

    private mutating func closeActive(with mission: MissionStatus, now: Date) -> MissionRecord? {
        guard let current = active else { return nil }
        active = nil

        // 終わる瞬間を見ていれば、番号が変わっていても同じ清掃（600番台は終了時に番号が進む）。
        // 見ていなければ、番号が同じときだけ、本体に残っている最終値を使う。
        let isSameMission = !current.isCarriedOver
            || (mission.missionNumber != nil && mission.missionNumber == current.missionNumber)
        let record = MissionRecord(
            kind: .observed,
            missionNumber: current.missionNumber,
            startedAt: current.startedAt,
            endedAt: current.isCarriedOver ? nil : now,
            recordedAt: now,
            minutes: isSameMission ? Self.larger(current.minutes, mission.minutes) : current.minutes,
            areaSquareFeet: isSameMission
                ? Self.larger(current.areaSquareFeet, mission.areaSquareFeet)
                : current.areaSquareFeet,
            outcome: current.settledOutcome ?? .unknown,
            errorCode: current.errorCode
        )
        if current.settledOutcome == nil { unsettled.append(record) }
        return record
    }

    // MARK: 累積値との照合

    /// 累積値が増えていれば、結果待ちの記録に割り当て、残りを未接続の間の清掃として記録する。
    private mutating func settle(with counters: LifetimeCounters, now: Date) -> [MissionRecord] {
        let isFirstComparison = !comparedThisConnection
        comparedThisConnection = true
        guard let before = checkpoint else {
            checkpoint = Checkpoint(counters: counters, at: now)
            return []
        }
        checkpoint = Checkpoint(counters: counters, at: now)

        let growth = Growth(from: before.counters, to: counters)
        guard var remaining = growth.missions, remaining > 0 else { return [] }
        var changes: [MissionRecord] = []

        // 新しい記録から割り当てる。それより古い記録は、本体が数えなかったとみなして手放す。
        let settled = unsettled.suffix(remaining)
        if !settled.isEmpty {
            unsettled = []
            remaining -= settled.count
            for var record in settled {
                record.outcome = growth.outcome ?? .unknown
                changes.append(record)
            }
        }
        // 終わったという報告より先に、累積値が届くことがある。
        if remaining > 0, !isFirstComparison, active != nil, active?.settledOutcome == nil {
            active?.settledOutcome = growth.outcome ?? .unknown
            remaining -= 1
        }
        guard remaining > 0 else { return changes }

        // ほかの清掃が混ざる場合、時間と面積は分けられないため空欄にする。
        let isPure = isFirstComparison && settled.isEmpty && active == nil
        changes.append(MissionRecord(
            kind: .whileDisconnected,
            count: remaining,
            periodStart: before.at,
            recordedAt: now,
            minutes: isPure ? growth.minutes : nil,
            areaSquareFeet: isPure ? growth.areaSquareFeet : nil,
            completedCount: isPure ? growth.completed : nil,
            cancelledCount: isPure ? growth.cancelled : nil,
            failedCount: isPure ? growth.failed : nil
        ))
        return changes
    }

    /// 2つの累積値の差。本体の初期化などで減っている項目は nil。
    private struct Growth {
        var missions: Int?
        var completed: Int?
        var cancelled: Int?
        var failed: Int?
        var minutes: Int?
        var areaSquareFeet: Int?

        init(from before: LifetimeCounters, to after: LifetimeCounters) {
            func difference(_ path: KeyPath<LifetimeCounters, Int?>) -> Int? {
                guard let old = before[keyPath: path], let new = after[keyPath: path], new >= old
                else { return nil }
                return new - old
            }
            completed = difference(\.completed)
            cancelled = difference(\.cancelled)
            failed = difference(\.failed)
            minutes = difference(\.totalMinutes)
            areaSquareFeet = difference(\.areaHundredSquareFeet).map { $0 * 100 }
            // 始まっただけの清掃を数えないよう、結果が出た回数を優先する。
            if let completed, let cancelled, let failed {
                missions = completed + cancelled + failed
            } else {
                missions = difference(\.missions)
            }
        }

        /// 増えたのが1種類だけなら、その結果。混ざっていて決められなければ nil。
        var outcome: MissionRecord.Outcome? {
            switch (completed ?? 0, cancelled ?? 0, failed ?? 0) {
            case (1..., 0, 0): .completed
            case (0, 1..., 0): .cancelled
            case (0, 0, 1...): .failed
            default: nil
            }
        }
    }
}
