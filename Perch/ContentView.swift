import ExtensionFoundation
import ExtensionKit
import PerchKit
import SwiftUI
import os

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
                                Task {
                                    await state.installer.install(installed.url, version: installed.version, autoUpdate: installed.autoUpdate)
                                    state.relaunchIfNeeded()
                                }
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
    }
}

private struct ToolCard: View {
    let tool: AppExtensionIdentity
    let state: AppState

    private var summary: PerchToolSummary? { state.summaries.summaries[tool] }

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                if let summary {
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
                } else {
                    ProgressView()
                        .controlSize(.small)
                        .frame(maxWidth: .infinity, minHeight: 60)
                }
                Divider()
                HStack {
                    Spacer()
                    ForEach(summary?.actions ?? []) { action in
                        Button(action.title) {
                            Task { await state.summaries.perform(action, on: tool) }
                        }
                    }
                    Button("設定…") { state.selection = .tool(tool) }
                }
                .controlSize(.small)
            }
            .padding(4)
        } label: {
            Label(tool.localizedName, systemImage: summary?.symbol ?? "puzzlepiece")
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
            Button("git から取り込む…") { state.showsImporter = true }
        }
    }
}

/// 拡張の画面とのつながり。切れたら理由を出す（何も出さないと真っ白になるだけで原因が分からない）。
enum ExtensionSceneState {
    case connecting
    case active
    case disconnected(String)
}

struct ExtensionView: View {
    let identity: AppExtensionIdentity
    let sceneID: String
    @State private var state = ExtensionSceneState.connecting

    var body: some View {
        ExtensionHost(identity: identity, sceneID: sceneID, state: $state)
            .overlay {
                switch state {
                case .connecting:
                    ProgressView()
                case .active:
                    EmptyView()
                case .disconnected(let reason):
                    ContentUnavailableView("\(identity.localizedName) の画面を出せません", systemImage: "exclamationmark.triangle", description: Text(reason))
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
            let reason = error.map { String(describing: $0) } ?? "拡張が終了しました"
            ExtensionHost.logger.error("\(self.identity.bundleIdentifier, privacy: .public): deactivated: \(reason, privacy: .public)")
            state.wrappedValue = .disconnected(reason)
        }
    }
}

/// 他のアプリに入ったツールは既定で無効なので、ここで有効にしてもらう。
struct ExtensionBrowserView: NSViewControllerRepresentable {
    func makeNSViewController(context: Context) -> EXAppExtensionBrowserViewController {
        EXAppExtensionBrowserViewController()
    }

    func updateNSViewController(_ viewController: EXAppExtensionBrowserViewController, context: Context) {}
}
