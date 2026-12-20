import SwiftUI
import UIKit
import PhonoSyncCore

/// 根视图：首页 + 设置页（弹窗）。iPhone SE2 是 375pt 宽的 4.7 寸屏，所有内容都放在可滚动容器里。
struct RootView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.scenePhase) private var scenePhase
    @State private var showSettings = false

    var body: some View {
        NavigationStack {
            SyncHomeView(showSettings: $showSettings)
                .navigationTitle("相册同步")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button {
                            showSettings = true
                        } label: {
                            Image(systemName: "gearshape")
                        }
                        .accessibilityLabel("设置")
                    }
                }
                .sheet(isPresented: $showSettings) {
                    SettingsView()
                        .environmentObject(state)
                        .environmentObject(state.settings)
                }
        }
        .task {
            await state.onAppear()
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                Task { await state.checkForUpdate() }
            }
        }
        .alert(item: $state.updatePrompt) { prompt in
            Alert(
                title: Text(prompt.title),
                message: Text(prompt.message),
                primaryButton: .default(Text("去更新")) {
                    UIApplication.shared.open(prompt.downloadPage)
                },
                secondaryButton: .cancel(Text("稍后"))
            )
        }
    }
}
