import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var app = app
        TabView(selection: $app.selectedTab) {
            Tab("ホーム", systemImage: "house", value: AppModel.Tab.home) {
                HomeView()
            }
            Tab("清掃履歴", systemImage: "clock.arrow.circlepath", value: AppModel.Tab.history) {
                HistoryView()
            }
            Tab("統計", systemImage: "chart.bar", value: AppModel.Tab.statistics) {
                StatisticsView()
            }
            Tab("通信診断", systemImage: "stethoscope", value: AppModel.Tab.diagnostics) {
                DiagnosticsView()
            }
            Tab("設定", systemImage: "gearshape", value: AppModel.Tab.settings) {
                SettingsView()
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if app.isDemo { DemoBanner() }
        }
        .sheet(isPresented: $app.isEnrolling) {
            EnrollmentView()
        }
        .confirmationDialog(
            app.pendingAction?.title ?? "",
            isPresented: Binding(
                get: { app.pendingAction != nil },
                set: { if !$0 { app.pendingAction = nil } }
            ),
            titleVisibility: .visible,
            presenting: app.pendingAction
        ) { action in
            Button(action.confirmTitle) {
                Task { await app.perform(action) }
            }
            Button("キャンセル", role: .cancel) {}
        }
    }
}

/// 模擬データを実機のものと取り違えないための、消せない表示。
private struct DemoBanner: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        HStack {
            Label("デモ（模擬データ）", systemImage: "theatermasks.fill")
                .font(.subheadline.weight(.semibold))
            Spacer()
            Button("終了") {
                Task { await app.endDemo() }
            }
            .font(.subheadline.weight(.semibold))
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .controlSize(.small)
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .foregroundStyle(.white)
        .tint(.white)
        .background(Color(.demoBanner))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("demoBanner")
    }
}
