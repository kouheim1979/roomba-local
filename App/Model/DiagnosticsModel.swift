import Foundation
import Observation
import RoombaKit

/// 通信診断の進行役。
@MainActor
@Observable
final class DiagnosticsModel {
    private(set) var results: [DiagnosticCheck: DiagnosticResult] = [:]
    private(set) var isRunning = false
    private(set) var finishedAt: Date?
    private(set) var message: String?

    var hasResults: Bool { !results.isEmpty }

    func run(in app: AppModel) async {
        guard !isRunning else { return }
        message = nil
        guard let session = app.session, !session.profile.isDemo else {
            message = reasonForNotRunning(in: app)
            return
        }
        isRunning = true
        defer { isRunning = false }

        let secret: RobotSecret
        do {
            guard let stored = try await KeychainStore.load(for: session.profile.id) else {
                message = "認証情報が見つかりません。「設定」から登録し直してください。"
                return
            }
            secret = stored
        } catch {
            message = error.localizedDescription
            return
        }

        results = [:]
        finishedAt = nil
        let lastCommand = session.latestCommand
        // 本体の接続枠は1つなので、診断の間は通常の接続を止める。
        await app.pauseConnection()
        try? await Task.sleep(for: .seconds(1))

        let runner = DiagnosticsRunner(target: .init(
            endpoint: session.profile.endpoint,
            credentials: secret.credentials,
            fingerprint: secret.certificate.fingerprint,
            allowsExpiredCertificate: secret.allowsExpiredCertificate,
            engine: session.profile.tlsEngine ?? .modern,
            lastCommand: lastCommand
        ))
        for await result in runner.run() { results[result.check] = result }

        finishedAt = .now
        app.resumeConnection()
    }

    private func reasonForNotRunning(in app: AppModel) -> String {
        app.isDemo
            ? "デモ中は実機と通信しないため、診断できません。デモを終了してください。"
            : "ルンバが登録されていません。「設定」から登録してください。"
    }

    /// 共有用の文章。BLID・パスワード・アドレス・Wi-Fi名は含めない。
    func report(for profile: RobotProfile) -> String {
        var lines = [
            "Roomba Local 通信診断",
            "日時: \((finishedAt ?? .now).formatted(date: .numeric, time: .standard))",
            "機種: \(profile.sku ?? "不明") / \(profile.firmware ?? "不明")",
            "アドレス: \(Masking.address(profile.host))",
            ""
        ]
        for check in DiagnosticCheck.allCases {
            guard let result = results[check] else { continue }
            let mark = switch result.status {
            case .passed: "○"
            case .warning: "△"
            case .failed: "×"
            case .notChecked: "－"
            }
            lines.append("\(mark) \(check.title)：\(result.summary)")
            if let detail = result.detail { lines.append("　　\(detail)") }
        }
        return lines.joined(separator: "\n")
    }
}
