import ExtensionFoundation
import ExtensionKit
import SwiftUI

struct ContentView: View {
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
                ContentUnavailableView {
                    Label("ツールがありません", systemImage: "puzzlepiece.extension")
                } description: {
                    Text("ツールのアプリを入れたら、「ツールを管理…」で有効にしてください。")
                } actions: {
                    Button("ツールを管理…") { state.showsBrowser = true }
                    Button("git から取り込む…") { state.showsImporter = true }
                }
            } else {
                ContentUnavailableView("ツールを選んでください", systemImage: "sidebar.left")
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
