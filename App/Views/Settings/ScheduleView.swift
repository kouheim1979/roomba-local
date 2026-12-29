import RoombaKit
import SwiftUI

/// 本体に保存されている週間予定の表示と編集。
struct ScheduleView: View {
    let session: RobotSession
    @State private var draft: CleanSchedule?
    @State private var result: RobotSession.ScheduleSaveResult?
    @State private var isSaving = false

    private var stored: CleanSchedule? { session.state.schedule }

    var body: some View {
        Form {
            if let draft {
                Section {
                    ForEach(draft.days.indices, id: \.self) { index in
                        DayRow(name: CleanSchedule.weekdayNames[index], day: binding(for: index))
                    }
                } footer: {
                    if session.state.isScheduleOnHold == true {
                        Text("本体は「予定を一時停止」の設定になっています。このままでは予定どおりに動きません。")
                            .foregroundStyle(.orange)
                    }
                }
                Section {
                    Button {
                        save(draft)
                    } label: {
                        HStack {
                            Text(isSaving ? "本体に保存しています…" : "本体に保存")
                            Spacer()
                            if isSaving { ProgressView() }
                        }
                    }
                    .disabled(isSaving || !session.isOnline || draft == stored)
                    .accessibilityIdentifier("saveSchedule")
                    if let result { resultText(result) }
                } footer: {
                    clockNote
                }
            } else {
                Section {
                    Text(session.isOnline ? "本体から予定が届くのを待っています。" : "ルンバに接続すると、本体の予定を表示します。")
                        .foregroundStyle(.secondary)
                } footer: {
                    Text("予定を報告しない機種では、この画面は使えません。")
                }
            }
        }
        .navigationTitle("掃除の予定")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: stored, initial: true) { old, new in
            // 編集中でなければ、本体の内容に合わせる。
            if draft == nil || draft == old { draft = new }
        }
    }

    private func binding(for index: Int) -> Binding<CleanSchedule.Day> {
        Binding(
            get: { draft?.days[index] ?? .init(isEnabled: false, hour: 0, minute: 0) },
            set: { draft?.days[index] = $0; result = nil }
        )
    }

    private func save(_ schedule: CleanSchedule) {
        isSaving = true
        result = nil
        Task {
            result = await session.save(schedule)
            isSaving = false
        }
    }

    @ViewBuilder
    private func resultText(_ result: RobotSession.ScheduleSaveResult) -> some View {
        switch result {
        case .saved:
            Label("本体に保存され、読み返した内容も一致しました", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .accessibilityIdentifier("scheduleSaved")
        case .unconfirmed:
            Label("送信しましたが、本体からの読み返しで確認できませんでした。つなぎ直して、予定を確かめてください", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        case .notSent:
            Label("送信できませんでした", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        case .notConnected:
            Label("ルンバに接続していません", systemImage: "wifi.slash")
                .foregroundStyle(.orange)
        }
    }

    private var clockNote: some View {
        var text = "予定は本体の時計で動きます。クラウドにつながらない状態が続くと、時計がずれるおそれがあります。最初の数回は、予定どおりに動くか確かめてください。"
        if let zone = session.state.timeZoneIdentifier {
            text += "\n本体の時間帯: \(zone)"
        } else if session.isOnline {
            text += "\n本体の時間帯は設定されていません。"
        }
        return Text(text)
    }
}

private struct DayRow: View {
    let name: String
    @Binding var day: CleanSchedule.Day

    private var time: Binding<Date> {
        Binding(
            get: {
                Calendar.current.date(
                    bySettingHour: day.hour, minute: day.minute, second: 0, of: .now
                ) ?? .now
            },
            set: {
                let parts = Calendar.current.dateComponents([.hour, .minute], from: $0)
                day.hour = parts.hour ?? day.hour
                day.minute = parts.minute ?? day.minute
            }
        )
    }

    var body: some View {
        HStack {
            Toggle("\(name)曜日", isOn: $day.isEnabled)
            if day.isEnabled {
                DatePicker("\(name)曜日の開始時刻", selection: time, displayedComponents: .hourAndMinute)
                    .labelsHidden()
            }
        }
    }
}
