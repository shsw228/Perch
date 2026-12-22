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
}

struct InstalledTool: Codable, Hashable, Identifiable {
    var url: String
    var name: String
    var product: String

    var id: String { url }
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
    private(set) var log = ""
    private(set) var runningURL: String?
    private(set) var message: (text: String, isError: Bool)?

    private static let base = URL.applicationSupportDirectory.appending(path: "Perch")
    private static let listURL = base.appending(path: "installed.json")
    private static let lsregister = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

    init() {
        installed = (try? JSONDecoder().decode([InstalledTool].self, from: Data(contentsOf: Self.listURL))) ?? []
    }

    /// `beforeReplacing` は入れ替える直前に呼ぶ。動いている拡張を止めるのに使う。
    func install(_ rawURL: String, beforeReplacing: () async -> Void) async {
        let url = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty, runningURL == nil else { return }
        runningURL = url
        log = ""
        message = nil
        defer { runningURL = nil }
        do {
            let tool = try await build(url, beforeReplacing: beforeReplacing)
            installed.removeAll { $0.url == url }
            installed.append(tool)
            try save()
            message = ("\(tool.name) を入れました。新しいツールは「ツールを管理…」で有効にしてください。", false)
        } catch {
            message = (error.localizedDescription, true)
        }
    }

    private func build(_ url: String, beforeReplacing: () async -> Void) async throws -> InstalledTool {
        let fileManager = FileManager.default
        let name = Self.directoryName(for: url)
        let source = Self.base.appending(path: "Sources/\(name)")
        if fileManager.fileExists(atPath: source.appending(path: ".git").path) {
            try await run("git", "-C", source.path, "pull", "--ff-only")
        } else {
            try fileManager.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
            try await run("git", "clone", url, source.path)
        }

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
        try await run(
            "xcodebuild", "-project", source.appending(path: manifest.project).path,
            "-scheme", manifest.scheme, "-configuration", "Release",
            "-derivedDataPath", derivedData.path, "-allowProvisioningUpdates", "build"
        )
        let built = derivedData.appending(path: "Build/Products/Release/\(manifest.product)")
        guard fileManager.fileExists(atPath: built.path) else {
            throw InstallError(message: "ビルドした \(manifest.product) が見つかりません。")
        }

        await beforeReplacing()
        for label in manifest.launchAgents ?? [] {
            try? await run("launchctl", "kill", "SIGTERM", "gui/\(getuid())/\(label)")
        }
        if let bundleID = Bundle(url: built)?.bundleIdentifier {
            NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).forEach { $0.terminate() }
        }

        let tools = Self.base.appending(path: "Tools")
        let destination = tools.appending(path: manifest.product)
        try fileManager.createDirectory(at: tools, withIntermediateDirectories: true)
        if fileManager.fileExists(atPath: destination.path) {
            try fileManager.removeItem(at: destination)
        }
        try await run("ditto", built.path, destination.path)
        // ビルドした側の登録が残ると、拡張がそちらから起動される。
        try await run(Self.lsregister, "-u", built.path)
        try await run(Self.lsregister, "-f", destination.path)

        return InstalledTool(url: url, name: manifest.name, product: manifest.product)
    }

    private func save() throws {
        try FileManager.default.createDirectory(at: Self.base, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(installed).write(to: Self.listURL, options: .atomic)
    }

    private func run(_ command: String, _ arguments: String...) async throws {
        append("$ \(([command] + arguments).joined(separator: " "))\n")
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
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let text = String(decoding: handle.availableData, as: UTF8.self)
            Task { @MainActor in self.append(text) }
        }
        let status: Int32 = try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do {
                try process.run()
            } catch {
                continuation.resume(throwing: error)
            }
        }
        pipe.fileHandleForReading.readabilityHandler = nil
        guard status == 0 else {
            throw InstallError(message: "\(URL(filePath: command).lastPathComponent) が失敗しました（終了コード \(status)）。ログを確認してください。")
        }
    }

    private func append(_ text: String) {
        log += text
        let lines = log.split(separator: "\n", omittingEmptySubsequences: false)
        if lines.count > 300 {
            log = lines.suffix(300).joined(separator: "\n")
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
