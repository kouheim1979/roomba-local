import Foundation
import RoombaKit

/// 画面を試すための模擬の本体。通信は一切しない。
///
/// ここで作る値はすべて架空です。画面には必ず「デモ（模擬データ）」と表示し、
/// 端末の記録にも残しません。
struct DemoLink: RobotLink {
    let events: AsyncStream<RobotConnection.Event>
    private let engine: DemoEngine

    init() {
        let (stream, continuation) = AsyncStream<RobotConnection.Event>.makeStream()
        events = stream
        engine = DemoEngine(sink: continuation)
    }

    func start() {
        Task { await engine.start() }
    }

    func disconnect() async {
        await engine.stop()
    }

    func send(_ command: RoombaCommand, timestamp: Int) async throws {
        await engine.receive(command, timestamp: timestamp)
    }

    func send(settings: [String: JSONValue]) async throws {
        await engine.apply(settings)
    }
}

private actor DemoEngine {
    private let sink: AsyncStream<RobotConnection.Event>.Continuation
    private var phase = "charge"
    private var cycle = "none"
    private var battery = 82
    private var minutes = 0
    private var area = 0
    private var missionNumber = 214
    private var completed = 181
    private var cancelled = 24
    private var motion: Task<Void, Never>?
    private var clock: Task<Void, Never>?

    init(sink: AsyncStream<RobotConnection.Event>.Continuation) {
        self.sink = sink
    }

    func start() async {
        await pause(0.6)
        sink.yield(.loggedIn)
        await pause(0.5)
        report([
            "name": .string("デモ用ルンバ"),
            "sku": .string("R960（模擬）"),
            "softwareVer": .string("模擬データ"),
            "timezone": .string("Asia/Tokyo"),
            "utctime": .number(Date.now.timeIntervalSince1970.rounded()),
            "batPct": .number(Double(battery)),
            "bin": .object(["present": .bool(true), "full": .bool(false)]),
            "schedHold": .bool(false),
            "bbmssn": counters,
            "bbrun": .object(["hr": .number(168), "min": .number(35), "sqft": .number(724)]),
            "bbchg3": .object(["nLithChrg": .number(388), "nNimhChrg": .number(0)]),
            "cleanSchedule": .object([
                "cycle": .array(["none", "start", "none", "start", "none", "start", "none"].map { .string($0) }),
                "h": .array(Array(repeating: .number(10), count: 7)),
                "m": .array(Array(repeating: .number(30), count: 7))
            ]),
            "cleanMissionStatus": mission
        ])
        clock = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(8))
                guard !Task.isCancelled else { return }
                await self?.report(["signal": .object(["rssi": .number(-54), "snr": .number(36)])])
            }
        }
    }

    func stop() {
        motion?.cancel()
        clock?.cancel()
        sink.yield(.closed(nil))
        sink.finish()
    }

    func receive(_ command: RoombaCommand, timestamp: Int) async {
        await pause(0.6)
        report(["lastCommand": .object([
            "command": .string(command.rawValue),
            "time": .number(Double(timestamp)),
            "initiator": .string("localApp")
        ])])
        await pause(0.8)
        switch command {
        case .start:
            missionNumber += 1
            minutes = 0
            area = 0
            phase = "run"
            cycle = "clean"
            move { await $0.clean() }
        case .resume:
            phase = "run"
            move { await $0.clean() }
        case .pause:
            move(nil)
            phase = "stop"
        case .stop:
            move(nil)
            if cycle != "none" { cancelled += 1 }
            phase = "stop"
            cycle = "none"
            report(["bbmssn": counters])
        case .dock:
            phase = "hmUsrDock"
            move { await $0.dock() }
        case .find:
            return
        }
        report(["cleanMissionStatus": mission])
    }

    func apply(_ settings: [String: JSONValue]) async {
        await pause(0.8)
        report(settings)
    }

    // MARK: 模擬の動き

    private func clean() async {
        while !Task.isCancelled {
            await pause(3)
            guard !Task.isCancelled else { return }
            minutes += 1
            area += 9
            battery = max(10, battery - 1)
            report(["batPct": .number(Double(battery)), "cleanMissionStatus": mission])
        }
    }

    private func dock() async {
        await pause(6)
        guard !Task.isCancelled else { return }
        if cycle != "none" { cancelled += 1 }
        phase = "charge"
        cycle = "none"
        report(["cleanMissionStatus": mission, "bbmssn": counters])
    }

    private func move(_ action: (@Sendable (DemoEngine) async -> Void)?) {
        motion?.cancel()
        motion = action.map { action in
            Task { [weak self] in
                guard let self else { return }
                await action(self)
            }
        }
    }

    private var mission: JSONValue {
        .object([
            "cycle": .string(cycle),
            "phase": .string(phase),
            "error": .number(0),
            "notReady": .number(0),
            "mssnM": .number(Double(minutes)),
            "sqft": .number(Double(area)),
            "initiator": .string("localApp"),
            "nMssn": .number(Double(missionNumber))
        ])
    }

    private var counters: JSONValue {
        .object([
            "nMssn": .number(Double(completed + cancelled + 8)),
            "nMssnOk": .number(Double(completed)),
            "nMssnC": .number(Double(cancelled)),
            "nMssnF": .number(8),
            "aMssnM": .number(47)
        ])
    }

    private func report(_ values: [String: JSONValue]) {
        let message = JSONValue.object(["state": .object(["reported": .object(values)])])
        guard let payload = try? message.encoded() else { return }
        sink.yield(.received(topic: "demo", payload: payload))
    }

    private func pause(_ seconds: Double) async {
        try? await Task.sleep(for: .seconds(seconds))
    }
}

/// デモ画面に並べる、架空の履歴と電池の記録。
enum DemoSamples {
    static func missions(now: Date = .now) -> [MissionRecord] {
        let calendar = Calendar.current
        let plans: [(day: Int, hour: Int, minutes: Int, area: Int, outcome: MissionRecord.Outcome)] = [
            (1, 10, 52, 431, .completed), (3, 10, 49, 418, .completed),
            (5, 10, 18, 142, .cancelled), (6, 15, 55, 447, .completed),
            (8, 10, 51, 425, .completed), (12, 10, 9, 61, .failed),
            (33, 10, 50, 420, .completed), (35, 10, 48, 409, .completed)
        ]
        return plans.enumerated().compactMap { index, plan in
            guard let day = calendar.date(byAdding: .day, value: -plan.day, to: now),
                  let start = calendar.date(bySettingHour: plan.hour, minute: 30, second: 0, of: day)
            else { return nil }
            let end = start.addingTimeInterval(Double(plan.minutes + 6) * 60)
            return MissionRecord(
                kind: .observed, missionNumber: 214 - index, startedAt: start, endedAt: end,
                recordedAt: end, minutes: plan.minutes, areaSquareFeet: plan.area,
                outcome: plan.outcome, errorCode: plan.outcome == .failed ? 17 : nil
            )
        }
    }

    static func battery(now: Date = .now) -> [BatterySample] {
        // 3日おきに清掃で減り、充電で戻る形の架空の曲線。
        (0..<(30 * 8)).reversed().map { step in
            let date = now.addingTimeInterval(-Double(step) * 3 * 60 * 60)
            let position = step % 24
            let percent = switch position {
            case 6: 46
            case 5: 71
            case 4: 93
            default: 100
            }
            return BatterySample(date: date, percent: percent, isCharging: position == 5 || position == 4)
        }
    }
}
