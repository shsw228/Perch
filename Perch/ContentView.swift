import ExtensionFoundation
import ExtensionKit
import PerchKit
import SwiftUI

struct ContentView: View {
    @Bindable var state: AppState

    private var store: ToolStore { state.store }

    var body: some View {
        NavigationSplitView {
            List(selection: $state.selection) {
                Label("ダッシュボード", systemImage: "square.grid.2x2")
                    .tag(SidebarItem.dashboard)
                Section("アプリケーション") {
                    ForEach(store.tools, id: \.self) { tool in
                        Label(tool.localizedName, systemImage: state.summaries.summaries[tool]?.symbol ?? "puzzlepiece")
                            .tag(SidebarItem.tool(tool))
                    }
                    ForEach(state.toolsToEnable) { tool in
                        Button("\(tool.name) を有効にする…", systemImage: "exclamationmark.circle") {
                            state.showsBrowser = true
                        }
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 220)
            .toolbar {
                ToolbarItemGroup {
                    Button("git から取り込む…", systemImage: "plus") { state.showsImporter = true }
                    Button("有効・無効を切り替える…", systemImage: "switch.2") { state.showsBrowser = true }
                }
            }
        } detail: {
            switch state.selection {
            case .tool(let tool):
                ToolDetail(tool: tool, state: state)
            case .dashboard, nil:
                DashboardView(state: state)
            }
        }
        .frame(minWidth: 640, minHeight: 420)
        .sheet(isPresented: $state.showsBrowser) {
            ExtensionBrowserView()
                .frame(width: 520, height: 360)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完了") { state.showsBrowser = false }
                    }
                }
        }
        .sheet(isPresented: $state.showsImporter) {
            ImportView(state: state)
        }
        .onChange(of: store.tools) { _, tools in
            if case .tool(let tool) = state.selection, !tools.contains(tool) {
                state.selection = .dashboard
            }
        }
    }
}

/// ツールの設定画面。git から取り込んだツールは、版と更新の操作をツールバーに出す。
private struct ToolDetail: View {
    let tool: AppExtensionIdentity
    let state: AppState

    var body: some View {
        let installed = state.installedTool(for: tool)
        ExtensionView(identity: tool, sceneID: "settings")
            .id(tool)
            .navigationTitle(tool.localizedName)
            .navigationSubtitle(installed.map(Self.versionText) ?? "")
            .toolbar {
                if let installed {
                    ToolbarItemGroup {
                        Toggle("自動更新", isOn: Binding(
                            get: { installed.autoUpdate },
                            set: { state.installer.setAutoUpdate($0, for: installed) }
                        ))
                        .disabled(!installed.version.canUpdate)
                        if state.installer.runningURL == installed.url {
                            ProgressView().controlSize(.small)
                        } else {
                            Button("取り込み直す", systemImage: "arrow.clockwise") {
                                Task { await state.installer.install(installed.url, version: installed.version, autoUpdate: installed.autoUpdate) }
                            }
                            .disabled(state.installer.runningURL != nil)
                        }
                    }
                }
            }
    }

    private static func versionText(_ tool: InstalledTool) -> String {
        let ref = tool.resolvedRef.map { "（\($0)）" } ?? ""
        return "\(tool.version.label)\(ref) · \(tool.commit.prefix(7))"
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
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 280), spacing: 16, alignment: .top)], spacing: 16) {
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
    }
}

private struct ToolCard: View {
    let tool: AppExtensionIdentity
    let state: AppState

    private var summary: PerchToolSummary? { state.summaries.summaries[tool] }

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                if let summary {
                    Label(summary.text, systemImage: summary.symbol)
                        .font(.headline)
                    if !summary.status.isEmpty {
                        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                            ForEach(summary.status) { item in
                                GridRow {
                                    Text(item.label).foregroundStyle(.secondary)
                                    Label {
                                        Text(item.value)
                                    } icon: {
                                        if let symbol = item.symbol { Image(systemName: symbol) }
                                    }
                                    .foregroundStyle(item.tone.color)
                                }
                            }
                        }
                    } else if let detail = summary.detail {
                        Text(detail).foregroundStyle(.secondary)
                    }
                    if !summary.actions.isEmpty {
                        HStack {
                            ForEach(summary.actions) { action in
                                Button(action.title) {
                                    Task { await state.summaries.perform(action, on: tool) }
                                }
                            }
                        }
                    }
                } else {
                    ProgressView()
                        .controlSize(.small)
                        .frame(maxWidth: .infinity, minHeight: 60)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
        } label: {
            LabeledContent {
                Button("設定を開く", systemImage: "gearshape") { state.selection = .tool(tool) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("設定を開く")
            } label: {
                Text(tool.localizedName).font(.title3.bold())
            }
        }
    }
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
            Button("git から取り込む…") { state.showsImporter = true }
        }
    }
}

struct ExtensionView: NSViewControllerRepresentable {
    let identity: AppExtensionIdentity
    let sceneID: String

    func makeNSViewController(context: Context) -> EXHostViewController {
        let viewController = EXHostViewController()
        viewController.configuration = EXHostViewController.Configuration(appExtension: identity, sceneID: sceneID)
        return viewController
    }

    func updateNSViewController(_ viewController: EXHostViewController, context: Context) {
        viewController.configuration = EXHostViewController.Configuration(appExtension: identity, sceneID: sceneID)
    }
}

/// 他のアプリに入ったツールは既定で無効なので、ここで有効にしてもらう。
struct ExtensionBrowserView: NSViewControllerRepresentable {
    func makeNSViewController(context: Context) -> EXAppExtensionBrowserViewController {
        EXAppExtensionBrowserViewController()
    }

    func updateNSViewController(_ viewController: EXAppExtensionBrowserViewController, context: Context) {}
}
