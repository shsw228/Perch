import SwiftUI

struct ImportView: View {
    let state: AppState
    @State private var url = ""
    @State private var kind = VersionKind.upToNextMajor
    @State private var value = ""
    @State private var autoUpdate = true
    @State private var refs: RemoteRefs?
    @State private var refsError: String?
    @Environment(\.dismiss) private var dismiss

    private var installer: ToolInstaller { state.installer }

    /// SwiftPM の依存の書き方に合わせた選択肢。
    enum VersionKind: String, CaseIterable, Identifiable {
        case upToNextMajor = "次のメジャーまで（Up to Next Major）"
        case upToNextMinor = "次のマイナーまで（Up to Next Minor）"
        case exact = "タグの完全一致（Exact）"
        case defaultBranch = "既定ブランチの最新"
        case branch = "ブランチ（Branch）"
        case commit = "コミット（Revision）"

        var id: Self { self }

        var usesTags: Bool {
            [.upToNextMajor, .upToNextMinor, .exact].contains(self)
        }
    }

    private struct TagsKey: Equatable {
        let url: String
        let usesTags: Bool
    }

    private var version: ToolVersion? {
        let value = value.trimmingCharacters(in: .whitespaces)
        switch kind {
        case .defaultBranch: return .defaultBranch
        case _ where value.isEmpty: return nil
        case .upToNextMajor: return .upToNextMajor(value)
        case .upToNextMinor: return .upToNextMinor(value)
        case .exact: return .exact(value)
        case .branch: return .branch(value)
        case .commit: return .commit(value)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("git から取り込む").font(.headline)
            Text("ルートに perch-tool.json があるリポジトリを取得し、Release でビルドして Perch に入れます（~/Applications には置きません）。URL は github.com/owner/repo・owner/repo・https・ssh・ローカルのパスで指定できます。")
                .font(.footnote)
                .foregroundStyle(.secondary)

            Form {
                TextField("URL", text: $url, prompt: Text("github.com/owner/repo"))
                    .onChange(of: url) {
                        refs = nil
                        refsError = nil
                        if kind.usesTags { value = "" }
                    }
                Picker("バージョン", selection: $kind) {
                    ForEach(VersionKind.allCases) { Text($0.rawValue).tag($0) }
                }
                .onChange(of: kind) { old, new in
                    if old.usesTags != new.usesTags { value = "" }
                }
                versionField
                    .task(id: TagsKey(url: url, usesTags: kind.usesTags)) {
                        guard kind.usesTags, refs == nil else { return }
                        try? await Task.sleep(for: .milliseconds(500))
                        if !Task.isCancelled { await loadRefs() }
                    }
                Toggle("自動で更新する", isOn: $autoUpdate)
                    .disabled(kind == .commit)
            }
            .formStyle(.columns)

            HStack {
                if let resolved = resolvedText {
                    Text(resolved).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("取り込む") { install(url, version: version, autoUpdate: autoUpdate && kind != .commit) }
                    .disabled(url.trimmingCharacters(in: .whitespaces).isEmpty || version == nil || installer.runningURL != nil)
            }

            if !installer.installed.isEmpty {
                GroupBox("取り込んだツール") {
                    ForEach(installer.installed) { tool in
                        InstalledRow(tool: tool, installer: installer) {
                            install(tool.url, version: tool.version, autoUpdate: tool.autoUpdate)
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
        .frame(width: 600)
    }

    @ViewBuilder
    private var versionField: some View {
        switch kind {
        case .defaultBranch:
            EmptyView()
        case .upToNextMajor, .upToNextMinor, .exact:
            HStack {
                if let tags = refs?.sortedTags, !tags.isEmpty {
                    Picker(kind == .exact ? "タグ" : "下限のタグ", selection: $value) {
                        Text("選んでください").tag("")
                        ForEach(tags, id: \.self) { Text($0).tag($0) }
                    }
                } else {
                    TextField(kind == .exact ? "タグ" : "下限のバージョン", text: $value, prompt: Text("1.0.0"))
                }
            }
        case .branch:
            TextField("ブランチ", text: $value, prompt: Text("main"))
        case .commit:
            TextField("コミット", text: $value, prompt: Text("ハッシュ"))
        }
    }

    /// 今の指定で、どのタグ・コミットが選ばれるか。
    private var resolvedText: String? {
        if let refsError { return refsError }
        guard let refs, let version, let resolved = try? refs.resolve(version) else { return nil }
        let ref = resolved.ref.map { "\($0) " } ?? ""
        return "→ \(ref)\(resolved.commit.prefix(7))"
    }

    private func loadRefs() async {
        guard !url.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        do {
            refs = try await installer.remoteRefs(url)
            if value.isEmpty, kind.usesTags, let newest = refs?.sortedTags.first {
                value = newest
            }
        } catch {
            refsError = "リモートを読めません: \(error.localizedDescription)"
        }
    }

    private func install(_ url: String, version: ToolVersion?, autoUpdate: Bool) {
        guard let version else { return }
        Task { await installer.install(url, version: version, autoUpdate: autoUpdate) }
    }
}

private struct InstalledRow: View {
    let tool: InstalledTool
    let installer: ToolInstaller
    let reinstall: () -> Void

    var body: some View {
        HStack {
            VStack(alignment: .leading) {
                Text(tool.name)
                Text(tool.url).font(.caption).foregroundStyle(.secondary)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Toggle("自動更新", isOn: Binding(
                get: { tool.autoUpdate },
                set: { installer.setAutoUpdate($0, for: tool) }
            ))
            .disabled(!tool.version.canUpdate)
            Button("更新", action: reinstall)
                .disabled(installer.runningURL != nil)
        }
    }

    private var detail: String {
        let ref = tool.resolvedRef.map { "（\($0)）" } ?? ""
        return "\(tool.version.label)\(ref) · \(tool.commit.prefix(7))"
    }
}
