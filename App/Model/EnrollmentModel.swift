import Foundation
import Observation
import RoombaKit

/// 本体を登録する手順の進行役。
///
/// 認証情報は、登録が終わってKeychainに保存するまでメモリの中だけに置く。
@MainActor
@Observable
final class EnrollmentModel {
    enum Step: Int, CaseIterable {
        case find, credentials, certificate, test
    }

    enum Method: String, CaseIterable, Identifiable {
        case homeButton = "本体から読み取る"
        case manual = "手で入力する"

        var id: String { rawValue }
    }

    struct Problem: Equatable {
        let title: String
        let advice: String
    }

    private(set) var step = Step.find
    private(set) var problem: Problem?
    private(set) var isWorking = false

    // 1. 探す
    private(set) var found: [DiscoveredRobot] = []
    private(set) var isScanning = false
    var manualHost = ""
    private(set) var host = ""
    private(set) var robot: DiscoveredRobot?

    // 2. 認証情報
    var method = Method.homeButton
    var manualBLID = ""
    var manualPassword = ""
    /// 本体とつながるか、どの暗号化の仕組みを使うかを、先に確かめている間だけ true。
    private(set) var isPreparing = false
    private var credentials: RobotCredentials?
    private var engine: TLSEngine?
    private var preparation: Task<Void, Never>?

    // 3. 証明書
    private(set) var certificate: CertificateSummary?
    var allowsExpiredCertificate = false

    // 4. 接続テスト
    private(set) var testState: RobotState?
    var displayName = ""

    private var scanTask: Task<Void, Never>?

    var canAcceptCertificate: Bool {
        switch certificate?.validity() {
        case .valid: true
        case .expired: allowsExpiredCertificate
        case .notYetValid, nil: false
        }
    }

    var hasPassedTest: Bool { testState?.batteryPercent != nil }

    // MARK: 1. 探す

    func startScan() {
        scanTask?.cancel()
        found = []
        problem = nil
        isScanning = true
        scanTask = Task {
            for await robot in LocalNetworkScanner.scan() {
                if !found.contains(where: { $0.id == robot.id }) { found.append(robot) }
            }
            guard !Task.isCancelled else { return }
            isScanning = false
            if found.isEmpty {
                problem = Problem(
                    title: "ルンバが見つかりませんでした",
                    advice: "ルンバを充電台に置き、iPhoneが同じWi-Fiにつながっているか確かめてください。「ローカルネットワーク」の許可を求められたら、許可してください。見つからないときは、下の欄にIPアドレスを入力できます。"
                )
            }
        }
    }

    func stopScan() {
        scanTask?.cancel()
        scanTask = nil
        isScanning = false
    }

    func choose(_ robot: DiscoveredRobot) {
        stopScan()
        self.robot = robot
        host = robot.address
        displayName = robot.name ?? "ルンバ"
        beginCredentials()
    }

    func chooseManualHost() async {
        let address = manualHost.trimmingCharacters(in: .whitespaces)
        guard AddressCheck.isPrivateIPv4(address) else {
            problem = Problem(
                title: "アドレスを確かめてください",
                advice: "自宅のネットワークのアドレス（192.168.…、10.…、172.16〜31.…）を入力してください。"
            )
            return
        }
        stopScan()
        await work {
            if let robot = await LocalNetworkScanner.query(host: address, duration: 4) {
                choose(robot)
            } else {
                // 自己紹介に答えない場合でも、証明書の名前からBLIDがわかる。
                robot = nil
                host = address
                displayName = "ルンバ"
                beginCredentials()
            }
        }
    }

    /// 認証情報の手順へ進む。
    ///
    /// HOMEボタンを押してから慌てなくて済むよう、つながるかどうかと、
    /// 使える暗号化の仕組みを、案内を読んでいる間に確かめておく。
    private func beginCredentials() {
        problem = nil
        step = .credentials
        engine = nil
        isPreparing = true
        preparation?.cancel()
        let endpoint = RobotEndpoint(host: host)
        preparation = Task {
            do {
                let inspection = try await RobotEnrollment.inspect(endpoint)
                engine = inspection.tls.engine
            } catch RobotEnrollment.Failure.connection(let failure) {
                problem = Problem(title: failure.title, advice: failure.advice)
            } catch {
                // 画面を閉じたときの取り消しなので、何も表示しない。
            }
            if !Task.isCancelled { isPreparing = false }
        }
    }

    private func stopPreparing() {
        preparation?.cancel()
        preparation = nil
        isPreparing = false
    }

    /// 画面を閉じるとき。通信の途中なら打ち切る。
    func close() {
        stopScan()
        stopPreparing()
    }

    // MARK: 2. 認証情報

    /// HOMEボタンを長押しした本体から、パスワードと証明書を受け取る。
    func readFromRobot() async {
        await work {
            await preparation?.value
            do {
                let result = try await RobotEnrollment.requestPassword(
                    from: RobotEndpoint(host: host), engine: engine
                )
                guard let blid = robot?.blid ?? Self.blid(in: result.certificate) else {
                    throw Problem(
                        title: "本体の識別番号がわかりませんでした",
                        advice: "「手で入力する」に切り替えて、BLIDを入力してください。"
                    )
                }
                try accept(RobotCredentials(blid: blid, password: result.password), tls: result.tls)
            } catch RobotEnrollment.Failure.notInPairingMode {
                throw Problem(
                    title: "本体が受け渡しの状態になっていません",
                    advice: "充電台の上で、HOMEボタン（家のマーク）を約2秒、音が鳴るまで押し続けてください。Wi-Fiランプが点滅している間に、もう一度「読み取る」を押してください。純正アプリは終了しておいてください。"
                )
            }
        }
    }

    /// 手で入力した認証情報を使う。証明書は本体から読み取る。
    func useManualCredentials() async {
        let blid = manualBLID.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let password = manualPassword.trimmingCharacters(in: .whitespacesAndNewlines)
        if let message = RobotCredentials.validationMessage(blid: blid, password: password) {
            problem = Problem(title: "入力を確かめてください", advice: message)
            return
        }
        await work {
            await preparation?.value
            let inspection = try await RobotEnrollment.inspect(RobotEndpoint(host: host), engine: engine)
            try accept(RobotCredentials(blid: blid, password: password), tls: inspection.tls)
        }
    }

    private func accept(_ credentials: RobotCredentials, tls: TLSDetails) throws {
        guard tls.certificate.belongs(to: credentials.blid) else {
            throw Problem(
                title: "証明書の名前と本体の番号が一致しません",
                advice: "このアドレスにいるのは、別の機器かもしれません。安全のため、登録を中止しました。BLIDとIPアドレスを確かめてください。"
            )
        }
        self.credentials = credentials
        certificate = tls.certificate
        engine = tls.engine
        allowsExpiredCertificate = false
        step = .certificate
    }

    private static func blid(in certificate: CertificateSummary) -> String? {
        guard let name = certificate.subject?.split(separator: "-").last, name.count >= 16,
              name.allSatisfy(\.isHexDigit)
        else { return nil }
        return String(name)
    }

    // MARK: 3. 証明書

    func acceptCertificate() async {
        guard canAcceptCertificate else { return }
        step = .test
        await runTest()
    }

    // MARK: 4. 接続テスト

    /// 登録する内容で実際につなぎ、電池残量を受け取れるかを確かめる。
    func runTest() async {
        testState = nil
        await work {
            guard let secret else { return }
            var refusals = 0
            while testState == nil {
                do {
                    testState = try await receiveStatus(with: secret)
                } catch ConnectionFailure.connectionRefused where refusals < 2 {
                    // 直前の接続を本体が片づけるまで、断られることがある。
                    refusals += 1
                    try await Task.sleep(for: .seconds(ReconnectPolicy.slotRelease))
                }
            }
            if let name = testState?.name, displayName == "ルンバ" { displayName = name }
        }
    }

    private func receiveStatus(with secret: RobotSecret) async throws -> RobotState {
        let connection = RobotConnection(
            endpoint: RobotEndpoint(host: host),
            credentials: secret.credentials,
            policy: secret.policy,
            engine: engine ?? .modern
        )
        let watchdog = Task {
            try await Task.sleep(for: .seconds(45))
            await connection.disconnect()
        }
        defer { watchdog.cancel() }

        var state = RobotState()
        connection.start()
        for await event in connection.events {
            switch event {
            case .received(_, let payload):
                state.apply(payload)
                // 名前と型番は少し遅れて届くため、そろうまで待つ。
                if state.hasCoreStatus, state.sku != nil { await connection.disconnect() }
            case .closed(let failure?):
                // 必要なデータを受け取ったあとの切断なら、問題にしない。
                if !state.hasCoreStatus { throw failure }
            default:
                break
            }
        }
        guard state.hasCoreStatus else {
            throw Problem(
                title: "電池残量が届きませんでした",
                advice: "ルンバを充電台に置いたまま1分ほど待ち、もう一度試してください。続くようなら、CLEANボタンを約10秒押して本体を再起動してください。"
            )
        }
        return state
    }

    private var secret: RobotSecret? {
        guard let credentials, let certificate else { return nil }
        return RobotSecret(
            credentials: credentials,
            certificate: certificate,
            allowsExpiredCertificate: allowsExpiredCertificate
        )
    }

    /// 登録を確定する。同じ本体がすでにあれば、置き換える。
    ///
    /// - Returns: 保存できたか。
    func finish(in app: AppModel) async -> Bool {
        guard let secret else { return false }
        let name = displayName.trimmingCharacters(in: .whitespaces)
        do {
            if var existing = await Self.existingProfile(for: secret.credentials.blid, in: app) {
                try await app.replaceSecret(secret, for: existing.id)
                existing.displayName = name.isEmpty ? existing.displayName : name
                existing.host = host
                existing.tlsEngine = engine
                existing.sku = testState?.sku ?? existing.sku
                existing.firmware = testState?.firmware ?? existing.firmware
                await app.update(existing)
                await app.select(existing)
            } else {
                let profile = RobotProfile(
                    displayName: name.isEmpty ? "ルンバ" : name,
                    host: host,
                    tlsEngine: engine,
                    sku: testState?.sku ?? robot?.sku,
                    firmware: testState?.firmware ?? robot?.firmware
                )
                try await app.add(profile, secret: secret)
            }
            return true
        } catch {
            problem = Problem(title: "保存できませんでした", advice: error.localizedDescription)
            return false
        }
    }

    private static func existingProfile(for blid: String, in app: AppModel) async -> RobotProfile? {
        for profile in app.profiles {
            let stored = try? await KeychainStore.load(for: profile.id)
            if stored?.credentials.blid.caseInsensitiveCompare(blid) == .orderedSame { return profile }
        }
        return nil
    }

    // MARK: 共通

    func goBack() {
        problem = nil
        switch step {
        case .find: break
        case .credentials:
            stopPreparing()
            step = .find
        case .certificate: step = .credentials
        case .test: step = .certificate
        }
    }

    /// 通信中の表示と、失敗したときの説明をまとめて扱う。
    private func work(_ operation: () async throws -> Void) async {
        guard !isWorking else { return }
        isWorking = true
        problem = nil
        defer { isWorking = false }
        do {
            try await operation()
        } catch let problem as Problem {
            self.problem = problem
        } catch let failure as ConnectionFailure {
            problem = Problem(title: failure.title, advice: failure.advice)
        } catch RobotEnrollment.Failure.connection(let failure) {
            problem = Problem(title: failure.title, advice: failure.advice)
        } catch is CancellationError {
            // 画面を閉じただけなので、何も表示しない。
        } catch {
            problem = Problem(title: "うまくいきませんでした", advice: error.localizedDescription)
        }
    }
}

extension EnrollmentModel.Problem: Error {}
