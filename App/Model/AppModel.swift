import Foundation
import Observation
import RoombaKit
import WidgetKit

/// アプリ全体の状態。画面・ショートカット・バックグラウンド処理で共有する。
///
/// 本体の接続枠は1つだけなので、`session` も同時に1つしか持ちません。
@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    enum Tab: Hashable {
        case home, history, statistics, diagnostics, settings
    }

    /// ウィジェットなどから求められ、画面で確認してから行う操作。
    enum PendingAction: Identifiable {
        case start, dock

        var id: Self { self }
        var title: String {
            switch self {
            case .start: "掃除を始めますか？"
            case .dock: "ホームへ帰還しますか？"
            }
        }
        var confirmTitle: String {
            switch self {
            case .start: "掃除を始める"
            case .dock: "帰還する"
            }
        }
    }

    let settings: AppSettings
    private(set) var profiles: [RobotProfile]
    private(set) var session: RobotSession?
    var selectedTab: Tab = .home
    var pendingAction: PendingAction?
    /// 登録画面を開くか。
    var isEnrolling = false

    private let notifier: BinNotifier
    private let snapshotStore: SnapshotStore?
    private var publishedSnapshot: StatusSnapshot?
    private var isInForeground = false
    /// 診断中など、一時的に通常の接続を止めている理由の数。
    private var pauseCount = 0

    private init() {
        settings = AppSettings()
        notifier = BinNotifier()
        snapshotStore = SnapshotStore()
        profiles = Storage.load([RobotProfile].self, from: Storage.profilesFile) ?? []
        if CommandLine.arguments.contains("-demo") {
            openSession(for: .demo)
        } else if let profile = profiles.first(where: { $0.id == settings.selectedRobotID }) ?? profiles.first {
            openSession(for: profile)
        }
    }

    var isDemo: Bool { session?.profile.isDemo ?? false }

    /// ウィジェットと情報を共有できるか。署名の方法によっては使えない。
    var canShareWithWidget: Bool { snapshotStore != nil }

    // MARK: 本体の切り替え

    private func openSession(for profile: RobotProfile) {
        let records = RobotRecords(robotID: profile.id, isPersistent: !profile.isDemo)
        if profile.isDemo {
            records.loadSamples(missions: DemoSamples.missions(), battery: DemoSamples.battery())
        }
        session = RobotSession(profile: profile, records: records, services: .init(
            makeLink: { try await Self.makeLink(for: $0) },
            locate: { await Self.locate($0) },
            didUpdate: { [weak self] in self?.sessionDidUpdate($0) },
            didChangeProfile: { [weak self] in self?.store($0) }
        ))
    }

    private static func makeLink(for profile: RobotProfile) async throws -> any RobotLink {
        if profile.isDemo { return DemoLink() }
        guard let secret = try await KeychainStore.load(for: profile.id) else {
            throw ConnectionFailure.other("認証情報が見つかりません。登録し直してください")
        }
        return RobotConnection(
            endpoint: profile.endpoint,
            credentials: secret.credentials,
            policy: secret.policy,
            engine: profile.tlsEngine ?? .modern
        )
    }

    private static func locate(_ profile: RobotProfile) async -> String? {
        guard !profile.isDemo, let secret = try? await KeychainStore.load(for: profile.id) else { return nil }
        return await LocalNetworkScanner.locate(blid: secret.credentials.blid)?.address
    }

    /// 接続中にわかった変更を保存する。接続はそのまま続ける。
    private func store(_ profile: RobotProfile) {
        guard let index = profiles.firstIndex(where: { $0.id == profile.id }) else { return }
        profiles[index] = profile
        saveProfiles()
    }

    func select(_ profile: RobotProfile) async {
        guard profile.id != session?.profile.id else { return }
        await session?.deactivate()
        if !profile.isDemo { settings.selectedRobotID = profile.id }
        openSession(for: profile)
        activateIfPossible()
    }

    func startDemo() async {
        await select(.demo)
        selectedTab = .home
    }

    func endDemo() async {
        guard isDemo else { return }
        await session?.deactivate()
        session = nil
        if let profile = profiles.first(where: { $0.id == settings.selectedRobotID }) ?? profiles.first {
            openSession(for: profile)
            activateIfPossible()
        }
    }

    // MARK: 登録の追加・変更・削除

    func add(_ profile: RobotProfile, secret: RobotSecret) async throws {
        try await KeychainStore.save(secret, for: profile.id)
        profiles.append(profile)
        saveProfiles()
        await select(profile)
    }

    func update(_ profile: RobotProfile) async {
        guard let index = profiles.firstIndex(where: { $0.id == profile.id }) else { return }
        let hostChanged = profiles[index].host != profile.host
        profiles[index] = profile
        saveProfiles()
        guard session?.profile.id == profile.id else { return }
        session?.update(profile: profile)
        if hostChanged, canConnect { await session?.reconnect() }
    }

    func replaceSecret(_ secret: RobotSecret, for id: UUID) async throws {
        try await KeychainStore.save(secret, for: id)
        if session?.profile.id == id, canConnect { await session?.reconnect() }
    }

    func remove(_ profile: RobotProfile) async throws {
        try await KeychainStore.delete(for: profile.id)
        if session?.profile.id == profile.id {
            await session?.deactivate()
            session = nil
            snapshotStore?.clear()
            publishedSnapshot = nil
            WidgetCenter.shared.reloadTimelines(ofKind: SnapshotStore.widgetKind)
        }
        profiles.removeAll { $0.id == profile.id }
        Storage.remove(Storage.archiveFile(for: profile.id))
        saveProfiles()
        if session == nil, let next = profiles.first {
            settings.selectedRobotID = next.id
            openSession(for: next)
            activateIfPossible()
        }
    }

    private func saveProfiles() {
        Storage.save(profiles, to: Storage.profilesFile)
    }

    // MARK: アプリの表示・非表示

    private var canConnect: Bool { isInForeground && pauseCount == 0 }

    private func activateIfPossible() {
        if canConnect { session?.activate() }
    }

    func enterForeground() {
        isInForeground = true
        activateIfPossible()
    }

    /// 本体の接続枠を空けてから裏へ回る。
    func enterBackground() async {
        isInForeground = false
        await session?.deactivate()
    }

    /// 診断や登録の間、通常の接続を止める。終わったら必ず `resumeConnection` を呼ぶ。
    func pauseConnection() async {
        pauseCount += 1
        await session?.deactivate()
    }

    func resumeConnection() {
        pauseCount = max(0, pauseCount - 1)
        activateIfPossible()
    }

    // MARK: 受信のたびに行うこと

    private func sessionDidUpdate(_ session: RobotSession) {
        guard session.state.hasCoreStatus else { return }
        if !session.profile.isDemo {
            notifier.update(
                robotID: session.profile.id,
                robotName: session.displayName,
                isBinFull: session.state.isBinFull,
                isEnabled: settings.notifiesBinFull
            )
        }
        publishSnapshot(of: session)
    }

    /// ウィジェット用に要約を渡す。中身が変わったときか、15分たったときだけ更新する。
    private func publishSnapshot(of session: RobotSession) {
        guard let snapshotStore, let snapshot = session.records.archive.snapshot else { return }
        if var previous = publishedSnapshot,
           snapshot.receivedAt.timeIntervalSince(previous.receivedAt) < 15 * 60 {
            previous.receivedAt = snapshot.receivedAt
            if previous == snapshot { return }
        }
        publishedSnapshot = snapshot
        snapshotStore.save(snapshot)
        WidgetCenter.shared.reloadTimelines(ofKind: SnapshotStore.widgetKind)
    }

    // MARK: ショートカットとバックグラウンド

    enum RemoteFailure: LocalizedError {
        case noRobot
        case offline(String)
        case notPossible(String)

        var errorDescription: String? {
            switch self {
            case .noRobot: "ルンバが登録されていません。アプリを開いて登録してください。"
            case .offline(let reason): "ルンバに接続できませんでした。\(reason)"
            case .notPossible(let reason): reason
            }
        }
    }

    /// 接続して操作し、結果の文を返す。画面を開いていなければ、終わったら切断する。
    func performRemotely(_ operation: @MainActor (RobotSession) async throws -> String) async throws -> String {
        guard let session, !session.profile.isDemo else { throw RemoteFailure.noRobot }
        let isReady = await session.waitUntilOnline(timeout: 22)
        let result: Result<String, any Error>
        if isReady {
            do {
                result = .success(try await operation(session))
            } catch {
                result = .failure(error)
            }
        } else {
            result = .failure(RemoteFailure.offline(session.failure?.title ?? "時間内に状態が届きませんでした。"))
        }
        if !isInForeground { await session.deactivate() }
        return try result.get()
    }

    /// iOSが許したときに呼ばれる、裏での状態確認。
    func refreshInBackground() async {
        guard settings.checksInBackground, !isInForeground else { return }
        _ = try? await performRemotely { session in
            // ゴミ箱の状態と累積値が届くまで、もう少しだけ待つ。
            try await Task.sleep(for: .seconds(4))
            return session.state.activity.title
        }
    }

    func handle(_ url: URL) {
        guard url.scheme == "roombalocal" else { return }
        selectedTab = .home
        switch url.host() {
        case "start": pendingAction = .start
        case "dock": pendingAction = .dock
        default: break
        }
    }

    func perform(_ action: PendingAction) async {
        guard let session, await session.waitUntilOnline(timeout: 40) else { return }
        switch action {
        case .start: await session.performPrimary()
        case .dock: await session.returnHome()
        }
    }
}
