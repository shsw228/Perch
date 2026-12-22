import ExtensionFoundation
import ExtensionKit
import PerchKit
import SwiftUI
import os

struct ContentView: View {
    @Bindable var state: AppState
    @Environment(\.openSettings) private var openSettings

    private var store: ToolStore { state.store }

    var body: some View {
        NavigationSplitView {
            List(selection: $state.selection) {
                Label("ダッシュボード", systemImage: "square.grid.2x2")
                    .tag(SidebarItem.dashboard)
                Section("アプリケーション") {
                    ForEach(store.tools, id: \.self) { tool in
                        Label(store.name(of: tool), systemImage: state.summaries.state(of: tool).symbol)
                            .tag(SidebarItem.tool(tool))
                    }
                    ForEach(state.toolsToEnable) { tool in
                        Label(tool.name, systemImage: "puzzlepiece")
                            .foregroundStyle(.secondary)
                            .badge(Text("オフ"))
                            .tag(SidebarItem.notEnabled(tool.url))
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 220)
            .toolbar {
                Button("git から取り込む…", systemImage: "plus") { state.showsImporter = true }
            }
        } detail: {
            switch state.selection {
            case .tool(let tool):
                ToolDetail(tool: tool, state: state)
            case .notEnabled(let url):
                let name = state.installer.installed.first { $0.url == url }?.name ?? url
                ContentUnavailableView {
                    Label("\(name) は有効になっていません", systemImage: "puzzlepiece")
                } description: {
                    Text("別のアプリに入った拡張は、最初は無効です。Perch の設定の「ツール」で「Perch 連携」をオンにしてください。")
                } actions: {
                    Button("設定を開く") {
                        state.settingsTab = .tools
                        openSettings()
                    }
                }
                .navigationTitle(name)
            case .dashboard, nil:
                DashboardView(state: state)
            }
        }
        .frame(minWidth: 640, minHeight: 420)
        .sheet(isPresented: $state.showsImporter) {
            ImportView(state: state)
        }
        .onChange(of: store.tools) { _, tools in
            switch state.selection {
            case .tool(let tool) where !tools.contains(tool):
                state.selection = .dashboard
            // 有効にしたら、そのツールの画面に移る。
            case .notEnabled(let url):
                if let installed = state.installer.installed.first(where: { $0.url == url }), let identity = state.identity(of: installed) {
                    state.selection = .tool(identity)
                }
            default:
                break
            }
        }
    }
}

/// ツールの設定画面。git から取り込んだツールは、版と更新の操作をツールバーに出す。
private struct ToolDetail: View {
    let tool: AppExtensionIdentity
    let state: AppState
    @State private var showsImportSettings = false

    var body: some View {
        let installed = state.installedTool(for: tool)
        ExtensionView(identity: tool, sceneID: "settings", state: state)
            // 入れ替えたら（拡張は止めてある）画面を作り直して、新しい拡張につなぐ。
            .id(SceneKey(tool: tool, installedAt: installed?.installedAt))
            .navigationTitle(state.store.name(of: tool))
            // git から取り込んだツールは、入っている版のボタンから取り込みの設定を開く。
            .toolbar {
                if let installed {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            showsImportSettings = true
                        } label: {
                            Label(ImportedToolSettings.versionText(installed), systemImage: "chevron.down")
                                .labelStyle(TrailingIconLabelStyle())
                        }
                        .help("取り込みの設定を開く")
                    }
                }
            }
            .sheet(isPresented: $showsImportSettings) {
                if let installed {
                    ImportedToolSettings(tool: installed, state: state)
                }
            }
    }
}

private struct SceneKey: Hashable {
    let tool: AppExtensionIdentity
    let installedAt: Date?
}

private struct TrailingIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.title
            configuration.icon.imageScale(.small).foregroundStyle(.secondary)
        }
    }
}

/// git から取り込んだツールの、取り込み元と更新の設定。
private struct ImportedToolSettings: View {
    let tool: InstalledTool
    let state: AppState
    @Environment(\.dismiss) private var dismiss

    private var installer: ToolInstaller { state.installer }

    var body: some View {
        Form {
            Section {
                LabeledContent("取り込み元") {
                    Text(tool.url).textSelection(.enabled)
                }
                LabeledContent("版の指定") {
                    Text(tool.version.label)
                }
                LabeledContent("入っている版") {
                    Text(Self.installedText(tool)).textSelection(.enabled)
                }
                Toggle("自動で更新する", isOn: Binding(
                    get: { tool.autoUpdate },
                    set: { installer.setAutoUpdate($0, for: tool) }
                ))
                .disabled(!tool.version.canUpdate)
            } footer: {
                Text(tool.version.canUpdate
                     ? "自動で更新するときは、Perch の設定の間隔で版の指定に合う新しい版を確かめ、あれば取り込み直します。"
                     : "コミットを指定しているので、更新はありません。")
            }
            Section {
                LabeledContent {
                    if installer.runningURL == tool.url {
                        ProgressView().controlSize(.small)
                    }
                } label: {
                    Button("版の指定に合う最新を取り込み直す") {
                        Task { await installer.install(tool.url, version: tool.version, autoUpdate: tool.autoUpdate) }
                    }
                    .disabled(installer.runningURL != nil)
                }
                if let staged = tool.staged {
                    LabeledContent("次の起動で入れ替わる版") {
                        Text(staged.label)
                    }
                    Button("Perch を再起動して入れ替える") { state.relaunchToApply() }
                }
            } footer: {
                Text("取り込み直した版は、動いている Perch では使えないので、次に Perch を起動したときに入れ替わります。")
            }
        }
        .formStyle(.grouped)
        .navigationTitle(tool.name)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("完了") { dismiss() }
            }
        }
    }

    static func versionText(_ tool: InstalledTool) -> String {
        tool.resolvedRef ?? String(tool.commit.prefix(7))
    }

    private static func installedText(_ tool: InstalledTool) -> String {
        [tool.resolvedRef, String(tool.commit.prefix(7))].compactMap { $0 }.joined(separator: " · ")
    }
}

struct DashboardView: View {
    let state: AppState

    var body: some View {
        Group {
            if state.store.tools.isEmpty {
                NoToolsView(state: state)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 16, alignment: .top)], spacing: 16) {
                        ForEach(state.store.tools, id: \.self) { tool in
                            ToolCard(tool: tool, state: state)
                        }
                    }
                    .padding()
                }
                .overlay(alignment: .bottom) {
                    if let message = state.summaries.errorMessage {
                        Label(message, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                            .padding(8)
                            .background(.regularMaterial, in: .rect(cornerRadius: 8))
                            .padding()
                    }
                }
            }
        }
        .navigationTitle("ダッシュボード")
        // 変化を知らせない古いツールは、開いたときに読み直す。
        .task { await state.summaries.refresh(state.store.tools, scope: .polledOnly) }
    }
}

private struct ToolCard: View {
    let tool: AppExtensionIdentity
    let state: AppState

    var body: some View {
        let summaryState = state.summaries.state(of: tool)
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                switch summaryState {
                case .loading:
                    ProgressView()
                        .controlSize(.small)
                        .frame(maxWidth: .infinity, minHeight: 60)
                case .unavailable(let reason):
                    Label(reason, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 60)
                case .loaded(let summary):
                    // 状態を返すツールは状態の行だけを出す。要約はメニュー用の 1 行で、状態と同じことを言う。
                    if summary.status.isEmpty {
                        Text(summary.text)
                        if let detail = summary.detail {
                            Text(detail).foregroundStyle(.secondary)
                        }
                    } else {
                        ForEach(summary.status) { item in
                            LabeledContent(item.label) {
                                Label {
                                    Text(item.value)
                                } icon: {
                                    if let symbol = item.symbol { Image(systemName: symbol) }
                                }
                                .foregroundStyle(item.tone.color)
                            }
                            .labeledContentStyle(.spread)
                        }
                    }
                }
                Divider()
                HStack {
                    Spacer()
                    if case .loaded(let summary) = summaryState {
                        ForEach(summary.actions) { action in
                            Button(action.title) {
                                Task { await state.summaries.perform(action, on: tool) }
                            }
                        }
                    }
                    Button("設定…") { state.selection = .tool(tool) }
                }
                .controlSize(.small)
            }
            .padding(4)
        } label: {
            Label(state.store.name(of: tool), systemImage: summaryState.symbol)
                .font(.headline)
        }
    }
}

/// Form の外では LabeledContent が詰めて並ぶので、項目名を左、値を右端に振る。
private struct SpreadLabeledContentStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            configuration.label.foregroundStyle(.secondary)
            Spacer()
            configuration.content
        }
    }
}

private extension LabeledContentStyle where Self == SpreadLabeledContentStyle {
    static var spread: SpreadLabeledContentStyle { SpreadLabeledContentStyle() }
}

private extension PerchToolStatusItem.Tone {
    var color: Color {
        switch self {
        case .neutral: .primary
        case .good: .green
        case .warning: .orange
        case .bad: .red
        }
    }
}

private struct NoToolsView: View {
    let state: AppState

    var body: some View {
        ContentUnavailableView {
            Label("アプリケーションがありません", systemImage: "puzzlepiece.extension")
        } description: {
            Text("git から取り込んでください。")
            if let message = state.store.errorMessage {
                Text(message).font(.caption)
            }
        } actions: {
            if state.store.errorMessage != nil {
                Button("もう一度試す") { Task { await state.store.start() } }
            }
            Button("git から取り込む…") { state.showsImporter = true }
        }
    }
}

/// 拡張の画面とのつながり。切れたら理由を出す（何も出さないと真っ白になるだけで原因が分からない）。
enum ExtensionSceneState {
    case connecting
    case active
    /// 拡張が終わった（入れ替えで止めた、など）。
    case ended
    case failed(String)
}

struct ExtensionView: View {
    let identity: AppExtensionIdentity
    let sceneID: String
    let state: AppState
    @State private var sceneState = ExtensionSceneState.connecting

    var body: some View {
        ExtensionHost(identity: identity, sceneID: sceneID, state: $sceneState)
            .overlay {
                switch sceneState {
                case .connecting:
                    ProgressView()
                case .active:
                    EmptyView()
                case .ended:
                    ContentUnavailableView("画面を出せません", systemImage: "exclamationmark.triangle", description: Text("拡張が終了しました"))
                case .failed(let reason):
                    ContentUnavailableView {
                        Label("画面を出せません", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(reason)
                    } actions: {
                        Button("Perch を起動し直す") { state.relaunch(selecting: identity) }
                    }
                }
            }
    }
}

private struct ExtensionHost: NSViewControllerRepresentable {
    private static let logger = Logger(subsystem: "com.shsw228.perch", category: "extension-scene")

    let identity: AppExtensionIdentity
    let sceneID: String
    @Binding var state: ExtensionSceneState

    func makeCoordinator() -> Coordinator {
        Coordinator(identity: identity, state: $state)
    }

    func makeNSViewController(context: Context) -> EXHostViewController {
        let viewController = EXHostViewController()
        viewController.delegate = context.coordinator
        viewController.configuration = EXHostViewController.Configuration(appExtension: identity, sceneID: sceneID)
        return viewController
    }

    func updateNSViewController(_ viewController: EXHostViewController, context: Context) {}

    final class Coordinator: NSObject, EXHostViewControllerDelegate {
        let identity: AppExtensionIdentity
        let state: Binding<ExtensionSceneState>

        init(identity: AppExtensionIdentity, state: Binding<ExtensionSceneState>) {
            self.identity = identity
            self.state = state
        }

        func hostViewControllerDidActivate(_ viewController: EXHostViewController) {
            ExtensionHost.logger.notice("\(self.identity.bundleIdentifier, privacy: .public): active")
            state.wrappedValue = .active
        }

        func hostViewControllerWillDeactivate(_ viewController: EXHostViewController, error: (any Error)?) {
            guard let error else {
                ExtensionHost.logger.notice("\(self.identity.bundleIdentifier, privacy: .public): ended")
                state.wrappedValue = .ended
                return
            }
            ExtensionHost.logger.error("\(self.identity.bundleIdentifier, privacy: .public): failed: \(String(describing: error), privacy: .public)")
            state.wrappedValue = .failed(String(describing: error))
        }
    }
}

/// 別のアプリに入った拡張は既定で無効で、有効にできるのはシステムのこの画面だけ。
struct ExtensionBrowserView: NSViewControllerRepresentable {
    func makeNSViewController(context: Context) -> EXAppExtensionBrowserViewController {
        EXAppExtensionBrowserViewController()
    }

    func updateNSViewController(_ viewController: EXAppExtensionBrowserViewController, context: Context) {}
}
