import RoombaKit
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var settings = app.settings
        NavigationStack {
            Form {
                robots
                if let session = app.session {
                    Section {
                        NavigationLink {
                            ScheduleView(session: session)
                        } label: {
                            Label("掃除の予定", systemImage: "calendar")
                        }
                        .accessibilityIdentifier("scheduleLink")
                    } footer: {
                        Text("予定はルンバ本体に保存します。iPhoneの電源が切れていても、本体の時計で動きます。")
                    }
                }
                notifications
                Section("表示") {
                    Picker("外観", selection: $settings.appearance) {
                        ForEach(AppSettings.Appearance.allCases) { Text($0.title).tag($0) }
                    }
                }
                Section {
                    if app.isDemo {
                        Button("デモを終了する") { Task { await app.endDemo() } }
                    } else {
                        Button("デモで画面を試す") { Task { await app.startDemo() } }
                    }
                } footer: {
                    Text("架空の本体と模擬データで画面を試せます。実機とは通信しません。")
                }
                Section("このアプリについて") {
                    NavigationLink("使い方とプライバシー") { AboutView() }
                    NavigationLink("参考にした公開プロジェクト") { AcknowledgementsView() }
                    LabeledContent("バージョン", value: Bundle.main.versionText)
                }
            }
            .navigationTitle("設定")
        }
    }

    private var robots: some View {
        Section {
            ForEach(app.profiles) { profile in
                NavigationLink {
                    RobotDetailView(profile: profile)
                } label: {
                    HStack {
                        Label(profile.displayName, systemImage: "circle.circle")
                        Spacer()
                        if profile.id == app.session?.profile.id {
                            Text("使用中").foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Button {
                app.isEnrolling = true
            } label: {
                Label("ルンバを登録する", systemImage: "plus")
            }
            .accessibilityIdentifier("addRobot")
        } header: {
            Text("ルンバ")
        }
    }

    private var notifications: some View {
        Section {
            Toggle("ゴミ箱がいっぱいになったら知らせる", isOn: Binding(
                get: { app.settings.notifiesBinFull },
                set: { isOn in
                    app.settings.notifiesBinFull = isOn
                    guard isOn else { return }
                    Task {
                        // 通知が許可されなければ、オンのままにしない。
                        if await !BinNotifier.requestPermission() {
                            app.settings.notifiesBinFull = false
                        }
                    }
                }
            ))
            Toggle("アプリを閉じている間も確かめる", isOn: Binding(
                get: { app.settings.checksInBackground },
                set: { app.settings.checksInBackground = $0 }
            ))
        } header: {
            Text("通知")
        } footer: {
            Text("閉じている間の確認は、iOSが許したときだけ動きます（1日に数回以下のことも、まったく動かないこともあります）。確実に知るには、アプリを開いてください。")
        }
    }
}

extension Bundle {
    var versionText: String {
        let version = object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "\(version)（\(build)）"
    }
}
