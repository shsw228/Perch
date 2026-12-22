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
        .defaultLaunchBehavior(AppState.opensWindowAtLaunch ? .presented : .suppressed)

        MenuBarExtra("Perch", systemImage: "puzzlepiece.extension") {
            MenuContent(state: state)
        }

        Settings {
            PerchSettingsView(state: state)
        }
    }
}

@MainActor
@Observable
final class AppState {
    static let mainWindowID = "main"
    /// 自分で起動し直したときは、ウィンドウを開いた状態で戻る。
    static let opensWindowAtLaunch = CommandLine.arguments.contains(relaunchArgument)
    private static let relaunchArgument = "--open-window"

    let store = ToolStore()
    let summaries = ToolSummaries()
    let installer: ToolInstaller
    var selection: SidebarItem? = .dashboard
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
                    // 別の操作で入れたものは、その操作の区切りで起動し直すので、ここでは自分で更新したときだけにする。
                    if await !installer.checkForUpdates().updated.isEmpty {
                        relaunchIfNeeded()
                    }
                }
            }
        }
    }
}

extension AppState {
    /// 取り込んだツールの拡張。拡張のバンドル ID はアプリのバンドル ID で始まる。
    func identity(of tool: InstalledTool) -> AppExtensionIdentity? {
        guard let appID = Bundle(url: ToolInstaller.appURL(of: tool))?.bundleIdentifier else { return nil }
        return store.tools.first { $0.bundleIdentifier.hasPrefix(appID + ".") }
    }

    func installedTool(for identity: AppExtensionIdentity) -> InstalledTool? {
        installer.installed.first { self.identity(of: $0) == identity }
    }

    func isVisible(_ tool: InstalledTool) -> Bool {
        identity(of: tool) != nil
    }

    /// 取り込んだのに一覧に出ていないツール。起動し直しても出なければ、本人が無効にしている。
    var toolsToEnable: [InstalledTool] {
        installer.installed.filter { !isVisible($0) }
    }

    /// ツールを入れたあと、ひと区切りついたところで呼ぶ。新しいプロセスなら入れ替えた拡張にもつながるので、終わるのを待って開き直す。
    func relaunchIfNeeded() {
        guard installer.needsRelaunch else { return }
        let process = Process()
        process.executableURL = URL(filePath: "/bin/sh")
        process.arguments = [
            "-c", "while kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do sleep 0.2; done; open \"$0\" --args \(Self.relaunchArgument)",
            Bundle.main.bundlePath,
        ]
        guard (try? process.run()) != nil else { return }
        NSApp.terminate(nil)
    }
}

enum SidebarItem: Hashable {
    case dashboard
    case tool(AppExtensionIdentity)
}

struct MenuContent: View {
    let state: AppState
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @State private var launchesAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        if state.store.tools.isEmpty {
            Text("アプリケーションがありません")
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
                    state.selection = .tool(tool)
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
        UpdatesSection(state: state)
        Divider()
        Button("ダッシュボード…") {
            state.selection = .dashboard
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
    let state: AppState

    private var installer: ToolInstaller { state.installer }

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
                    Task {
                        await installer.update(update)
                        state.relaunchIfNeeded()
                    }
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
    let state: AppState
    @AppStorage(UpdateCheckInterval.key) private var interval = UpdateCheckInterval.day.rawValue
    @State private var checking = false
    @State private var result: UpdateCheckResult?

    private var installer: ToolInstaller { state.installer }

    var body: some View {
        Form {
            Section {
                Picker("更新を確認する間隔", selection: $interval) {
                    ForEach(UpdateCheckInterval.allCases) { Text($0.label).tag($0.rawValue) }
                }
                LabeledContent("前回の確認") {
                    if checking {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(installer.lastChecked.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "まだ確認していません")
                    }
                }
                Button("今すぐ確認") {
                    checking = true
                    Task {
                        result = await installer.checkForUpdates()
                        checking = false
                    }
                }
                .disabled(checking || installer.runningURL != nil)
            } header: {
                Text("ツールの更新")
            } footer: {
                Text("自動更新がオンのツールは確認したときに取り込み直します。オフのツールは、メニューに「アップデートがあります」と出します。")
            }
        }
        .formStyle(.grouped)
        .alert(
            result.map(Self.title) ?? "",
            isPresented: Binding(get: { result != nil }, set: { if !$0 { result = nil } }),
            presenting: result
        ) { _ in
            // 更新したツールにつなぐには起動し直すので、結果を読んでもらってからにする。
            Button("OK") { state.relaunchIfNeeded() }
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
