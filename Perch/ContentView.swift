import ExtensionFoundation
import ExtensionKit
import PerchKit
import SwiftUI

struct ContentView: View {
    @Bindable var state: AppState

    var body: some View {
        TabView(selection: $state.tab) {
            Tab("ダッシュボード", systemImage: "square.grid.2x2", value: MainTab.dashboard) {
                DashboardView(state: state)
            }
            Tab("アプリケーション", systemImage: "puzzlepiece.extension", value: MainTab.applications) {
                ApplicationsView(state: state)
            }
        }
        .frame(minWidth: 640, minHeight: 420)
        .sheet(isPresented: $state.showsBrowser) {
            VStack(spacing: 0) {
                ExtensionBrowserView()
                    .frame(width: 520, height: 360)
                Divider()
                HStack {
                    Spacer()
                    Button("閉じる") { state.showsBrowser = false }
                        .keyboardShortcut(.defaultAction)
                }
                .padding()
            }
        }
        .sheet(isPresented: $state.showsImporter) {
            ImportView(state: state)
        }
    }
}

struct DashboardView: View {
    let state: AppState

    var body: some View {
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
                    Text(message)
                        .foregroundStyle(.red)
                        .padding(8)
                        .background(.regularMaterial, in: .rect(cornerRadius: 8))
                        .padding()
                }
            }
        }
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
                    Text("応答を待っています…").foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
        } label: {
            HStack {
                Text(tool.localizedName).font(.title3.bold())
                Spacer()
                Button("設定", systemImage: "gearshape") { state.openSettings(of: tool) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("設定を開く")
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
            Label("ツールがありません", systemImage: "puzzlepiece.extension")
        } description: {
            Text("ツールのアプリを入れたら、「ツールを管理…」で有効にしてください。")
        } actions: {
            Button("ツールを管理…") { state.showsBrowser = true }
            Button("git から取り込む…") { state.showsImporter = true }
        }
    }
}

struct ApplicationsView: View {
    @Bindable var state: AppState

    private var store: ToolStore { state.store }

    var body: some View {
        NavigationSplitView {
            List(store.tools, id: \.self, selection: $state.selection) { tool in
                Label(tool.localizedName, systemImage: state.summaries.summaries[tool]?.symbol ?? "puzzlepiece")
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200)
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading, spacing: 4) {
                    Button("ツールを管理…") { state.showsBrowser = true }
                    Button("git から取り込む…") { state.showsImporter = true }
                }
                .buttonStyle(.borderless)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } detail: {
            if let selection = state.selection {
                ExtensionView(identity: selection, sceneID: "settings")
                    .id(selection)
            } else if let message = store.errorMessage {
                ContentUnavailableView("読み込めません", systemImage: "exclamationmark.triangle", description: Text(message))
            } else if store.tools.isEmpty {
                NoToolsView(state: state)
            } else {
                ContentUnavailableView("ツールを選んでください", systemImage: "sidebar.left")
            }
        }
        .onAppear(perform: selectFirstIfNeeded)
        .onChange(of: store.tools) { _, _ in selectFirstIfNeeded() }
    }

    private func selectFirstIfNeeded() {
        if let selection = state.selection, !store.tools.contains(selection) { state.selection = nil }
        if state.selection == nil { state.selection = store.tools.first }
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
