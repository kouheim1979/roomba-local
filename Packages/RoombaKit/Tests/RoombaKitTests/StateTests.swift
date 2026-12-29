import Foundation
import Testing
@testable import RoombaKit

@Suite("状態の解釈")
struct RobotStateTests {
    @Test("何も届いていなければ、すべて不明のまま")
    func emptyState() {
        let state = RobotState()
        #expect(state.batteryPercent == nil)
        #expect(state.mission == nil)
        #expect(state.isBinFull == nil)
        #expect(state.counters == nil)
        #expect(state.schedule == nil)
        #expect(state.activity == .unknown)
        #expect(!state.hasCoreStatus)
    }

    @Test("960の接続直後の電文を順に取り込む")
    func connectSequence() {
        let state = TestData.connectedState()
        #expect(state.hasCoreStatus)
        #expect(state.batteryPercent == 87)
        #expect(state.activity == .charging)
        #expect(state.isBinFull == false)
        #expect(state.name == "テスト用ルンバ")
        #expect(state.firmware == "v2.4.17-138")
        #expect(state.timeZoneIdentifier == nil, "空文字は未設定として扱う")
        #expect(state.signalStrength == -52)
        #expect(state.chargeCycles == 233)
        #expect(state.counters?.missions == 120)
        #expect(state.counters?.totalMinutes == 97 * 60 + 12)
        #expect(state.lastCommand?.command == "dock")
    }

    @Test("累積面積は100平方フィート単位から換算する")
    func lifetimeArea() throws {
        let area = try #require(TestData.connectedState().counters?.totalAreaSquareMeters)
        #expect(abs(area - 3827.6) < 0.1)
    }

    @Test("差分は、触れていない項目を残して重ねる")
    func deltaMerge() {
        var state = TestData.connectedState()
        let keys = state.apply(TestData.report(#"{"bin":{"full":true}}"#))
        #expect(keys == ["bin"])
        #expect(state.isBinFull == true)
        #expect(state.isBinPresent == true, "同じ bin の中の別項目は残る")
        #expect(state.batteryPercent == 87)
    }

    @Test("状態ではない電文や壊れた電文では変わらない", arguments: [
        "", "{", "[]", "12", "{}", #"{"state":{}}"#, #"{"state":{"reported":3}}"#
    ])
    func ignoresUnrelatedPayload(text: String) {
        var state = TestData.connectedState()
        let before = state
        let keys = state.apply(Data(text.utf8))
        #expect(keys.isEmpty)
        #expect(state == before)
    }

    @Test("範囲外の電池残量は表示しない")
    func batteryOutOfRange() {
        var state = RobotState()
        state.apply(TestData.report(#"{"batPct":255}"#))
        #expect(state.batteryPercent == nil)
    }
}

@Suite("動作状態")
struct RobotActivityTests {
    @Test("phaseとcycleから判断する", arguments: [
        ("run", "clean", RobotActivity.cleaning),
        ("stop", "clean", .paused),
        ("stop", "none", .stopped),
        ("pause", "clean", .paused),
        ("charge", "clean", .rechargingMidMission),
        ("hmUsrDock", "none", .returningByRequest),
        ("hmPostMsn", "clean", .returningAfterMission),
        ("hmMidMsn", "clean", .returningToRecharge),
        ("stuck", "clean", .stuck),
        ("chargingerror", "none", .chargingError),
        ("somethingNew", "none", .other("somethingNew"))
    ])
    func mapping(phase: String, cycle: String, expected: RobotActivity) {
        var state = RobotState()
        state.apply(TestData.mission(phase: phase, cycle: cycle))
        #expect(state.activity == expected)
    }

    @Test("充電中と充電完了を残量で分ける")
    func charging() {
        var state = RobotState()
        state.apply(TestData.mission(phase: "charge", cycle: "none"))
        #expect(state.activity == .docked)
        state.apply(TestData.report(#"{"batPct":99}"#))
        #expect(state.activity == .charging)
        state.apply(TestData.report(#"{"batPct":100}"#))
        #expect(state.activity == .fullyCharged)
    }

    @Test("CLEANボタンは、状態に合わせて開始か再開になる")
    func primaryCommand() {
        #expect(RobotActivity.charging.primaryCommand == .start)
        #expect(RobotActivity.stopped.primaryCommand == .start)
        #expect(RobotActivity.paused.primaryCommand == .resume)
        #expect(RobotActivity.cleaning.primaryCommand == nil)
        #expect(RobotActivity.unknown.primaryCommand == nil)
        #expect(RobotActivity.other("x").primaryCommand == nil)
    }

    @Test("清掃中の帰還は、先に一時停止する")
    func dockingRules() {
        #expect(RobotActivity.cleaning.needsPauseBeforeDocking)
        #expect(!RobotActivity.paused.needsPauseBeforeDocking)
        #expect(!RobotActivity.charging.canReturnHome)
    }
}

@Suite("操作指令の追跡")
struct CommandRecordTests {
    private let start = Date(timeIntervalSince1970: 1_790_000_000)

    private func sentRecord(_ command: RoombaCommand, from state: RobotState) -> CommandRecord {
        var record = CommandRecord(command: command, state: state, now: start)
        #expect(record.stage == .sending)
        record.markSent()
        return record
    }

    @Test("送信しただけでは、動作したことにしない")
    func sentIsNotConfirmed() {
        var state = TestData.connectedState()
        var record = sentRecord(.start, from: state)
        let keys = state.apply(TestData.report(#"{"signal":{"rssi":-50}}"#))
        record.observe(state, updatedKeys: keys, at: start)
        #expect(record.stage == .sent)
        #expect(!record.isFinished)
    }

    @Test("受付の確認と動作の確認を分ける")
    func acceptedThenConfirmed() {
        var state = TestData.connectedState()
        var record = sentRecord(.start, from: state)

        var keys = state.apply(TestData.report(
            #"{"lastCommand":{"command":"start","time":1790000000,"initiator":"localApp"}}"#
        ))
        record.observe(state, updatedKeys: keys, at: start)
        #expect(record.stage == .accepted)

        keys = state.apply(TestData.mission(phase: "run", cycle: "clean"))
        record.observe(state, updatedKeys: keys, at: start)
        #expect(record.stage == .confirmed)
    }

    @Test("別の時刻の指令は、自分の指令の受付とみなさない")
    func foreignEcho() {
        var state = TestData.connectedState()
        var record = sentRecord(.start, from: state)
        let keys = state.apply(TestData.report(
            #"{"lastCommand":{"command":"start","time":1789999999,"initiator":"schedule"}}"#
        ))
        record.observe(state, updatedKeys: keys, at: start)
        #expect(record.stage == .sent)
    }

    @Test("時間内に動かなければ、未確認で終える")
    func expiry() {
        let state = TestData.connectedState()
        var record = sentRecord(.start, from: state)
        record.expireIfNeeded(state: state, at: start.addingTimeInterval(29))
        #expect(record.stage == .sent)
        record.expireIfNeeded(state: state, at: start.addingTimeInterval(30))
        #expect(record.stage == .unconfirmed)
        #expect(record.statusText.contains("再送はしていません"))
    }

    @Test("本体が開始できない理由を返したら、それを示す")
    func refusal() {
        var state = TestData.connectedState()
        var record = sentRecord(.start, from: state)
        var keys = state.apply(TestData.report(
            #"{"lastCommand":{"command":"start","time":1790000000,"initiator":"localApp"}}"#
        ))
        record.observe(state, updatedKeys: keys, at: start)
        keys = state.apply(TestData.mission(phase: "charge", cycle: "none", notReady: 7))
        record.observe(state, updatedKeys: keys, at: start)
        guard case .refused(let problem) = record.stage else {
            Issue.record("拒否として扱われていない: \(record.stage)")
            return
        }
        #expect(problem.code == 7)
    }

    @Test("前回のエラーが残っているだけなら、すぐには失敗にしない")
    func staleErrorIsNotRefusal() {
        var state = RobotState()
        state.apply(TestData.mission(phase: "stop", cycle: "none", error: 17))
        var record = sentRecord(.start, from: state)
        var keys = state.apply(TestData.mission(phase: "stop", cycle: "none", error: 17))
        record.observe(state, updatedKeys: keys, at: start.addingTimeInterval(1))
        #expect(record.stage == .sent)
        keys = state.apply(TestData.mission(phase: "run", cycle: "clean"))
        record.observe(state, updatedKeys: keys, at: start.addingTimeInterval(2))
        #expect(record.stage == .confirmed)
    }

    @Test("通信が切れたら結果不明にし、あとから届いても変えない")
    func interruption() {
        var state = TestData.connectedState()
        var record = sentRecord(.start, from: state)
        record.markInterrupted(at: start)
        #expect(record.stage == .interrupted)
        let keys = state.apply(TestData.mission(phase: "run", cycle: "clean"))
        record.observe(state, updatedKeys: keys, at: start)
        #expect(record.stage == .interrupted)
    }

    @Test("一時停止から停止したことを見分ける")
    func stopFromPause() {
        var state = RobotState()
        state.apply(TestData.mission(phase: "stop", cycle: "clean"))
        var record = sentRecord(.stop, from: state)
        var keys = state.apply(TestData.mission(phase: "stop", cycle: "clean"))
        record.observe(state, updatedKeys: keys, at: start)
        #expect(record.stage == .sent, "状態が変わっていないので、まだ確認できない")
        keys = state.apply(TestData.mission(phase: "stop", cycle: "none"))
        record.observe(state, updatedKeys: keys, at: start)
        #expect(record.stage == .confirmed)
    }
}

@Suite("清掃履歴")
struct MissionTrackerTests {
    private let t0 = Date(timeIntervalSince1970: 1_790_000_000)

    /// 接続直後の状態まで進めた追跡器。
    private func connectedTracker() -> (MissionTracker, RobotState) {
        var tracker = MissionTracker()
        var records = tracker.connectionOpened()
        var state = RobotState()
        for message in TestData.connectSequence {
            state.apply(message.payload)
            records += tracker.observe(state, now: t0)
        }
        #expect(records.isEmpty)
        return (tracker, state)
    }

    @Test("接続中の清掃を、本体の値だけで記録する")
    func observedMission() throws {
        var (tracker, state) = connectedTracker()
        state.apply(TestData.mission(phase: "run", cycle: "clean"))
        var early = tracker.observe(state, now: t0 + 60)
        state.apply(TestData.mission(phase: "run", cycle: "clean", minutes: 30, area: 240))
        early += tracker.observe(state, now: t0 + 1860)
        state.apply(TestData.mission(phase: "charge", cycle: "none", minutes: 31, area: 250))
        early += tracker.observe(state, now: t0 + 1920)
        #expect(early.isEmpty, "結果が出るまで少し待つ")
        state.apply(TestData.missionCounters(ok: 101))
        let records = tracker.observe(state, now: t0 + 1921)

        let record = try #require(records.first)
        #expect(records.count == 1)
        #expect(record.kind == .observed)
        #expect(record.missionNumber == 121)
        #expect(record.startedAt == t0 + 60)
        #expect(record.endedAt == t0 + 1920)
        #expect(record.minutes == 31)
        #expect(record.areaSquareFeet == 250)
        #expect(record.outcome == .completed)
    }

    @Test("結果が届かなければ、不明のまま記録する")
    func unknownOutcome() throws {
        var (tracker, state) = connectedTracker()
        state.apply(TestData.mission(phase: "run", cycle: "clean", minutes: 5))
        _ = tracker.observe(state, now: t0 + 60)
        state.apply(TestData.mission(phase: "stop", cycle: "none", minutes: 5))
        let early = tracker.observe(state, now: t0 + 400)
        #expect(early.isEmpty)
        let records = tracker.observe(state, now: t0 + 425)
        #expect(records.map(\.outcome) == [.unknown])
    }

    @Test("未接続の間の清掃は、累積値の差で合計だけを出す")
    func gapWhileDisconnected() throws {
        var (tracker, _) = connectedTracker()
        var early = tracker.connectionClosed()

        early += tracker.connectionOpened()
        var state = RobotState()
        state.apply(TestData.mission(phase: "charge", cycle: "none", number: 123))
        early += tracker.observe(state, now: t0 + 9000)
        state.apply(TestData.missionCounters(ok: 102, cancelled: 16))
        early += tracker.observe(state, now: t0 + 9000)
        #expect(early.isEmpty, "時間と面積も届くまで待つ")
        state.apply(TestData.runCounters(hours: 98, minutes: 42, area: 419))
        let records = tracker.observe(state, now: t0 + 9010)

        let record = try #require(records.first)
        #expect(records.count == 1)
        #expect(record.kind == .whileDisconnected)
        #expect(record.count == 3)
        #expect(record.minutes == 90)
        #expect(record.areaSquareFeet == 700)
        #expect(record.completedCount == 2)
        #expect(record.cancelledCount == 1)
        #expect(record.periodStart == t0)
        let again = tracker.observe(state, now: t0 + 9020)
        #expect(again.isEmpty, "同じ差を二度数えない")
    }

    @Test("見ている途中で切断した清掃を、二重に数えない")
    func carriedOverMission() throws {
        var (tracker, before) = connectedTracker()
        before.apply(TestData.mission(phase: "run", cycle: "clean", minutes: 10, area: 80))
        _ = tracker.observe(before, now: t0 + 600)
        var early = tracker.connectionClosed()
        early += tracker.connectionOpened()
        #expect(early.isEmpty)
        var state = RobotState()
        state.apply(TestData.mission(phase: "charge", cycle: "none", minutes: 40, area: 300))
        var records = tracker.observe(state, now: t0 + 9000)
        state.apply(TestData.missionCounters(ok: 101))
        records += tracker.observe(state, now: t0 + 9001)
        state.apply(TestData.runCounters(hours: 97, minutes: 52, area: 415))
        records += tracker.observe(state, now: t0 + 9005)

        #expect(records.count == 1)
        let record = try #require(records.first)
        #expect(record.kind == .observed)
        #expect(record.minutes == 40, "本体に残っていた最終値を使う")
        #expect(record.endedAt == nil, "終わる瞬間を見ていないので、終了時刻は空欄")
        #expect(record.outcome == .completed)
    }

    @Test("保存して読み直しても続きから数えられる")
    func persistence() throws {
        let (tracker, _) = connectedTracker()
        let data = try JSONEncoder().encode(tracker)
        let restored = try JSONDecoder().decode(MissionTracker.self, from: data)
        #expect(restored == tracker)
    }
}

@Suite("予定")
struct CleanScheduleTests {
    @Test("日曜始まりの7日分を読み取る")
    func decode() throws {
        let schedule = try #require(TestData.connectedState().schedule)
        #expect(schedule.days.map(\.isEnabled) == [false, true, false, true, false, true, false])
        #expect(schedule.days[1].hour == 10)
        #expect(schedule.days[1].minute == 30)
    }

    @Test("書き込み用に戻しても同じ内容になる")
    func roundTrip() throws {
        let schedule = try #require(TestData.connectedState().schedule)
        var state = RobotState()
        state.apply(try JSONValue.object([
            "state": .object(["reported": .object(["cleanSchedule": schedule.json])])
        ]).encoded())
        #expect(state.schedule == schedule)
    }

    @Test("あり得ない時刻や日数は受け付けない")
    func rejectsInvalid() {
        let day = CleanSchedule.Day(isEnabled: true, hour: 24, minute: 0)
        #expect(CleanSchedule(days: Array(repeating: day, count: 7)) == nil)
        #expect(CleanSchedule(days: []) == nil)
    }
}

@Suite("エラーの説明")
struct ErrorCatalogTests {
    @Test("異常なしなら何も出さない")
    func noProblem() {
        #expect(ErrorCatalog.problem(for: 0) == nil)
        #expect(ErrorCatalog.startBlocker(for: 0) == nil)
    }

    @Test("知らない番号は、意味を推測せず番号を示す")
    func unknownCode() throws {
        let problem = try #require(ErrorCatalog.problem(for: 9999))
        #expect(problem.advice.contains("9999"))
        let blocker = try #require(ErrorCatalog.startBlocker(for: 77))
        #expect(blocker.advice.contains("77"))
    }

    @Test("すべての説明に題と対処がある", arguments: 1...130)
    func everyEntryIsComplete(code: Int) throws {
        let problem = try #require(ErrorCatalog.problem(for: code))
        #expect(!problem.title.isEmpty)
        #expect(!problem.advice.isEmpty)
    }
}
