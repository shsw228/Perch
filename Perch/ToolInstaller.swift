import AppKit
import Foundation
import Observation

/// ツールのリポジトリのルートにある `perch-tool.json`。
struct ToolManifest: Decodable {
    var schemaVersion: Int
    var name: String
    var project: String
    var scheme: String
    var product: String
    /// 入れ替える前に止める LaunchAgent のラベル。
    var launchAgents: [String]?
    /// 入れたあと、この引数でツールのアプリを一度起動する（常駐プロセスの登録など）。
    var postInstallArguments: [String]?
}

/// 取り込むバージョンの指定。SwiftPM の依存の書き方に合わせている。
enum ToolVersion: Codable, Hashable {
    case defaultBranch
    case branch(String)
    case upToNextMajor(String)
    case upToNextMinor(String)
    case exact(String)
    case commit(String)

    var label: String {
        switch self {
        case .defaultBranch: "既定ブランチ"
        case .branch(let name): "\(name) ブランチ"
        case .upToNextMajor(let version):
            SemanticVersion(version).map { "\(version) ..< \($0.major + 1).0.0" } ?? "\(version) 以上"
        case .upToNextMinor(let version):
            SemanticVersion(version).map { "\(version) ..< \($0.major).\($0.minor + 1).0" } ?? "\(version) 以上"
        case .exact(let version): version
        case .commit(let hash): String(hash.prefix(7))
        }
    }

    /// コミットを指した指定は、リモートが変わっても取り込むものが変わらない。
    var canUpdate: Bool {
        if case .commit = self { false } else { true }
    }
}

struct InstalledTool: Codable, Hashable, Identifiable {
    var url: String
    var name: String
    var product: String
    var version: ToolVersion
    /// 範囲の指定で選ばれたタグなど。
    var resolvedRef: String?
    var commit: String
    var autoUpdate: Bool
    /// 入れた時刻。前の版の記録にはない。
    var installedAt: Date?
    /// 用意したが、まだ入れ替えていない版。動いている Perch は入れ替えた拡張の画面を出せないので、次に起動したときに入れ替える。
    var staged: StagedVersion?

    var id: String { url }
}

struct StagedVersion: Codable, Hashable {
    var resolvedRef: String?
    var commit: String
    var launchAgents: [String]
    var postInstallArguments: [String]

    var label: String { resolvedRef ?? String(commit.prefix(7)) }
}

struct AvailableUpdate: Hashable, Identifiable {
    var tool: InstalledTool
    var ref: String?
    var commit: String

    var id: String { tool.url }

    /// `1.0.0 → 1.0.1` のような表示。タグが変わらないとき（ブランチなど）はコミットで示す。
    var change: String {
        let current = tool.resolvedRef ?? String(tool.commit.prefix(7))
        let next = ref ?? String(commit.prefix(7))
        return current == next ? "\(tool.commit.prefix(7)) → \(commit.prefix(7))" : "\(current) → \(next)"
    }
}

/// 更新の確認の結果。
struct UpdateCheckResult {
    var available: [AvailableUpdate] = []
    var updated: [String] = []
    var failed: [String] = []
}

/// 更新を確認する間隔。Perch の設定で選ぶ。
enum UpdateCheckInterval: Int, CaseIterable, Identifiable {
    case hour = 3600
    case sixHours = 21600
    case day = 86400
    case week = 604800
    case never = 0

    static let key = "updateCheckInterval"

    static var current: Self {
        Self(rawValue: UserDefaults.standard.object(forKey: key) as? Int ?? Self.day.rawValue) ?? .day
    }

    var id: Self { self }

    var label: String {
        switch self {
        case .hour: "1 時間ごと"
        case .sixHours: "6 時間ごと"
        case .day: "1 日ごと"
        case .week: "1 週間ごと"
        case .never: "確認しない"
        }
    }
}

/// `v1.2.3`・`1.2` のようなタグ。プレリリース（`-` を含むもの）は扱わない。
struct SemanticVersion: Comparable {
    let major: Int
    let minor: Int
    let patch: Int

    init?(_ tag: String) {
        let text = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        let parts = text.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard !text.contains("-"), (1...3).contains(parts.count), parts.allSatisfy({ $0 != nil }) else { return nil }
        let numbers = parts.compactMap { $0 } + [0, 0]
        (major, minor, patch) = (numbers[0], numbers[1], numbers[2])
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }
}

struct RemoteRefs {
    var head: String?
    var branches: [String: String] = [:]
    var tags: [String: String] = [:]

    /// 新しいバージョンから順に並べたタグ。
    var sortedTags: [String] {
        tags.keys.sorted { lhs, rhs in
            switch (SemanticVersion(lhs), SemanticVersion(rhs)) {
            case let (l?, r?): l > r
            case (_?, nil): true
            case (nil, _?): false
            case (nil, nil): lhs > rhs
            }
        }
    }

    /// 指定に合うコミットと、そのとき選んだタグやブランチの名前。
    func resolve(_ version: ToolVersion) throws -> (commit: String, ref: String?) {
        func newest(matching match: (SemanticVersion) -> Bool) -> String? {
            sortedTags.first { SemanticVersion($0).map(match) ?? false }
        }
        let found: (String?, String?) = switch version {
        case .defaultBranch: (head, nil)
        case .branch(let name): (branches[name], name)
        case .exact(let tag): (tags[tag], tag)
        case .commit(let hash): (hash, nil)
        case .upToNextMajor(let from):
            SemanticVersion(from).flatMap { base in newest { $0.major == base.major && $0 >= base } }
                .map { (tags[$0], $0) } ?? (nil, nil)
        case .upToNextMinor(let from):
            SemanticVersion(from).flatMap { base in newest { $0.major == base.major && $0.minor == base.minor && $0 >= base } }
                .map { (tags[$0], $0) } ?? (nil, nil)
        }
        guard let commit = found.0 else {
            throw InstallError(message: "\(version.label) に合うものがリモートにありません。")
        }
        return (commit, found.1)
    }
}

struct InstallError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// git のリポジトリからツールを取得し、Release でビルドして Perch の管理フォルダ（`Tools/`）に入れる。
/// `~/Applications` には置かない。拡張は Launch Services に登録すれば置き場所に関係なく見つかる。
@MainActor
@Observable
final class ToolInstaller {
    private(set) var installed: [InstalledTool] = []
    /// 末尾の 300 行だけを持つ。
    private(set) var logLines: [String] = []
    var log: String { logLines.joined(separator: "\n") }
    private(set) var runningURL: String?
    private(set) var message: (text: String, isError: Bool)?
    /// 指定に合う新しいコミットがリモートにあるツール。自動更新がオフのものもここに出る。
    private(set) var updates: [AvailableUpdate] = []
    private(set) var lastChecked: Date?

    @ObservationIgnored private let beforeReplacing: @MainActor () -> Void
    /// 起動し直すと反映されるものがあるか。動いている Perch は、起動したあとに登録した拡張も、入れ替えた拡張も扱えない。
    @ObservationIgnored private let urlsAtLaunch: Set<String>

    var needsRelaunch: Bool {
        installed.contains { $0.staged != nil || !urlsAtLaunch.contains($0.url) }
    }

    private static let base = URL.applicationSupportDirectory.appending(path: "Perch")

    static func appURL(of tool: InstalledTool) -> URL {
        base.appending(path: "Tools/\(tool.product)")
    }
    private static let listURL = base.appending(path: "installed.json")
    /// 直近の取り込みのログ。画面を閉じたあとでも原因を追えるよう残す。
    private static let logURL = base.appending(path: "last-install.log")

    private func saveLog() {
        try? Data(log.utf8).write(to: Self.logURL)
    }
    private static let lsregister = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

    /// `beforeReplacing` は入れ替える直前に呼ぶ。動いている拡張を止めるのに使う。
    init(beforeReplacing: @escaping @MainActor () -> Void) {
        self.beforeReplacing = beforeReplacing
        let installed = (try? JSONDecoder().decode([InstalledTool].self, from: Data(contentsOf: Self.listURL))) ?? []
        urlsAtLaunch = Set(installed.map(\.url))
        self.installed = installed
    }

    /// git に渡せる形に揃える。`github.com/owner/repo` と `owner/repo`（GitHub とみなす）は https にする。
    static func gitURL(_ raw: String) -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("~/") {
            return URL.homeDirectory.appending(path: String(text.dropFirst(2))).path
        }
        let isSCP = text.firstIndex(of: ":").map { colon in
            text[..<colon].contains("@") && !text[..<colon].contains("/")
        } ?? false
        guard !text.isEmpty, !text.contains("://"), !isSCP, !text.hasPrefix("/"), !text.hasPrefix(".") else {
            return text
        }
        let parts = text.split(separator: "/")
        let withHost = parts.first?.contains(".") == true ? text : "github.com/\(text)"
        return "https://\(withHost.hasSuffix(".git") ? withHost : withHost + ".git")"
    }

    func remoteRefs(_ rawURL: String) async throws -> RemoteRefs {
        let url = Self.gitURL(rawURL)
        var refs = RemoteRefs()
        for line in try await run("git", "ls-remote", url, logsOutput: false).split(separator: "\n") {
            let fields = line.split(separator: "\t")
            guard fields.count == 2 else { continue }
            let commit = String(fields[0])
            let ref = String(fields[1])
            if ref == "HEAD" {
                refs.head = commit
            } else if ref.hasPrefix("refs/heads/") {
                refs.branches[String(ref.dropFirst("refs/heads/".count))] = commit
            } else if ref.hasPrefix("refs/tags/") {
                // 注釈付きタグは `^{}` の行がコミットを指す。
                let tag = String(ref.dropFirst("refs/tags/".count))
                if tag.hasSuffix("^{}") {
                    refs.tags[String(tag.dropLast(3))] = commit
                } else if refs.tags[tag] == nil {
                    refs.tags[tag] = commit
                }
            }
        }
        return refs
    }

    @discardableResult
    func install(_ rawURL: String, version: ToolVersion, autoUpdate: Bool) async -> Bool {
        let url = Self.gitURL(rawURL)
        guard !url.isEmpty, runningURL == nil else { return false }
        runningURL = url
        logLines = []
        message = nil
        defer { runningURL = nil }
        do {
            let tool = try await build(url, version: version, autoUpdate: autoUpdate)
            installed.removeAll { $0.url == url }
            installed.append(tool)
            updates.removeAll { $0.tool.url == url }
            try save()
            message = tool.staged == nil
                ? ("\(tool.name) を入れました。Perch を再起動すると使えます。", false)
                : ("\(tool.name) の新しい版を用意しました。Perch を再起動すると入れ替わります。", false)
            saveLog()
            return true
        } catch {
            message = (error.localizedDescription, true)
            logLines.append("失敗: \(error.localizedDescription)")
            saveLog()
            return false
        }
    }

    func setAutoUpdate(_ enabled: Bool, for tool: InstalledTool) {
        guard let index = installed.firstIndex(of: tool) else { return }
        installed[index].autoUpdate = enabled
        try? save()
    }

    /// 更新を確かめ、自動更新がオンのツールは取り込み直す。
    @discardableResult
    func checkForUpdates() async -> UpdateCheckResult {
        lastChecked = Date()
        var result = UpdateCheckResult()
        for tool in installed where tool.version.canUpdate {
            do {
                let resolved = try await remoteRefs(tool.url).resolve(tool.version)
                // 用意済みの版があれば、それと比べる。
                if resolved.commit != (tool.staged?.commit ?? tool.commit) {
                    result.available.append(AvailableUpdate(tool: tool, ref: resolved.ref, commit: resolved.commit))
                }
            } catch {
                result.failed.append("\(tool.name): \(error.localizedDescription)")
            }
        }
        updates = result.available
        for update in result.available where update.tool.autoUpdate {
            if await install(update.tool.url, version: update.tool.version, autoUpdate: true) {
                result.updated.append("\(update.tool.name)（\(update.change)、再起動で入れ替わります）")
                result.available.removeAll { $0.id == update.id }
            } else {
                result.failed.append("\(update.tool.name): \(message?.text ?? "更新に失敗しました")")
            }
        }
        return result
    }

    func update(_ update: AvailableUpdate) async {
        await install(update.tool.url, version: update.tool.version, autoUpdate: update.tool.autoUpdate)
    }

    private func build(_ url: String, version: ToolVersion, autoUpdate: Bool) async throws -> InstalledTool {
        let fileManager = FileManager.default
        let resolved = try await remoteRefs(url).resolve(version)
        let name = Self.directoryName(for: url)
        let source = Self.base.appending(path: "Sources/\(name)")
        if fileManager.fileExists(atPath: source.appending(path: ".git").path) {
            try await run("git", "-C", source.path, "fetch", "--tags", "--force", "--prune", "origin")
        } else {
            try fileManager.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
            try await run("git", "clone", url, source.path)
        }
        try await run("git", "-C", source.path, "-c", "advice.detachedHead=false", "checkout", "--force", "--detach", resolved.commit)
        // 前回生成したプロジェクトに残ったパッケージの固定（Package.resolved）を使うと、古い依存でビルドされる。
        try await run("git", "-C", source.path, "clean", "-ffdx")
        let commit = try await run("git", "-C", source.path, "rev-parse", "HEAD", logsOutput: false)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let manifestURL = source.appending(path: "perch-tool.json")
        guard let data = try? Data(contentsOf: manifestURL) else {
            throw InstallError(message: "perch-tool.json がありません。Perch のツールではないようです。")
        }
        let manifest = try JSONDecoder().decode(ToolManifest.self, from: data)
        guard manifest.schemaVersion == 1 else {
            throw InstallError(message: "perch-tool.json の schemaVersion \(manifest.schemaVersion) には対応していません。")
        }

        let spec = source.appending(path: "project.yml")
        if fileManager.fileExists(atPath: spec.path) {
            try await run("xcodegen", "generate", "--spec", spec.path)
        }
        let derivedData = Self.base.appending(path: "DerivedData/\(name)")
        // 取得済みのパッケージが範囲を満たしていると、SwiftPM は新しいタグを見に行かない。
        try? fileManager.removeItem(at: derivedData.appending(path: "SourcePackages"))
        try await run(
            "xcodebuild", "-project", source.appending(path: manifest.project).path,
            "-scheme", manifest.scheme, "-configuration", "Release",
            "-derivedDataPath", derivedData.path, "-allowProvisioningUpdates", "-quiet", "build"
        )
        let built = derivedData.appending(path: "Build/Products/Release/\(manifest.product)")
        guard fileManager.fileExists(atPath: built.path) else {
            throw InstallError(message: "ビルドした \(manifest.product) が見つかりません。")
        }

        let destination = Self.base.appending(path: "Tools/\(manifest.product)")
        if fileManager.fileExists(atPath: destination.path), var current = installed.first(where: { $0.url == url }) {
            // 入っているツールの更新は、用意だけして次に起動したときに入れ替える。
            // アプリとして登録されないよう、アーカイブにしておく（登録されると、拡張がそちらから起動されることがある）。
            let archive = Self.stagedArchive(for: manifest.product)
            try? fileManager.removeItem(at: archive)
            try fileManager.createDirectory(at: archive.deletingLastPathComponent(), withIntermediateDirectories: true)
            try await run("ditto", "-c", "-k", "--keepParent", built.path, archive.path)
            // ビルドした側の登録が残ると、拡張がそちらから起動される。登録されていなければ失敗するが、それでよい。
            try? await run(Self.lsregister, "-u", built.path)
            current.version = version
            current.autoUpdate = autoUpdate
            current.staged = StagedVersion(
                resolvedRef: resolved.ref, commit: commit,
                launchAgents: manifest.launchAgents ?? [], postInstallArguments: manifest.postInstallArguments ?? []
            )
            return current
        }

        try await place(
            built, at: destination,
            launchAgents: manifest.launchAgents ?? [], postInstallArguments: manifest.postInstallArguments ?? []
        )
        try? await run(Self.lsregister, "-u", built.path)
        return InstalledTool(
            url: url, name: manifest.name, product: manifest.product,
            version: version, resolvedRef: resolved.ref, commit: commit, autoUpdate: autoUpdate, installedAt: Date()
        )
    }

    /// ツールを止めて、`source` の中身を `destination` に置き、登録して、取り込んだあとの処理を走らせる。
    private func place(_ source: URL, at destination: URL, launchAgents: [String], postInstallArguments: [String]) async throws {
        beforeReplacing()
        for label in launchAgents {
            try? await run("launchctl", "kill", "SIGTERM", "gui/\(getuid())/\(label)")
        }
        if let bundleID = Bundle(url: source)?.bundleIdentifier {
            NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).forEach { $0.terminate() }
        }
        // 拡張のプロセスは接続を切っても残ることがあり、残ると入れ替えたあとも古いまま応答しなくなる。
        try? await run("pkill", "-f", destination.appending(path: "Contents/Extensions/").path, logsOutput: false)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: destination.path) {
            try await run("rsync", "-a", "--delete", source.path + "/", destination.path + "/")
        } else {
            try await run("ditto", source.path, destination.path)
        }
        // -R -trusted を付けないと、中の拡張が登録されず Perch から見えない。
        try await run(Self.lsregister, "-f", "-R", "-trusted", destination.path)
        if !postInstallArguments.isEmpty {
            try await run(["open", "-W", "-n", destination.path, "--args"] + postInstallArguments)
        }
    }

    /// Perch が起動したとき、拡張を見張り始める前に呼ぶ。用意しておいた版に入れ替える。
    func applyStaged() async {
        for tool in installed {
            guard let staged = tool.staged else { continue }
            let archive = Self.stagedArchive(for: tool.product)
            let unpacked = Self.base.appending(path: "Staged/unpacked")
            do {
                try? FileManager.default.removeItem(at: unpacked)
                try await run("ditto", "-x", "-k", archive.path, unpacked.path)
                try await place(
                    unpacked.appending(path: tool.product), at: Self.base.appending(path: "Tools/\(tool.product)"),
                    launchAgents: staged.launchAgents, postInstallArguments: staged.postInstallArguments
                )
                guard let index = installed.firstIndex(of: tool) else { continue }
                installed[index].resolvedRef = staged.resolvedRef
                installed[index].commit = staged.commit
                installed[index].installedAt = Date()
                installed[index].staged = nil
                try save()
            } catch {
                message = ("\(tool.name) を入れ替えられませんでした: \(error.localizedDescription)", true)
            }
            try? FileManager.default.removeItem(at: unpacked)
            try? FileManager.default.removeItem(at: archive)
        }
    }

    private static func stagedArchive(for product: String) -> URL {
        base.appending(path: "Staged/\(product).zip")
    }

    private func save() throws {
        try FileManager.default.createDirectory(at: Self.base, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(installed).write(to: Self.listURL, options: .atomic)
    }

    /// `logsOutput` が true ならコマンドと出力をログに流し、false なら失敗したときだけログに残して出力を返す。
    @discardableResult
    private func run(_ command: String, _ arguments: String..., logsOutput: Bool = true) async throws -> String {
        try await run([command] + arguments, logsOutput: logsOutput)
    }

    @discardableResult
    private func run(_ commandLine: [String], logsOutput: Bool = true) async throws -> String {
        let command = commandLine[0]
        let arguments = Array(commandLine.dropFirst())
        if logsOutput {
            append("$ \(commandLine.joined(separator: " "))\n")
        }
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/env")
        process.arguments = [command] + arguments
        // Finder などから起動したアプリの PATH には Homebrew が入っていない。
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + (environment["PATH"] ?? "/usr/bin:/bin")
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        if logsOutput {
            pipe.fileHandleForReading.readabilityHandler = { handle in
                let text = String(decoding: handle.availableData, as: UTF8.self)
                Task { @MainActor in self.append(text) }
            }
        }
        let (exits, exited) = AsyncStream.makeStream(of: Int32.self)
        process.terminationHandler = {
            exited.yield($0.terminationStatus)
            exited.finish()
        }
        try process.run()
        // 読まずに待つと、出力がパイプを埋めたところで止まる。
        let output = logsOutput ? nil : Task.detached { pipe.fileHandleForReading.readDataToEndOfFile() }
        var status: Int32 = -1
        for await code in exits {
            status = code
        }
        pipe.fileHandleForReading.readabilityHandler = nil
        var text = ""
        if let output {
            text = String(decoding: await output.value, as: UTF8.self)
        }
        guard status == 0 else {
            if !logsOutput {
                append("$ \(commandLine.joined(separator: " "))\n\(text)")
            }
            throw InstallError(message: "\(URL(filePath: command).lastPathComponent) が失敗しました（終了コード \(status)）。ログを確認してください。")
        }
        return text
    }

    private func append(_ text: String) {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        // 前に届いた分が行の途中で切れていれば、続きとしてつなぐ。
        if let last = logLines.popLast() {
            lines[0] = last + lines[0]
        }
        logLines.append(contentsOf: lines)
        if logLines.count > 300 {
            logLines.removeFirst(logLines.count - 300)
        }
    }

    /// `git@github.com:owner/repo.git` などを `github.com_owner_repo` にする。
    private static func directoryName(for url: String) -> String {
        var s = url.lowercased()
        if let scheme = s.range(of: "://") { s.removeSubrange(..<scheme.upperBound) }
        if let at = s[..<(s.firstIndex(of: "/") ?? s.endIndex)].lastIndex(of: "@") { s.removeSubrange(...at) }
        if s.hasSuffix(".git") { s.removeLast(4) }
        return s.map { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" ? $0 : "_" }.reduce(into: "") { $0.append($1) }
    }
}

