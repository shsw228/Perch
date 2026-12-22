import SwiftUI

struct ImportView: View {
    let state: AppState
    @State private var url = ""
    @Environment(\.dismiss) private var dismiss

    private var installer: ToolInstaller { state.installer }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("git から取り込む").font(.headline)
            Text("ルートに perch-tool.json があるリポジトリを取得し、Release でビルドして Perch に入れます（~/Applications には置きません）。")
                .font(.footnote)
                .foregroundStyle(.secondary)
            HStack {
                TextField("https://github.com/owner/repo.git", text: $url)
                    .onSubmit { install(url) }
                Button("取り込む") { install(url) }
                    .disabled(url.trimmingCharacters(in: .whitespaces).isEmpty || installer.runningURL != nil)
            }

            if !installer.installed.isEmpty {
                GroupBox("取り込んだツール") {
                    ForEach(installer.installed) { tool in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(tool.name)
                                Text(tool.url).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("更新") { install(tool.url) }
                                .disabled(installer.runningURL != nil)
                        }
                    }
                }
            }

            if let running = installer.runningURL {
                ProgressView("\(running) をビルドしています…").controlSize(.small)
            }
            if let message = installer.message {
                Text(message.text).foregroundStyle(message.isError ? .red : .green)
            }
            if !installer.log.isEmpty {
                ScrollView {
                    Text(installer.log)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .defaultScrollAnchor(.bottom)
                .frame(height: 180)
            }

            HStack {
                Spacer()
                Button("閉じる") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding()
        .frame(width: 560)
    }

    private func install(_ url: String) {
        Task {
            await installer.install(url) { state.summaries.disconnectAll() }
        }
    }
}
