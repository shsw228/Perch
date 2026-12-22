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

        Settings {
            PerchSettingsView(installer: state.installer)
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
    var tab = MainTab.dashboard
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
        // 間隔は設定で変わるので、1 分ごとに前回の確認からの経過を見る。
        Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                let interval = UpdateCheckInterval.current
                guard interval != .never else { continue }
                if installer.lastChecked.map({ Date().timeIntervalSince($0) >= Double(interval.rawValue) }) ?? true {
                    await installer.checkForUpdates()
                }
            }
        }
    }
}

enum MainTab: Hashable {
    case dashboard, applications
}

extension AppState {
    func openSettings(of tool: AppExtensionIdentity) {
        selection = tool
        tab = .applications
    }
}

struct MenuContent: View {
    let state: AppState
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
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
                    state.openSettings(of: tool)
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
        UpdatesSection(installer: state.installer)
        Divider()
        Button("ダッシュボード…") {
            state.tab = .dashboard
            showWindow()
        }
        Button("ツールを管理…") {
            state.tab = .applications
            state.showsBrowser = true
            showWindow()
        }
        Button("Perch の設定…") {
            openSettings()
            NSApp.activate()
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

private struct UpdatesSection: View {
    let installer: ToolInstaller

    var body: some View {
        if !installer.updates.isEmpty || installer.runningURL != nil {
            Divider()
            if installer.runningURL != nil {
                Text("ツールを更新しています…")
            } else {
                Text("アップデートがあります")
            }
            ForEach(installer.updates) { update in
                Button("\(update.tool.name) を更新（\(update.change)）") {
                    Task { await installer.update(update) }
                }
                .disabled(installer.runningURL != nil)
            }
        }
        if let message = installer.message, message.isError {
            Text(message.text)
        }
    }
}

struct PerchSettingsView: View {
    let installer: ToolInstaller
    @AppStorage(UpdateCheckInterval.key) private var interval = UpdateCheckInterval.day.rawValue
    @State private var checking = false
    @State private var result: UpdateCheckResult?

    var body: some View {
        Form {
            Section("ツールの更新") {
                Picker("更新を確認する間隔", selection: $interval) {
                    ForEach(UpdateCheckInterval.allCases) { Text($0.label).tag($0.rawValue) }
                }
                LabeledContent("前回の確認") {
                    Text(installer.lastChecked.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "まだ確認していません")
                }
                HStack {
                    Button("今すぐ確認") {
                        checking = true
                        Task {
                            result = await installer.checkForUpdates()
                            checking = false
                        }
                    }
                    .disabled(checking || installer.runningURL != nil)
                    if checking {
                        ProgressView().controlSize(.small)
                    }
                }
                Text("自動更新がオンのツールは確認したときに取り込み直します。オフのツールは、メニューに「アップデートがあります」と出します。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .alert(
            result.map(Self.title) ?? "",
            isPresented: Binding(get: { result != nil }, set: { if !$0 { result = nil } }),
            presenting: result
        ) { _ in
            Button("OK") {}
        } message: { result in
            Text(Self.message(result))
        }
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
    }

    private static func title(_ result: UpdateCheckResult) -> String {
        if !result.failed.isEmpty { return "確認できないものがありました" }
        if result.available.isEmpty && result.updated.isEmpty { return "すべて最新です" }
        return "アップデートがあります"
    }

    private static func message(_ result: UpdateCheckResult) -> String {
        var lines: [String] = []
        if !result.updated.isEmpty {
            lines.append("更新しました:")
            lines += result.updated.map { "・\($0)" }
        }
        if !result.available.isEmpty {
            lines.append("メニューから更新できます:")
            lines += result.available.map { "・\($0.tool.name)（\($0.change)）" }
        }
        if !result.failed.isEmpty {
            lines.append("確認できませんでした:")
            lines += result.failed.map { "・\($0)" }
        }
        return lines.joined(separator: "\n")
    }
}
