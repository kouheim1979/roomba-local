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
        /// 切断の直後などで、本体が次の接続を受け付けるのを待っている。
        case settling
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
    /// IPアドレスの変更に合わせて、登録を書き換えたか。
    private(set) var didFollowAddressChange = false

    /// 実際につなぐ相手。探し直したアドレスや切り替えた方式は、証明書で本人と
    /// 確かめられてから `profile` に書き込む。
    private var target: RobotProfile
    private var connection: (any RobotLink)?
    /// `connection` を作り直した回数。古い接続の後片づけが、新しい接続に触れないために使う。
    private var connectionCount = 0
    private var supervisor: Task<Void, Never>?
    private let services: Services

    /// 外とのやりとり。実機とデモで入れ替える。
    struct Services {
        var makeLink: @MainActor (RobotProfile) async throws -> any RobotLink
        /// 本体のいまのIPアドレスを探す。見つからなければ nil。
        var locate: @MainActor (RobotProfile) async -> String?
        /// 状態を受信するたびに呼ぶ。
        var didUpdate: @MainActor (RobotSession) -> Void
        /// アドレスや暗号化の方式を覚え直したときに呼ぶ。
        var didChangeProfile: @MainActor (RobotProfile) -> Void
    }

    init(profile: RobotProfile, records: RobotRecords, services: Services) {
        self.profile = profile
        self.records = records
        self.services = services
        target = profile
    }

    // MARK: 表示用

    var displayName: String { profile.displayName }

    var health: Health {
        switch link {
        case .online: .good
        case .connecting, .settling, .waitingForStatus, .waitingForPermission: .pending
        case .idle, .failed: .bad
        }
    }

    var linkTitle: String {
        switch link {
        case .idle: "オフライン"
        case .waitingForPermission: "許可を待っています"
        case .connecting: "接続しています"
        case .settling: "本体の準備を待っています"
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
        target = profile
        didFollowAddressChange = false
    }

    /// 切れるたびに `ReconnectPolicy` の判断に従ってつなぎ直す。
    private func superviseConnection() async {
        var policy = ReconnectPolicy()
        while !Task.isCancelled {
            nextRetryAt = nil
            let end = await runOnce()
            if Task.isCancelled { return }

            let reason = interpret(end.failure)
            switch policy.next(after: reason, secondsOnline: end.secondsOnline) {
            case .stop(let final):
                link = .failed(final)
                supervisor = nil
                return
            case .waitForNetwork:
                link = .failed(.wifiUnavailable)
                await LocalLink.waitUntilAvailable()
            case .retry(let plan):
                link = plan.isQuiet ? .settling : .failed(reason)
                if plan.switchesEngine { target.tlsEngine = (target.tlsEngine ?? .modern).alternative }
                if plan.looksUpAddress { await lookUpAddress() }
                await wait(for: plan)
            }
        }
    }

    private func interpret(_ failure: ConnectionFailure?) -> ConnectionFailure {
        if case .certificateRejected = failure, target.host != profile.host {
            // 探し直して見つけた相手が別人だった。登録済みのアドレスに戻して続ける。
            target.host = profile.host
            return .noResponse
        }
        return failure ?? .closedByRobot
    }

    /// ルーターが本体に別のIPアドレスを割り当てていないか探す。
    ///
    /// ここで見つけた相手は名乗っているだけなので、まだ信用しない。
    /// 接続するときに証明書の指紋を照合し、一致したら登録を書き換える。
    private func lookUpAddress() async {
        if let host = await services.locate(profile), !Task.isCancelled { target.host = host }
    }

    /// 証明書で本人と確かめられた接続先と方式を、次回のために覚える。
    private func remember(_ details: TLSDetails) {
        guard target.host != profile.host || details.engine != profile.tlsEngine else { return }
        if target.host != profile.host { didFollowAddressChange = true }
        profile.host = target.host
        profile.tlsEngine = details.engine
        target.tlsEngine = details.engine
        services.didChangeProfile(profile)
    }

    /// 決められた時間だけ待つ。Wi-Fiが切れて戻ったときは、早めに切り上げる。
    private func wait(for plan: ReconnectPolicy.Plan) async {
        if !plan.isQuiet { nextRetryAt = .now.addingTimeInterval(plan.delay) }
        await withTaskGroup(of: Void.self) { group in
            group.addTask { try? await Task.sleep(for: .seconds(plan.delay)) }
            group.addTask { await LocalLink.waitForRecovery() }
            await group.next()
            group.cancelAll()
        }
    }

    /// 1回つなぎ、切れるまで受信し続ける。
    ///
    /// - Returns: 切れた理由と、ログインしていた秒数（ログインできなければ nil）。
    private func runOnce() async -> (failure: ConnectionFailure?, secondsOnline: TimeInterval?) {
        state = RobotState()
        tls = nil
        link = .connecting

        let connection: any RobotLink
        do {
            connection = try await services.makeLink(target)
        } catch let failure as ConnectionFailure {
            return (failure, nil)
        } catch {
            return (.other(error.localizedDescription), nil)
        }
        // 認証情報を読んでいる間に止められていたら、つながない。
        if Task.isCancelled { return (nil, nil) }
        self.connection = connection
        connectionCount += 1
        let number = connectionCount
        connection.start()

        var failure: ConnectionFailure?
        var loggedInAt: Date?
        for await event in connection.events {
            switch event {
            case .waitingForPermission:
                link = .waitingForPermission
            case .certificate:
                break
            case .secured(let details):
                tls = details
                link = .connecting
                remember(details)
            case .loggedIn:
                loggedInAt = .now
                link = .waitingForStatus
                records.connectionOpened()
            case .received(_, let payload):
                receive(payload)
            case .closed(let reason):
                failure = reason
            }
        }

        records.connectionClosed()
        if number == connectionCount {
            // 切断をまたいで指令を送り直すことはしない。結果は「不明」とする。
            latestCommand?.markInterrupted()
            self.connection = nil
        }
        return (failure, loggedInAt.map { Date.now.timeIntervalSince($0) })
    }

    private func receive(_ payload: Data) {
        let now = Date.now
        let updatedKeys = state.apply(payload)
        lastReceivedAt = now
        latestCommand?.observe(state, updatedKeys: updatedKeys, at: now)
        if link == .waitingForStatus, state.hasCoreStatus { link = .online }
        records.record(state, robotName: displayName, isDemo: profile.isDemo, at: now)
        services.didUpdate(self)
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
            case .failed(let failure) where !failure.isTemporary: return false
            default: break
            }
            guard (try? await Task.sleep(for: .milliseconds(200))) != nil else { return false }
        }
        return isOnline
    }
}
