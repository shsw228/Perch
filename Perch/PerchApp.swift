import PerchKit
import ExtensionFoundation
import ServiceManagement
import SwiftUI

@main
struct PerchApp: App {
    @State private var state = AppState()

    var body: some Scene {
        Window("Perch", id: AppState.mainWindowID) {
            ContentView(state: state)
        }
        .defaultLaunchBehavior(.suppressed)

        MenuBarExtra("Perch", systemImage: "puzzlepiece.extension") {
            MenuContent(state: state)
        }
    }
}

@MainActor
@Observable
final class AppState {
    static let mainWindowID = "main"

    let store = ToolStore()
    let summaries = ToolSummaries()
    let installer: ToolInstaller
    var selection: AppExtensionIdentity?
    var showsBrowser = false
    var showsImporter = false

    init() {
        installer = ToolInstaller { [summaries] in summaries.disconnectAll() }
        Task { await store.start() }
        Task {
            while !Task.isCancelled {
                await summaries.refresh(store.tools)
                try? await Task.sleep(for: .seconds(5))
            }
        }
        Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                await installer.updateAll()
                try? await Task.sleep(for: .seconds(3600))
            }
        }
    }
}

struct MenuContent: View {
    let state: AppState
    @Environment(\.openWindow) private var openWindow
    @State private var launchesAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        if state.store.tools.isEmpty {
            Text("ツールがありません")
        }
        ForEach(state.store.tools, id: \.self) { tool in
            let summary = state.summaries.summaries[tool]
            Menu {
                if let summary {
                    if let detail = summary.detail {
                        Text(detail)
                    }
                    ForEach(summary.actions) { action in
                        Button(action.title) {
                            Task { await state.summaries.perform(action, on: tool) }
                        }
                    }
                    Divider()
                }
                Button("設定を開く…") {
                    state.selection = tool
                    showWindow()
                }
            } label: {
                Label(
                    summary.map { "\(tool.localizedName)：\($0.text)" } ?? tool.localizedName,
                    systemImage: summary?.symbol ?? "puzzlepiece"
                )
            }
        }
        if let message = state.summaries.errorMessage {
            Text(message)
        }
        Divider()
        Button("ツールを管理…") {
            state.showsBrowser = true
            showWindow()
        }
        Toggle("ログイン時に起動", isOn: Binding(
            get: { launchesAtLogin },
            set: { setLaunchesAtLogin($0) }
        ))
        Divider()
        Button("Perch を終了") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    private func showWindow() {
        openWindow(id: AppState.mainWindowID)
        // Dock に出ないアプリなので、前面に出すには明示的に活性化する。
        NSApp.activate()
    }

    private func setLaunchesAtLogin(_ enabled: Bool) {
        try? enabled ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
        launchesAtLogin = SMAppService.mainApp.status == .enabled
    }
}
