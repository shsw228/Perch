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
        Form {
            Section {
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
                LabeledContent("取り込む版") {
                    Text(resolvedText ?? "—")
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(refsError == nil ? .secondary : Color.red)
                }
            } footer: {
                Text("ルートに perch-tool.json があるリポジトリを取得し、Release でビルドして Perch に入れます（~/Applications には置きません）。URL は github.com/owner/repo・owner/repo・https・ssh・ローカルのパスで指定できます。")
            }

            if installer.runningURL != nil || installer.message != nil || !installer.log.isEmpty {
                Section("結果") {
                    if let running = installer.runningURL {
                        LabeledContent("\(running) をビルドしています…") {
                            ProgressView().controlSize(.small)
                        }
                    } else if let message = installer.message {
                        Label(message.text, systemImage: message.isError ? "xmark.octagon" : "checkmark.circle")
                            .foregroundStyle(message.isError ? .red : .green)
                        if !message.isError, installer.needsRelaunch {
                            Button("Perch を再起動する") { state.relaunchToApply() }
                        }
                    }
                    if !installer.log.isEmpty {
                        ScrollView {
                            Text(installer.log)
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .defaultScrollAnchor(.bottom)
                        .frame(height: 160)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("git から取り込む")
        .frame(width: 600)
        .fixedSize(horizontal: false, vertical: true)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("閉じる") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("取り込む") {
                    guard let version else { return }
                    let autoUpdate = autoUpdate && kind != .commit
                    Task { await installer.install(url, version: version, autoUpdate: autoUpdate) }
                }
                .disabled(url.trimmingCharacters(in: .whitespaces).isEmpty || version == nil || installer.runningURL != nil)
            }
        }
    }

    @ViewBuilder
    private var versionField: some View {
        switch kind {
        case .defaultBranch:
            EmptyView()
        case .upToNextMajor, .upToNextMinor, .exact:
            // タグを読めたかどうかで入力欄が変わっても、ラベルと幅は変えない。
            let label = kind == .exact ? "タグ" : "下限のバージョン"
            if let tags = refs?.sortedTags, !tags.isEmpty {
                Picker(label, selection: $value) {
                    Text("選んでください").tag("")
                    ForEach(tags, id: \.self) { Text($0).tag($0) }
                }
            } else {
                TextField(label, text: $value, prompt: Text("1.0.0"))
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
        return "\(ref)\(resolved.commit.prefix(7))"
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
}
