import AppKit
import ExtensionFoundation
import Observation

@MainActor
@Observable
final class ToolStore {
    enum State {
        case starting
        case monitoring
        /// 拡張点は Launch Services の登録が戻るまで見つからないことがあるので、やり直し続ける。
        case retrying(String)
    }

    /// 有効なツールだけが入る。別のアプリに入った拡張は、本人が有効にするまで入らない。
    /// 監視は、始めたあとに新しく登録した拡張や入れ替えた拡張を拾わない（有効・無効の切り替えは拾う）。
    private(set) var tools: [AppExtensionIdentity] = []
    /// 画面に出す名前。拡張の名前は働き（例: Perch 連携）なので、拡張が入っているアプリの名前を出す。
    private(set) var names: [AppExtensionIdentity: String] = [:]
    private(set) var state = State.starting

    var errorMessage: String? {
        if case .retrying(let message) = state { message } else { nil }
    }

    func name(of tool: AppExtensionIdentity) -> String {
        names[tool] ?? tool.localizedName
    }

    /// 拡張のバンドル ID はアプリのバンドル ID で始まるので、末尾を削りながらアプリを探す。
    private static func appName(of tool: AppExtensionIdentity) -> String {
        var components = tool.bundleIdentifier.split(separator: ".")
        while components.count > 1 {
            components.removeLast()
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: components.joined(separator: ".")) {
                return FileManager.default.displayName(atPath: url.path).replacing(/\.app$/, with: "")
            }
        }
        return tool.localizedName
    }

    /// アプリが起動したときに 1 度だけ呼ぶ。
    func start() async {
        while !Task.isCancelled {
            do {
                let monitor = try await AppExtensionPoint.Monitor(appExtensionPoint: .tool)
                state = .monitoring
                for await identities in Observations({ monitor.identities }) {
                    names = Dictionary(identities.map { ($0, Self.appName(of: $0)) }, uniquingKeysWith: { first, _ in first })
                    tools = identities.sorted { names[$0, default: ""] < names[$1, default: ""] }
                }
                return
            } catch {
                state = .retrying("拡張点を監視できませんでした: \(error.localizedDescription)")
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }
}
