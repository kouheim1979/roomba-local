import Foundation
import Observation
import RoombaKit

/// 本体1台との接続・状態・操作をまとめる。
@MainActor
@Observable
final class RobotSession {
    enum Link: Equatable {
        case idle
        case waitingForPermission
        case connecting
        /// 認証は済み、最初の状態データを待っている。
        case waitingForStatus
        case online
        case failed(ConnectionFailure)
    }

    /// 画面上部の丸印の色分け。
    enum Health {
        case good, pending, bad
    }

    private(set) var profile: RobotProfile
    let records: RobotRecords

    private(set) var link: Link = .idle
    /// 今回の接続で受信した状態。接続のたびに空から始める。
    private(set) var state = RobotState()
    private(set) var lastReceivedAt: Date?
    private(set) var tls: TLSDetails?
    private(set) var latestCommand: CommandRecord?
    /// 次に自動でつなぎ直す時刻。
    private(set) var nextRetryAt: Date?
    /// 指令とは別に、操作の途中経過として見せる文。
    private(set) var operationNote: String?

    private var connection: (any RobotLink)?
    private var supervisor: Task<Void, Never>?
    private let makeLink: @MainActor (RobotProfile) throws -> any RobotLink
    private let onUpdate: @MainActor (RobotSession) -> Void

    init(
        profile: RobotProfile,
        records: RobotRecords,
        makeLink: @escaping @MainActor (RobotProfile) throws -> any RobotLink,
        onUpdate: @escaping @MainActor (RobotSession) -> Void
    ) {
        self.profile = profile
        self.records = records
        self.makeLink = makeLink
        self.onUpdate = onUpdate
    }

    // MARK: 表示用

    var displayName: String { profile.displayName }

    var health: Health {
        switch link {
        case .online: .good
        case .connecting, .waitingForStatus, .waitingForPermission: .pending
        case .idle, .failed: .bad
        }
    }

    var linkTitle: String {
        switch link {
        case .idle: "オフライン"
        case .waitingForPermission: "許可を待っています"
        case .connecting: "接続しています"
        case .waitingForStatus: "接続済み・状態を待っています"
        case .online: "オンライン"
        case .failed: "オフライン"
        }
    }

    var failure: ConnectionFailure? {
        guard case .failed(let failure) = link else { return nil }
        return failure
    }

    var isOnline: Bool { link == .online }

    /// 指令の結果待ちなど、新しい操作を受け付けられない状態か。
    var isBusy: Bool {
        operationNote != nil || (latestCommand.map { !$0.isFinished } ?? false)
    }

    // MARK: 接続

    func activate() {
        guard supervisor == nil else { return }
        supervisor = Task { [weak self] in
            await self?.superviseConnection()
        }
    }

    /// 切断の電文を送ってから閉じる。本体の接続枠を空けるため、必ず終わりまで待つ。
    func deactivate() async {
        supervisor?.cancel()
        supervisor = nil
        nextRetryAt = nil
        await connection?.disconnect()
        connection = nil
        latestCommand?.markInterrupted()
        link = .idle
    }

    func reconnect() async {
        await deactivate()
        // 本体が接続枠を空けるまで少し待つ。
        try? await Task.sleep(for: .seconds(1))
        activate()
    }

    func update(profile: RobotProfile) {
        self.profile = profile
    }

    private func superviseConnection() async {
        var attempt = 0
        while !Task.isCancelled {
            nextRetryAt = nil
            let started = Date.now
            let failure = await runOnce()
            if Task.isCancelled { return }

            // 直前の接続が長く続いていたなら、待ち時間を最初に戻す。
            if Date.now.timeIntervalSince(started) > 120 { attempt = 0 }
            attempt += 1

            let reason = failure ?? .closedByRobot
            link = .failed(reason)
            guard reason.isRetryable else {
                supervisor = nil
                return
            }
            let delay = min(60, pow(2, Double(min(attempt, 6))))
            nextRetryAt = .now.addingTimeInterval(delay)
            do {
                try await Task.sleep(for: .seconds(delay))
            } catch {
                return
            }
        }
    }

    /// 1回つなぎ、切れるまで受信し続ける。
    private func runOnce() async -> ConnectionFailure? {
        state = RobotState()
        tls = nil
        link = .connecting

        let connection: any RobotLink
        do {
            connection = try makeLink(profile)
        } catch let failure as ConnectionFailure {
            return failure
        } catch {
            return .other(error.localizedDescription)
        }
        self.connection = connection
        connection.start()

        var failure: ConnectionFailure?
        for await event in connection.events {
            switch event {
            case .waitingForPermission:
                link = .waitingForPermission
            case .secured(let details):
                tls = details
                link = .connecting
            case .loggedIn:
                link = .waitingForStatus
                records.connectionOpened()
            case .received(_, let payload):
                receive(payload)
            case .closed(let reason):
                failure = reason
            }
        }

        records.connectionClosed()
        // 切断をまたいで指令を送り直すことはしない。結果は「不明」とする。
        latestCommand?.markInterrupted()
        self.connection = nil
        return failure
    }

    private func receive(_ payload: Data) {
        let now = Date.now
        let updatedKeys = state.apply(payload)
        lastReceivedAt = now
        latestCommand?.observe(state, updatedKeys: updatedKeys, at: now)
        if link == .waitingForStatus, state.hasCoreStatus { link = .online }
        records.record(state, robotName: displayName, isDemo: profile.isDemo, at: now)
        onUpdate(self)
    }

    // MARK: 操作

    /// 指令を送り、本体の動作を確認できるか、待ち時間が過ぎるまで見届ける。
    ///
    /// - Returns: 終わった指令の記録。送れる状態でなければ nil。
    @discardableResult
    func perform(_ command: RoombaCommand) async -> CommandRecord? {
        guard isOnline, let connection, latestCommand.map(\.isFinished) ?? true else { return nil }

        let record = CommandRecord(command: command, state: state)
        latestCommand = record
        do {
            try await connection.send(command, timestamp: record.timestamp)
            latestCommand?.markSent()
        } catch {
            latestCommand?.markFailedToSend()
        }

        while let current = latestCommand, current.id == record.id, !current.isFinished {
            do {
                try await Task.sleep(for: .milliseconds(200))
            } catch {
                break
            }
            latestCommand?.expireIfNeeded(state: state)
        }
        return latestCommand
    }

    /// 中央のCLEANボタン。状態に合わせて開始か再開を送る。
    func performPrimary() async {
        guard let command = state.activity.primaryCommand else { return }
        await perform(command)
    }

    /// ホームベースへ戻す。清掃中は、先に一時停止してから帰還を指示する。
    @discardableResult
    func returnHome() async -> CommandRecord? {
        guard isOnline, !isBusy, state.activity.canReturnHome else { return nil }
        if state.activity.needsPauseBeforeDocking {
            operationNote = "帰還の前に、いったん停止しています"
            defer { operationNote = nil }
            let paused = await perform(.pause)
            guard paused?.isSuccess == true else { return paused }
        }
        return await perform(.dock)
    }

    /// 週間予定を本体に書き込み、読み返して一致するかを確かめる。
    func save(_ schedule: CleanSchedule) async -> ScheduleSaveResult {
        guard isOnline, let connection else { return .notConnected }
        do {
            try await connection.send(settings: ["cleanSchedule": schedule.json])
        } catch {
            return .notSent
        }
        let deadline = Date.now.addingTimeInterval(20)
        while Date.now < deadline {
            if state.schedule == schedule { return .saved }
            guard isOnline, (try? await Task.sleep(for: .milliseconds(300))) != nil else { break }
        }
        return .unconfirmed
    }

    enum ScheduleSaveResult: Equatable {
        case saved
        case unconfirmed
        case notSent
        case notConnected
    }

    /// 接続して状態が届くまで待つ。Siriショートカットやバックグラウンドで使う。
    func waitUntilOnline(timeout: TimeInterval) async -> Bool {
        activate()
        let deadline = Date.now.addingTimeInterval(timeout)
        while Date.now < deadline {
            switch link {
            case .online: return true
            case .failed(let failure) where !failure.isRetryable: return false
            default: break
            }
            guard (try? await Task.sleep(for: .milliseconds(200))) != nil else { return false }
        }
        return isOnline
    }
}
