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
    private(set) var state = State.starting

    var errorMessage: String? {
        if case .retrying(let message) = state { message } else { nil }
    }

    /// アプリが起動したときに 1 度だけ呼ぶ。
    func start() async {
        while !Task.isCancelled {
            do {
                let monitor = try await AppExtensionPoint.Monitor(appExtensionPoint: .tool)
                state = .monitoring
                for await identities in Observations({ monitor.identities }) {
                    tools = identities.sorted { $0.localizedName < $1.localizedName }
                }
                return
            } catch {
                state = .retrying("拡張点を監視できませんでした: \(error.localizedDescription)")
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }
}
