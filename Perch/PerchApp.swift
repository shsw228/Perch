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
    static let opensWindowAtLaunch = CommandLine.arguments.contains("--open-window")
    /// 起動し直したときに選んでおくツール（拡張のバンドル ID）。値を別の引数にすると、開くファイルと受け取られてウィンドウが出ない。
    private static let selectedAtLaunch = CommandLine.arguments
        .first { $0.hasPrefix("--select=") }
        .map { String($0.dropFirst("--select=".count)) }


    let store = ToolStore()
    let summaries = ToolSummaries()
    let installer: ToolInstaller
    var selection: SidebarItem? = .dashboard
    var settingsTab = SettingsTab.general
    var showsImporter = false
    @ObservationIgnored private var updateCheck: Task<Void, Never>?
    @ObservationIgnored private var pendingSelection = AppState.selectedAtLaunch

    init() {
        installer = ToolInstaller { [summaries] in summaries.disconnectAll() }
        // 用意しておいた版への入れ替えは、拡張を見張り始める前に済ませる（見張り始めたあとに入れ替えると画面を出せない）。
        Task { [store, installer] in
            await installer.applyStaged()
            await store.start()
        }
        // ツールが増減したらすぐ読む。そのあとは、ツールが知らせてきたときに読む（ToolSummaries）。
        Task { [weak self, store, summaries] in
            for await tools in Observations({ store.tools }) {
                self?.selectPending(in: tools)
                await summaries.refresh(tools)
            }
        }
        // ツールを入れ替えたら（拡張は止めてある）、つなぎ直して読む。
        Task { [store, summaries, installer] in
            for await _ in Observations({ installer.installed }) {
                await summaries.refresh(store.tools)
            }
        }
        // 確認の間隔を変えたら、次の確認の予定を立て直す。
        Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: UserDefaults.didChangeNotification) {
                self?.scheduleUpdateCheck()
            }
        }
        scheduleUpdateCheck()
    }

    private func selectPending(in tools: [AppExtensionIdentity]) {
        guard let id = pendingSelection, let tool = tools.first(where: { $0.bundleIdentifier == id }) else { return }
        selection = .tool(tool)
        pendingSelection = nil
    }

    /// 前回の確認から間隔が経つ時刻まで眠り、来たら 1 回だけ確認する。
    func scheduleUpdateCheck() {
        updateCheck?.cancel()
        let interval = UpdateCheckInterval.current
        guard interval != .never else { return }
        let due = (installer.lastChecked ?? .distantPast).addingTimeInterval(Double(interval.rawValue))
        updateCheck = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, due.timeIntervalSinceNow)))
            guard !Task.isCancelled, let self else { return }
            await installer.checkForUpdates()
            scheduleUpdateCheck()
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

    /// 用意した版を入れ替えたり、新しく入れたツールを使えるようにしたりするために、ユーザーが頼んだときに起動し直す。今の画面に戻す。
    func relaunchToApply() {
        if case .tool(let tool) = selection {
            relaunch(selecting: tool)
        } else {
            relaunch()
        }
    }

    func relaunch(selecting tool: AppExtensionIdentity? = nil) {
        var arguments = ["--open-window"]
        if let tool { arguments.append("--select=\(tool.bundleIdentifier)") }
        let process = Process()
        process.executableURL = URL(filePath: "/bin/sh")
        process.arguments = [
            "-c", "while kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do sleep 0.2; done; open \"$0\" --args \"$@\"",
            Bundle.main.bundlePath,
        ] + arguments
        guard (try? process.run()) != nil else { return }
        // シートが開いたままだと終了できないので、先に閉じる。
        showsImporter = false
        for window in NSApp.windows {
            if let sheet = window.attachedSheet { window.endSheet(sheet) }
        }
        NSApp.terminate(nil)
    }
}

enum SettingsTab: Hashable {
    case general, tools
}

enum SidebarItem: Hashable {
    case dashboard
    case tool(AppExtensionIdentity)
    /// git から取り込んだが、有効になっていないツール（取り込み元の URL）。
    case notEnabled(String)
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
            let summaryState = state.summaries.state(of: tool)
            Menu {
                switch summaryState {
                case .loading:
                    EmptyView()
                case .unavailable(let reason):
                    Text(reason)
                    Divider()
                case .loaded(let summary):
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
                Label(Self.menuTitle(state.store.name(of: tool), summaryState), systemImage: summaryState.symbol)
            }
        }
        if let message = state.summaries.errorMessage {
            Text(message)
        }
        UpdatesSection(state: state)
        if state.installer.needsRelaunch {
            Divider()
            Text("再起動すると反映されるツールがあります")
            Button("Perch を再起動して反映") { state.relaunchToApply() }
        }
        Divider()
        Button("ダッシュボード…") {
            state.selection = .dashboard
            showWindow()
        }
        Button("ツールのアップデートを確認…") {
            Task { await state.checkForUpdatesAndReport() }
        }
        .disabled(state.installer.runningURL != nil)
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

    private static func menuTitle(_ name: String, _ state: ToolSummaries.SummaryState) -> String {
        switch state {
        case .loading: "\(name)：確認中"
        case .unavailable: "\(name)：応答がありません"
        case .loaded(let summary): "\(name)：\(summary.text)"
        }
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
    @Bindable var state: AppState
    @AppStorage(UpdateCheckInterval.key) private var interval = UpdateCheckInterval.day.rawValue

    var body: some View {
        TabView(selection: $state.settingsTab) {
            Tab("一般", systemImage: "gearshape", value: SettingsTab.general) {
                Form {
                    Section {
                        Picker("更新を確認する間隔", selection: $interval) {
                            ForEach(UpdateCheckInterval.allCases) { Text($0.label).tag($0.rawValue) }
                        }
                        LabeledContent("前回の確認") {
                            Text(state.installer.lastChecked.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "まだ確認していません")
                        }
                    } header: {
                        Text("ツールの更新")
                    } footer: {
                        Text("自動更新がオンのツールは確認したときに取り込み直します。オフのツールは、メニューに「アップデートがあります」と出します。今すぐ確かめるときは、メニューの「ツールのアップデートを確認…」を使います。")
                    }
                }
                .formStyle(.grouped)
            }
            Tab("ツール", systemImage: "puzzlepiece.extension", value: SettingsTab.tools) {
                ExtensionBrowserView()
            }
        }
        .frame(width: 520, height: 360)
    }
}

extension AppState {
    /// メニューから確かめたときは、結果をアラートで出す。
    func checkForUpdatesAndReport() async {
        let result = await installer.checkForUpdates()
        scheduleUpdateCheck()
        let alert = NSAlert()
        alert.messageText = Self.title(of: result)
        alert.informativeText = Self.message(of: result)
        NSApp.activate()
        alert.runModal()
    }

    private static func title(of result: UpdateCheckResult) -> String {
        if !result.failed.isEmpty { return "確認できないものがありました" }
        if result.available.isEmpty && result.updated.isEmpty { return "すべて最新です" }
        return "アップデートがあります"
    }

    private static func message(of result: UpdateCheckResult) -> String {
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
