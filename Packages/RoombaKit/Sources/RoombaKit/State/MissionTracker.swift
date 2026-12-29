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
public struct MissionTracker: Codable, Sendable, Equatable {
    struct Checkpoint: Codable, Sendable, Equatable {
        var counters: LifetimeCounters
        var at: Date
    }

    struct ActiveMission: Codable, Sendable, Equatable {
        var missionNumber: Int?
        var firstSeenAt: Date
        var startedAt: Date?
        var minutes: Int?
        var areaSquareFeet: Int?
        var errorCode: Int?
        var countersAtStart: LifetimeCounters?
    }

    private(set) var checkpoint: Checkpoint?
    private(set) var active: ActiveMission?

    /// 今回の接続で、清掃していない状態を見たことがあるか。開始時刻の判断に使う。
    private var sawIdleThisConnection = false
    /// 今回の接続で、未接続の間の差をもう計算したか。
    private var comparedThisConnection = false
    /// `active` が、前回の接続中に見始めた清掃か。
    private var activeIsFromEarlierConnection = false
    /// 前回の接続中に見始めて、今回の接続で記録した清掃の数。差から除くために数える。
    private var carriedOverRecords = 0
    /// 終了直後で、結果（完了・中止など）の反映を待っている記録。
    private var awaitingOutcome: AwaitingOutcome?

    struct AwaitingOutcome: Codable, Sendable, Equatable {
        var record: MissionRecord
        var countersAtStart: LifetimeCounters?
        var deadline: Date
    }

    private static let outcomeWait: TimeInterval = 20

    public init() {}

    /// 接続が確立するたびに呼ぶ。前回、結果待ちのまま残った記録があれば返す。
    public mutating func connectionOpened() -> [MissionRecord] {
        sawIdleThisConnection = false
        comparedThisConnection = false
        carriedOverRecords = 0
        activeIsFromEarlierConnection = active != nil
        return flushAwaitingRecord()
    }

    /// 接続が切れたときに呼ぶ。結果待ちの記録があれば確定する。
    public mutating func connectionClosed() -> [MissionRecord] {
        flushAwaitingRecord()
    }

    private mutating func flushAwaitingRecord() -> [MissionRecord] {
        guard let waiting = awaitingOutcome else { return [] }
        awaitingOutcome = nil
        return [waiting.record]
    }

    /// 受信した状態を取り込み、新しくできた履歴を返す。
    public mutating func observe(_ state: RobotState, now: Date = .now) -> [MissionRecord] {
        var finished: [MissionRecord] = []

        if let mission = state.mission {
            if Self.isUnderway(mission) {
                track(mission, counters: state.counters, now: now)
            } else {
                if active != nil {
                    closeActive(with: mission, now: now)
                }
                sawIdleThisConnection = true
            }
        }

        if let counters = state.counters, counters.isComplete {
            if !comparedThisConnection {
                comparedThisConnection = true
                if let gap = gapRecord(until: counters, now: now) { finished.append(gap) }
            }
            checkpoint = Checkpoint(counters: counters, at: now)
        }

        if let settled = settleOutcome(counters: state.counters, now: now) {
            finished.append(settled)
        }
        return finished
    }

    // MARK: 進行中の清掃

    private static func isUnderway(_ mission: MissionStatus) -> Bool {
        mission.isInProgress || ["run", "spot", "hmPostMsn", "hmMidMsn"].contains(mission.phase)
    }

    private mutating func track(
        _ mission: MissionStatus,
        counters: LifetimeCounters?,
        now: Date
    ) {
        if let current = active,
           let before = current.missionNumber,
           let after = mission.missionNumber,
           before != after {
            // 見ていない間に別の清掃へ移った。前の分は累積値の差で数える。
            active = nil
            activeIsFromEarlierConnection = false
        }
        if active == nil {
            active = ActiveMission(
                missionNumber: mission.missionNumber,
                firstSeenAt: now,
                startedAt: mission.startedAt ?? (sawIdleThisConnection ? now : nil),
                countersAtStart: counters
            )
        }
        if active?.startedAt == nil { active?.startedAt = mission.startedAt }
        if active?.countersAtStart == nil { active?.countersAtStart = counters }
        if let minutes = mission.minutes {
            active?.minutes = max(minutes, active?.minutes ?? 0)
        }
        if let area = mission.areaSquareFeet {
            active?.areaSquareFeet = max(area, active?.areaSquareFeet ?? 0)
        }
        if mission.errorCode != 0 { active?.errorCode = mission.errorCode }
    }

    private mutating func closeActive(with mission: MissionStatus, now: Date) {
        guard let current = active else { return }
        active = nil
        // 終わる瞬間を見ていなければ、終了時刻はわからない。
        let sawEnding = !activeIsFromEarlierConnection
        if activeIsFromEarlierConnection { carriedOverRecords += 1 }
        activeIsFromEarlierConnection = false

        // 番号が同じなら、本体に残っている最終値のほうが新しい。
        let isSameMission = mission.missionNumber != nil
            && mission.missionNumber == current.missionNumber
        let minutes = isSameMission
            ? [current.minutes, mission.minutes].compactMap { $0 }.max()
            : current.minutes
        let area = isSameMission
            ? [current.areaSquareFeet, mission.areaSquareFeet].compactMap { $0 }.max()
            : current.areaSquareFeet

        let record = MissionRecord(
            kind: .observed,
            missionNumber: current.missionNumber,
            startedAt: current.startedAt,
            endedAt: sawEnding ? now : nil,
            recordedAt: now,
            minutes: minutes,
            areaSquareFeet: area,
            errorCode: current.errorCode
        )
        awaitingOutcome = AwaitingOutcome(
            record: record,
            // 別の清掃がはさまっていたら、累積値の差からは結果を判定できない。
            countersAtStart: isSameMission ? current.countersAtStart : nil,
            deadline: now.addingTimeInterval(Self.outcomeWait)
        )
    }

    // MARK: 結果の判定

    private mutating func settleOutcome(
        counters: LifetimeCounters?,
        now: Date
    ) -> MissionRecord? {
        guard var waiting = awaitingOutcome else { return nil }
        if let before = waiting.countersAtStart, let after = counters {
            func grew(_ path: KeyPath<LifetimeCounters, Int?>) -> Bool {
                guard let old = before[keyPath: path], let new = after[keyPath: path] else {
                    return false
                }
                return new > old
            }
            if grew(\.failed) {
                waiting.record.outcome = .failed
            } else if grew(\.cancelled) {
                waiting.record.outcome = .cancelled
            } else if grew(\.completed) {
                waiting.record.outcome = .completed
            }
        }
        guard waiting.record.outcome != .unknown || now >= waiting.deadline else { return nil }
        awaitingOutcome = nil
        return waiting.record
    }

    // MARK: 未接続の間

    private func gapRecord(until counters: LifetimeCounters, now: Date) -> MissionRecord? {
        guard let checkpoint else { return nil }
        let before = checkpoint.counters

        func difference(_ path: KeyPath<LifetimeCounters, Int?>) -> Int? {
            guard let old = before[keyPath: path], let new = counters[keyPath: path], new >= old
            else { return nil }
            return new - old
        }

        // いま清掃中なら、始まっただけの清掃を数えないよう、結果が出た回数の差を使う。
        let finishedDifference = before.finishedMissions.flatMap { old in
            counters.finishedMissions.map { $0 - old }
        }
        let missionDifference = active == nil
            ? difference(\.missions)
            : finishedDifference ?? difference(\.missions)
        guard let total = missionDifference else { return nil }

        let count = total - carriedOverRecords
        guard count > 0 else { return nil }

        // ほかの清掃が混ざる場合、時間と面積は分けられないため空欄にする。
        let isPure = carriedOverRecords == 0 && active == nil
        return MissionRecord(
            kind: .whileDisconnected,
            count: count,
            periodStart: checkpoint.at,
            recordedAt: now,
            minutes: isPure ? difference(\.totalMinutes) : nil,
            areaSquareFeet: isPure ? difference(\.areaHundredSquareFeet).map { $0 * 100 } : nil,
            completedCount: isPure ? difference(\.completed) : nil,
            cancelledCount: isPure ? difference(\.cancelled) : nil,
            failedCount: isPure ? difference(\.failed) : nil
        )
    }
}
